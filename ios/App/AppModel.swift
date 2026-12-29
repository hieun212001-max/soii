import Foundation
import Network
import SwiftUI
import UIKit

struct FoundPC: Identifiable, Equatable {
    var id: String
    var name: String
    var network: String
    var endpoint: NWEndpoint
    var service: String?
}

final class AppModel: ObservableObject {
    enum Screen: Equatable { case pick, code, ready }

    @Published var screen = Screen.pick
    @Published var computers: [FoundPC] = []
    @Published var permissionDenied = false
    @Published var hasWiFi = true
    @Published var connectingID: String?
    @Published var message: String?
    @Published var current: PairedPC?
    @Published var broadcast: BroadcastStatus?
    @Published var waitingForPC = false
    @Published var name = SharedStore.identity.name

    private var browser: NWBrowser?
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var connection: SoiConnection?
    private var chosen: FoundPC?
    private var lastWrongCode: String?
    private var typedCode = ""
    private var timer: Timer?

    var isBroadcasting: Bool { broadcast.map { $0.state != .ended && $0.isFresh } ?? false }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in self?.hasWiFi = path.status == .satisfied }
        monitor.start(queue: .main)
    }

    // MARK: Vòng đời app

    func becameActive() {
        refreshBroadcast()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.refreshBroadcast() }
        browse()
        if isBroadcasting, let target = SharedStore.target {
            current = target
            screen = .ready
        } else if screen == .ready, connection == nil {
            reconnect()
        }
    }
    func wentToBackground() {
        timer?.invalidate()
        browser?.cancel()
        browser = nil
    }
    private func refreshBroadcast() {
        let new = SharedStore.status
        if new != broadcast { broadcast = new }
    }

    // MARK: Tìm máy tính

    func browse() {
        browser?.cancel()
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_soi._tcp", domain: nil), using: NWParameters())
        b.stateUpdateHandler = { [weak self, weak b] state in
            guard let self, let b, b === self.browser else { return }
            switch state {
            case .ready:
                self.permissionDenied = false
            case .waiting(let error), .failed(let error):
                // -65570 là kDNSServiceErr_PolicyDenied: quyền Mạng cục bộ đang tắt.
                if case .dns(let code) = error, code == -65570 { self.permissionDenied = true }
            default:
                break
            }
        }
        b.browseResultsChangedHandler = { [weak self, weak b] results, _ in
            guard let self, let b, b === self.browser else { return }
            var seen: [String: FoundPC] = [:]
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint else { continue }
                var txt: [String: String] = [:]
                if case .bonjour(let record) = result.metadata { txt = record.dictionary }
                let id = txt["id"] ?? name
                seen[id] = FoundPC(id: id, name: name, network: txt["net"] ?? "", endpoint: result.endpoint, service: name)
            }
            self.computers = seen.values.sorted { $0.name < $1.name }
        }
        browser = b
        b.start(queue: .main)
    }

    // MARK: Kết nối

    func choose(_ pc: FoundPC) {
        guard SharedStore.isAvailable else {
            message = "Soi được cài thiếu quyền App Group nên không lưu được khóa ghép nối. Xem mục Cài lên iPhone trong hướng dẫn."
            return
        }
        chosen = pc
        connectingID = pc.id
        message = nil
        open(pc)
    }

    /// Trả về false nếu địa chỉ gõ sai.
    func choose(address: String) -> Bool {
        let parts = address.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let host = parts.first, IPv4Address(host) != nil else { return false }
        var number = SharedStore.port
        if parts.count == 2 {
            guard let n = UInt16(parts[1]), n > 0 else { return false }
            number = n
        }
        guard let port = NWEndpoint.Port(rawValue: number) else { return false }
        let known = SharedStore.pairings.values.first { $0.host == host && $0.port == number }
        choose(FoundPC(id: known?.id ?? host, name: known?.name ?? host, network: "", endpoint: .hostPort(host: NWEndpoint.Host(host), port: port), service: known?.service))
        return true
    }

    private func reconnect() {
        guard let pc = current, let endpoint = pc.endpoints.first else { screen = .pick; return }
        chosen = FoundPC(id: pc.id, name: pc.name, network: pc.network, endpoint: endpoint, service: pc.service)
        if let chosen { open(chosen) }
    }

    private func open(_ pc: FoundPC) {
        connection?.close()
        let c = SoiConnection(to: pc.endpoint, role: "app", savedKey: SharedStore.pairings[pc.id]?.key, queue: .main)
        connection = c
        c.onEvent = { [weak self, weak c] event in
            guard let self, let c, c === self.connection else { return }
            self.handle(event, c, pc)
        }
        c.start()
    }

    private func handle(_ event: SoiConnection.Event, _ c: SoiConnection, _ pc: FoundPC) {
        switch event {
        case .needCode:
            connectingID = nil
            waitingForPC = false
            chosen?.name = c.computer.name
            screen = .code

        case .open(let newKey):
            connectingID = nil
            waitingForPC = false
            lastWrongCode = nil
            let id = c.computer.id
            var all = SharedStore.pairings
            guard let key = newKey ?? all[pc.id]?.key else { return }
            let address = c.remoteAddress
            let saved = PairedPC(id: id, name: c.computer.name, network: c.computer.network, key: key,
                                 host: address?.host ?? all[id]?.host, port: address?.port ?? SharedStore.port,
                                 service: pc.service ?? all[id]?.service)
            all[id] = saved
            SharedStore.pairings = all
            SharedStore.targetID = id
            current = saved
            message = nil
            screen = .ready

        case .control(let m):
            switch m["t"] as? String {
            case "stop": leave()
            case "unpaired": forgetKey(c.computer.id); leave()
            default: break
            }

        case .refused(let reason):
            connection = nil
            waitingForPC = false
            connectingID = nil
            refused(reason, pc)

        case .closed:
            connection = nil
            waitingForPC = false
            let wasConnecting = connectingID != nil
            connectingID = nil
            if screen == .code { screen = .pick; message = "Mất kết nối với máy tính. Thử lại." }
            else if wasConnecting { message = "Không kết nối được với \(pc.name). Kiểm tra máy tính còn mở Soi và hai máy cùng mạng." }
            // Ở màn hình sẵn sàng thì không báo: extension tự kết nối riêng khi bắt đầu chiếu.
        }
    }

    private func refused(_ reason: String, _ pc: FoundPC) {
        switch reason {
        case "wrong-code":
            lastWrongCode = typedCode
            message = "Mã không đúng. Nhập mã mới đang hiện trên máy tính."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.screen == .code, self.connection == nil else { return }
                self.open(pc)
            }
        case "unpaired": // máy tính đã quên iPhone này: ghép nối lại từ đầu
            guard SharedStore.pairings[pc.id] != nil else { screen = .pick; return }
            forgetKey(pc.id)
            open(pc)
        case "busy": screen = .pick; message = "\(pc.name) đang kết nối với một iPhone khác."
        case "locked": screen = .pick; message = "Nhập sai quá nhiều lần. Đợi một phút rồi thử lại."
        case "version": screen = .pick; message = "Hãy cập nhật Soi trên cả iPhone và máy tính."
        default: screen = .pick; message = "Máy tính đã hủy ghép nối."
        }
    }

    func submit(code: String) {
        guard let connection, code.count == Handshake.digits else { return }
        // Không gửi lại mã vừa bị từ chối. Nhờ vậy kẻ giả làm máy tính không dò được từng chữ số.
        guard code != lastWrongCode else { message = "Mã này vừa bị từ chối. Đợi máy tính hiện mã mới."; return }
        typedCode = code
        waitingForPC = true
        message = nil
        connection.enter(code: code)
    }

    func leave() {
        connection?.close(goodbye: true)
        connection = nil
        connectingID = nil
        waitingForPC = false
        lastWrongCode = nil
        message = nil
        screen = .pick
    }
    private func forgetKey(_ id: String) { SharedStore.pairings[id] = nil }

    func rename(_ new: String) {
        let clean = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !clean.isEmpty else { return }
        var me = SharedStore.identity
        me.name = clean
        SharedStore.identity = me
        name = clean
    }

    func stopBroadcast() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(SharedStore.stopNotification as CFString), nil, nil, true)
    }
}
