import AudioToolbox
import CoreMedia
import Foundation

/// Đổi âm thanh ứng dụng từ ReplayKit (thường là 16-bit big-endian) sang PCM 16-bit little-endian.
enum AudioPacker {
    static func pack(_ sample: CMSampleBuffer) -> Data? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let d = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              let block = CMSampleBufferGetDataBuffer(sample), d.mFormatID == kAudioFormatLinearPCM else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var raw = Data(count: length)
        let status = raw.withUnsafeMutableBytes { p -> OSStatus in
            guard let base = p.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard status == noErr else { return nil }

        let big = d.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let isFloat = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let planar = d.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 && d.mChannelsPerFrame > 1
        let channels = planar ? 1 : min(2, Int(d.mChannelsPerFrame))
        if planar { raw = Data(raw.prefix(length / Int(d.mChannelsPerFrame))) } // chỉ lấy kênh đầu

        var pcm: Data
        if !isFloat, d.mBitsPerChannel == 16 {
            pcm = raw
            if big { pcm.withUnsafeMutableBytes { p in let s = p.bindMemory(to: UInt16.self); for i in s.indices { s[i] = s[i].byteSwapped } } }
        } else if isFloat, d.mBitsPerChannel == 32, !big {
            let samples = raw.withUnsafeBytes { p in p.bindMemory(to: Float32.self).map { Int16(max(-1, min(1, $0)) * 32767) } }
            pcm = samples.withUnsafeBytes { Data($0) }
        } else { return nil }

        let time = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: 1_000_000, method: .default)
        var out = Data(capacity: pcm.count + 13)
        out.append(be: UInt32(d.mSampleRate))
        out.append(UInt8(channels))
        out.append(be: UInt64(max(0, time.value)))
        out.append(pcm)
        return out
    }
}
