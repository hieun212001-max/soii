import Foundation
import Network

/// Kết nối TCP tới máy tính: bắt tay, mã hóa, nhận lệnh. Mọi việc chạy trên `queue`.
final class SoiConnection {
    enum Event {
        case needCode
        case open(newKey: Data?)
        case control([String: Any])
        case refused(String)
        case closed
    }

    let role: String
    var onEvent: (Event) -> Void = { _ in }
    private(set) var isOpen = false
    /// Số byte đang chờ mạng gửi đi, dùng để bỏ bớt khung hình khi WiFi chậm.
    private(set) var pending = 0
    var computer: Handshake.Computer { handshake.computer }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handshake: Handshake
    private var channel: SecureChannel?
    private var framer = Framer(limit: 1 << 20)
    private var lastSeen = Date()
    private var watchdog: DispatchSourceTimer?
    private var finished = false
    private var greeted = false

    init(to endpoint: NWEndpoint, role: String, savedKey: Data?, queue: DispatchQueue) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.serviceClass = .interactiveVideo
        connection = NWConnection(to: endpoint, using: parameters)
        self.role = role
        self.queue = queue
        let me = SharedStore.identity
        handshake = Handshake(role: role, id: me.id, name: me.name, savedKey: savedKey)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lastSeen = Date()
                self.write(self.handshake.start())
                self.receive()
            case .failed, .cancelled:
                self.finish(.closed)
            default:
                break // .waiting: watchdog sẽ đóng nếu quá lâu
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        watchdog = timer
        connection.start(queue: queue)
    }

    private func check() {
        let silent = Date().timeIntervalSince(lastSeen)
        // Máy tính gửi ping mỗi 2 giây. Lúc chờ người dùng gõ mã thì không giới hạn.
        if (isOpen || !greeted) && silent > 7 { finish(.closed) }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.lastSeen = Date()
                self.framer.push(data)
                do {
                    while !self.finished, let message = try self.framer.next() { try self.handle(message) }
                } catch {
                    self.finish(.closed)
                }
            }
            if done || error != nil { self.finish(.closed) }
            if !self.finished { self.receive() }
        }
    }

    private func handle(_ message: Data) throws {
        if let channel {
            let (type, body) = try channel.open(message)
            guard type == PacketType.control, let m = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }
            if m["t"] as? String == "ping" { control(["t": "pong"]) } else { onEvent(.control(m)) }
            return
        }
        for step in try handshake.receive(message) {
            greeted = true
            switch step {
            case .send(let data): write(data)
            case .needCode: onEvent(.needCode)
            case .refused(let reason): finish(.refused(reason))
            case .open(let secure, let newKey):
                channel = secure
                isOpen = true
                onEvent(.open(newKey: newKey))
            }
        }
    }

    func enter(code: String) {
        guard let data = try? handshake.enter(code: code) else { return }
        write(data)
    }
    func send(_ type: UInt8, _ body: Data) {
        guard let channel, !finished, let sealed = try? channel.seal(type, body) else { return }
        write(sealed)
    }
    func control(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object) { send(PacketType.control, data) }
    }
    private func write(_ payload: Data) {
        let data = Framer.frame(payload)
        pending += data.count
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in self?.pending -= data.count })
    }

    /// Đóng chủ động. `goodbye` báo cho máy tính biết đây không phải mất mạng.
    func close(goodbye: Bool = false) {
        guard !finished else { return }
        finished = true
        watchdog?.cancel()
        if goodbye, isOpen, let channel, let data = try? JSONSerialization.data(withJSONObject: ["t": "bye"]),
           let sealed = try? channel.seal(PacketType.control, data) {
            let connection = self.connection
            connection.send(content: Framer.frame(sealed), completion: .contentProcessed { _ in connection.cancel() })
        } else {
            connection.cancel()
        }
        isOpen = false
    }
    private func finish(_ event: Event) {
        guard !finished else { return }
        finished = true
        isOpen = false
        watchdog?.cancel()
        connection.cancel()
        onEvent(event)
    }

    /// Địa chỉ IP thật sau khi kết nối, lưu lại để extension nối thẳng mà không cần dò lại.
    var remoteAddress: (host: String, port: UInt16)? {
        guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint else { return nil }
        let text = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
        // Địa chỉ IPv6 link-local mất nghĩa khi bỏ tên card mạng, nên không lưu.
        guard !text.lowercased().hasPrefix("fe80") else { return nil }
        return (text, port.rawValue)
    }
}

extension PairedPC {
    /// Các cách nối tới máy này: địa chỉ lần trước, rồi tên Bonjour (dùng khi địa chỉ đã đổi).
    var endpoints: [NWEndpoint] {
        var list: [NWEndpoint] = []
        if let host, let p = NWEndpoint.Port(rawValue: port) { list.append(.hostPort(host: NWEndpoint.Host(host), port: p)) }
        if let service { list.append(.service(name: service, type: "_soi._tcp", domain: "local.", interface: nil)) }
        return list
    }
}
