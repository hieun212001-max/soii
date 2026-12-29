import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Phía iPhone của giao thức ghép nối. Không phụ thuộc mạng: đưa tin nhận được vào, lấy bước tiếp theo ra.
/// Phía máy tính ở windows/src/server.js. Mô tả ở docs/giao-thuc.md.
final class Handshake {
    enum Step {
        case send(Data)
        case needCode
        case open(SecureChannel, newKey: Data?)
        case refused(String)
    }
    struct Computer { var id = "", name = "", network = "" }

    static let digits = 6
    private(set) var computer = Computer()
    private let hello: Data
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let savedKey: Data?
    private var secret = Data(), transcript = Data()
    private var code: [UInt8] = [], round = 0
    private var nonce = Data(), theirs = Data()
    private var newKey: Data?
    private var keys: (confirm: SymmetricKey, phone: SymmetricKey, pc: SymmetricKey)?
    private var stage = "hello"

    init(role: String, id: String, name: String, savedKey: Data?) {
        self.savedKey = savedKey
        let object: [String: Any] = [
            "t": "hello", "v": 1, "role": role, "id": id, "name": name, "paired": savedKey != nil,
            "pub": privateKey.publicKey.rawRepresentation.base64EncodedString(),
            "nonce": Self.random(16).base64EncodedString(),
        ]
        hello = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    func start() -> Data { hello }

    func enter(code text: String) throws -> Data {
        let bytes = Array(text.utf8)
        guard stage == "code", bytes.count == Self.digits, bytes.allSatisfy({ (48 ... 57).contains($0) }) else { throw SoiError.unexpected }
        code = bytes
        round = 0
        return try commit()
    }

    func receive(_ raw: Data) throws -> [Step] {
        guard let m = try JSONSerialization.jsonObject(with: raw) as? [String: Any], let t = m["t"] as? String else { throw SoiError.malformed }
        switch (stage, t) {
        case (_, "error"):
            stage = "closed"
            return [.refused(m["code"] as? String ?? "")]

        case ("hello", "hello"):
            let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Self.bytes(m["pub"]))
            secret = try privateKey.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Data($0) }
            transcript = Data(SHA256.hash(data: hello + raw))
            computer = Computer(id: m["id"] as? String ?? "", name: m["name"] as? String ?? "", network: m["network"] as? String ?? "")
            if m["paired"] as? Bool == true {
                guard let savedKey else { throw SoiError.unexpected }
                return [.send(try prove(with: savedKey))]
            }
            stage = "code"
            return [.needCode]

        case ("commit", "commit"):
            guard m["i"] as? Int == round else { throw SoiError.unexpected }
            theirs = try Self.bytes(m["c"])
            stage = "reveal"
            return [.send(try json(["t": "reveal", "i": round, "n": nonce.base64EncodedString()]))]

        case ("reveal", "reveal"):
            guard m["i"] as? Int == round else { throw SoiError.unexpected }
            let n = try Self.bytes(m["n"])
            guard n.count == 32, HMAC<SHA256>.isValidAuthenticationCode(theirs, authenticating: message("W"), using: SymmetricKey(data: n)) else {
                stage = "closed"
                return [.refused("wrong-code")]
            }
            round += 1
            if round < Self.digits { return [.send(try commit())] }
            let key = Self.derive(secret, transcript, "soi pairing").withUnsafeBytes { Data($0) }
            newKey = key
            return [.send(try prove(with: key))]

        case ("proof", "proof"):
            guard let keys, HMAC<SHA256>.isValidAuthenticationCode(try Self.bytes(m["m"]), authenticating: Data("pc".utf8), using: keys.confirm) else { throw SoiError.badKey }
            stage = "open"
            return [.open(SecureChannel(send: keys.phone, receive: keys.pc), newKey: newKey)]

        default:
            throw SoiError.unexpected
        }
    }

    private func message(_ role: Character) -> Data {
        var d = transcript
        d.append(contentsOf: [role.asciiValue ?? 0, UInt8(round), code[round]])
        return d
    }
    private func commit() throws -> Data {
        nonce = Self.random(32)
        stage = "commit"
        let c = Data(HMAC<SHA256>.authenticationCode(for: message("P"), using: SymmetricKey(data: nonce)))
        return try json(["t": "commit", "i": round, "c": c.base64EncodedString()])
    }
    private func prove(with key: Data) throws -> Data {
        let ikm = secret + key
        let k = (confirm: Self.derive(ikm, transcript, "soi confirm"), phone: Self.derive(ikm, transcript, "soi phone->pc"), pc: Self.derive(ikm, transcript, "soi pc->phone"))
        keys = k
        stage = "proof"
        let proof = Data(HMAC<SHA256>.authenticationCode(for: Data("phone".utf8), using: k.confirm))
        return try json(["t": "proof", "m": proof.base64EncodedString()])
    }

    private func json(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: o) }
    private static func bytes(_ v: Any?) throws -> Data {
        guard let s = v as? String, let d = Data(base64Encoded: s) else { throw SoiError.malformed }
        return d
    }
    private static func derive(_ ikm: Data, _ salt: Data, _ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: Data(info.utf8), outputByteCount: 32)
    }
    private static func random(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0 ..< n).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }
}
