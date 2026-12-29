import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum PacketType { static let control: UInt8 = 1, config: UInt8 = 2, video: UInt8 = 3, audio: UInt8 = 4 }

enum SoiError: Error { case tooLarge, malformed, unexpected, badKey }

extension Data {
    init<T: FixedWidthInteger>(be value: T) {
        var v = value.bigEndian
        self = Swift.withUnsafeBytes(of: &v) { Data($0) }
    }
    mutating func append<T: FixedWidthInteger>(be value: T) { append(Data(be: value)) }
}

/// Gói tin: 4 byte độ dài (big-endian) rồi tới nội dung.
struct Framer {
    var limit: Int
    private var buffer = Data()
    init(limit: Int) { self.limit = limit }

    static func frame(_ payload: Data) -> Data {
        var out = Data(be: UInt32(payload.count))
        out.append(payload)
        return out
    }
    mutating func push(_ data: Data) { buffer.append(data) }
    mutating func next() throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let n = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= limit else { throw SoiError.tooLarge }
        guard buffer.count >= 4 + n else { return nil }
        let start = buffer.startIndex + 4
        let out = Data(buffer[start ..< start + n])
        buffer = Data(buffer[(start + n)...])
        return out
    }
}

/// Mã hóa AES-256-GCM hai chiều, mỗi chiều một khóa và một bộ đếm riêng.
final class SecureChannel {
    private let sendKey: SymmetricKey, receiveKey: SymmetricKey
    private var sent: UInt64 = 0, received: UInt64 = 0

    init(send: SymmetricKey, receive: SymmetricKey) { sendKey = send; receiveKey = receive }

    private static func nonce(_ n: UInt64) throws -> AES.GCM.Nonce {
        var d = Data(count: 4); d.append(be: n)
        return try AES.GCM.Nonce(data: d)
    }
    func seal(_ type: UInt8, _ body: Data) throws -> Data {
        var plain = Data(capacity: body.count + 1)
        plain.append(type); plain.append(body)
        let box = try AES.GCM.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        var out = Data(capacity: plain.count + 16)
        out.append(box.ciphertext); out.append(box.tag)
        return out
    }
    func open(_ sealed: Data) throws -> (type: UInt8, body: Data) {
        guard sealed.count >= 17 else { throw SoiError.malformed }
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(received), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        let plain = try AES.GCM.open(box, using: receiveKey)
        received += 1
        return (plain[plain.startIndex], Data(plain.dropFirst()))
    }
}
