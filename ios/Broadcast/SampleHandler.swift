import CoreMedia
import Foundation
import Network
import ReplayKit

/// iOS chạy lớp này khi người dùng bấm Bắt đầu truyền phát. Nó sống độc lập với app chính, giới hạn khoảng 50 MB bộ nhớ.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "soi.net", qos: .userInteractive)
    private let videoQueue = DispatchQueue(label: "soi.video", qos: .userInteractive)
    private let encoder = VideoEncoder()
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)

    // Chỉ đụng tới trên `queue`.
    private var target: PairedPC?
    private var connection: SoiConnection?
    private var attempt = 0
    private var hasWiFi = true
    private var lostSince: Date?
    private var status = BroadcastStatus(state: .connecting, reason: nil, updated: Date())
    private var heartbeat: DispatchSourceTimer?
    private var ended = false

    // Đọc và ghi qua `lock` vì ReplayKit gọi từ luồng khác.
    private let lock = NSLock()
    private var isLive = false, wantsAudio = true, congested = false, keyWanted = false, fps = 60
    private var lastFrame = 0.0 // chỉ trên videoQueue

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        observeStop()
        encoder.onConfig = { [weak self] w, h, avcC in
            var d = Data(be: UInt16(w)); d.append(be: UInt16(h)); d.append(avcC)
            self?.queue.async { self?.transmit(PacketType.config, d) }
        }
        encoder.onFrame = { [weak self] key, turn, time, data in
            var d = Data(capacity: data.count + 10)
            d.append(key ? 1 : 0); d.append(turn); d.append(be: time); d.append(data)
            self?.queue.async { self?.transmit(PacketType.video, d) }
        }
        queue.async { self.begin() }
    }
    override func broadcastPaused() {}
    override func broadcastResumed() { with { keyWanted = true } }
    override func broadcastFinished() { queue.sync { shutDown() } }

    private func begin() {
        target = SharedStore.target
        guard target != nil else { return end("Hãy mở Soi và ghép nối với máy tính trước.") }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.hasWiFi = path.status == .satisfied
            if self.status.state == .lost { self.publish(.lost) }
        }
        monitor.start(queue: queue)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.beat() }
        timer.resume()
        heartbeat = timer
        lostSince = Date()
        publish(.connecting)
        connect()
    }

    // MARK: Kết nối

    private func connect() {
        guard !ended, let target else { return }
        let ways = target.endpoints
        guard !ways.isEmpty else { return end("Hãy mở Soi và ghép nối lại với máy tính.") }
        let c = SoiConnection(to: ways[attempt % ways.count], role: "stream", savedKey: target.key, queue: queue)
        attempt += 1
        connection = c
        c.onEvent = { [weak self, weak c] event in
            guard let self, let c, c === self.connection else { return }
            self.handle(event)
        }
        c.start()
    }

    private func handle(_ event: SoiConnection.Event) {
        switch event {
        case .open:
            attempt = 0
            lostSince = nil
            with { isLive = true; congested = false }
            videoQueue.async { self.encoder.resendConfig(); self.encoder.repeatLastAsKeyframe() }
            with { keyWanted = true }
            publish(.live)
        case .control(let m):
            switch m["t"] as? String {
            case "settings": apply(m)
            case "keyframe": videoQueue.async { self.encoder.resendConfig(); self.encoder.repeatLastAsKeyframe() }
            case "stop": end("Đã dừng chiếu từ máy tính.")
            case "unpaired": end("Máy tính đã quên iPhone này. Mở Soi để ghép nối lại.")
            default: break
            }
        case .refused("busy"): end("Máy tính đang nhận hình từ một iPhone khác.")
        case .refused("version"): end("Hãy cập nhật Soi trên cả iPhone và máy tính.")
        case .refused, .needCode: end("Hãy mở Soi và ghép nối lại với máy tính.")
        case .closed: lost()
        }
    }

    private func lost() {
        connection = nil
        with { isLive = false }
        if lostSince == nil { lostSince = Date() }
        if status.state != .connecting { publish(.lost) }
        if let lostSince, Date().timeIntervalSince(lostSince) > 60 { return end("Không kết nối được với \(target?.name ?? "máy tính"). Kiểm tra hai máy có cùng mạng WiFi không.") }
        queue.asyncAfter(deadline: .now() + min(3, 0.5 + Double(attempt) * 0.5)) { [weak self] in
            if self?.connection == nil { self?.connect() }
        }
    }

    private func transmit(_ type: UInt8, _ body: Data) {
        guard let connection, connection.isOpen else { return }
        connection.send(type, body)
        updateCongestion()
    }
    private func updateCongestion() {
        // Bỏ khung hình trước khi nén, không bao giờ bỏ khung đã nén, nên hình không bị vỡ.
        let waiting = connection?.pending ?? 0
        with { congested = congested ? waiting > 150_000 : waiting > 600_000 }
    }

    private func apply(_ m: [String: Any]) {
        var s = VideoEncoder.Settings()
        if let h = m["height"] as? Int, (360 ... 2160).contains(h) { s.height = h }
        if let f = m["fps"] as? Int, (10 ... 60).contains(f) { s.fps = f }
        with { wantsAudio = m["audio"] as? Bool ?? true; fps = s.fps; keyWanted = true }
        videoQueue.async { self.encoder.settings = s }
    }

    // MARK: Hình và tiếng từ iOS

    override func processSampleBuffer(_ sample: CMSampleBuffer, with type: RPSampleBufferType) {
        switch type {
        case .video:
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
            let value = CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
            let turn = value?.uint8Value ?? 1
            videoQueue.sync { video(pixels, turn) }
        case .audioApp:
            guard with({ isLive && wantsAudio && !congested }), let packet = AudioPacker.pack(sample) else { return }
            queue.async { self.transmit(PacketType.audio, packet) }
        default:
            break // không thu micro
        }
    }

    private func video(_ pixels: CVPixelBuffer, _ turn: UInt8) {
        let now = ProcessInfo.processInfo.systemUptime
        let (live, busy, rate) = with { (isLive, congested, fps) }
        // Khi mất kết nối vẫn giữ một khung mới để hiện ngay lúc nối lại.
        let gap = live ? 1 / Double(rate) - 0.005 : 0.5
        guard now - lastFrame >= gap else { return }
        if busy { queue.async { self.updateCongestion() }; return }
        lastFrame = now
        let key: Bool = with { let k = keyWanted && live; if k { keyWanted = false }; return k }
        autoreleasepool { encoder.encode(pixels, turn: turn, forceKey: key || !live) }
    }

    @discardableResult
    private func with<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    // MARK: Trạng thái và kết thúc

    private func publish(_ state: BroadcastStatus.State) {
        status = BroadcastStatus(state: state, reason: state == .lost ? (hasWiFi ? .unreachable : .wifi) : nil, updated: Date())
        SharedStore.status = status
    }
    private func beat() {
        guard !ended else { return }
        updateCongestion()
        publish(status.state)
    }
    private func observeStop() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, me, _, _, _ in
            guard let me else { return }
            let handler = Unmanaged<SampleHandler>.fromOpaque(me).takeUnretainedValue()
            handler.queue.async { handler.end("Đã dừng chiếu.") }
        }, SharedStore.stopNotification as CFString, nil, .deliverImmediately)
    }
    private func shutDown() {
        guard !ended else { return }
        ended = true
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        with { isLive = false }
        heartbeat?.cancel()
        monitor.cancel()
        connection?.close(goodbye: true)
        connection = nil
        publish(.ended)
    }
    /// iOS hiện câu này trong hộp thoại khi phiên chiếu dừng.
    private func end(_ message: String) {
        guard !ended else { return }
        shutDown()
        let error = NSError(domain: "vn.soi", code: 1, userInfo: [NSLocalizedDescriptionKey: message, NSLocalizedFailureReasonErrorKey: message])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.finishBroadcastWithError(error) }
    }
}
