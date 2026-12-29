import CoreMedia
import Foundation
import VideoToolbox

/// Thu nhỏ khung hình nếu cần rồi nén H.264 bằng phần cứng. Gọi từ một hàng đợi duy nhất.
final class VideoEncoder {
    struct Settings: Equatable { var height = 1080; var fps = 60 }

    var onConfig: (_ width: Int, _ height: Int, _ avcC: Data) -> Void = { _, _, _ in }
    var onFrame: (_ key: Bool, _ turn: UInt8, _ microseconds: UInt64, _ data: Data) -> Void = { _, _, _, _ in }
    var settings = Settings() {
        didSet {
            guard settings != oldValue else { return }
            let kept = last
            tearDown()
            // Màn hình có thể đang đứng yên, nên nén lại ngay khung hình đang có.
            if let kept { encode(kept.buffer, turn: kept.turn, forceKey: true) }
        }
    }

    private var session: VTCompressionSession?
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var source = (width: 0, height: 0)
    private var output = (width: 0, height: 0)
    private var last: (buffer: CVPixelBuffer, turn: UInt8)?
    private var lastStamp = CMTime.zero

    // Dùng trên hàng đợi trả kết quả của VideoToolbox.
    private let lock = NSLock()
    private var sentConfig: Data?
    private var generation = 0

    func encode(_ buffer: CVPixelBuffer, turn: UInt8, forceKey: Bool) {
        let size = (width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        if session == nil || size != source { guard setUp(size) else { return } }
        guard let transfer, let pool else { return }
        // Luôn chép sang bộ nhớ riêng: ReplayKit chỉ cho mượn khung hình trong lúc gọi.
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let copy = made, VTPixelTransferSessionTransferImage(transfer, from: buffer, to: copy) == noErr else { return }
        last = (copy, turn)
        submit(copy, turn, forceKey)
    }

    /// Gửi lại khung hình gần nhất dưới dạng khung khóa. Cần khi màn hình đứng yên.
    func repeatLastAsKeyframe() {
        guard let last, session != nil else { return }
        submit(last.buffer, last.turn, true)
    }
    /// Kết nối mới cần nhận lại thông số giải mã.
    func resendConfig() { lock.lock(); sentConfig = nil; lock.unlock() }

    private func submit(_ buffer: CVPixelBuffer, _ turn: UInt8, _ forceKey: Bool) {
        guard let session else { return }
        var stamp = CMClockGetTime(CMClockGetHostTimeClock())
        if stamp <= lastStamp { stamp = lastStamp + CMTime(value: 1, timescale: 1_000_000) }
        lastStamp = stamp
        let options = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let mine = generation
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: stamp, duration: .invalid,
                                                     frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample else { return }
            self?.emit(sample, turn, mine)
        }
        if status == kVTInvalidSessionErr { tearDown() } // iOS thu hồi bộ nén, ví dụ sau khi khóa máy
    }

    private func setUp(_ size: (width: Int, height: Int)) -> Bool {
        tearDown()
        source = size
        let scale = min(1, Double(settings.height) / Double(min(size.width, size.height)))
        output = (Int(Double(size.width) * scale / 2) * 2, Int(Double(size.height) * scale / 2) * 2)

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: output.width, kCVPixelBufferHeightKey: output.height,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
        VTCompressionSessionCreate(allocator: nil, width: Int32(output.width), height: Int32(output.height), codecType: kCMVideoCodecType_H264,
                                   encoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
                                   outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard let session, transfer != nil, pool != nil else { tearDown(); return false }

        // Khoảng 0,1 bit mỗi điểm ảnh, trong giới hạn 2 đến 16 Mbit/giây.
        let bits = min(16_000_000, max(2_000_000, Int(Double(output.width * output.height * settings.fps) * 0.1)))
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: settings.fps,
            kVTCompressionPropertyKey_AverageBitRate: bits,
            kVTCompressionPropertyKey_DataRateLimits: [bits / 8 * 3 / 2, 1],
            kVTCompressionPropertyKey_MaxKeyFrameInterval: settings.fps * 10,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 10,
        ]
        for (key, value) in properties { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return true
    }

    func tearDown() {
        if let session { VTCompressionSessionInvalidate(session) }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        session = nil; transfer = nil; pool = nil; last = nil
        source = (0, 0)
        lock.lock(); generation += 1; sentConfig = nil; lock.unlock()
    }

    private func emit(_ sample: CMSampleBuffer, _ turn: UInt8, _ from: Int) {
        guard let format = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(list?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        let length = CMBlockBufferGetDataLength(block)
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copied == noErr else { return }

        lock.lock()
        defer { lock.unlock() }
        guard from == generation else { return }
        if key {
            let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
            if let avcC = atoms?["avcC"] as? Data, avcC != sentConfig {
                sentConfig = avcC
                let d = CMVideoFormatDescriptionGetDimensions(format)
                onConfig(Int(d.width), Int(d.height), avcC)
            }
        }
        guard sentConfig != nil else { return } // chưa có thông số thì máy tính không giải mã được
        let time = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: 1_000_000, method: .default)
        onFrame(key, turn, UInt64(max(0, time.value)), data)
    }
}
