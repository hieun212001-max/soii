import Foundation

/// Máy tính đã ghép nối, kèm khóa.
struct PairedPC: Codable, Equatable {
    var id: String
    var name: String
    var network: String
    var key: Data
    var host: String?
    var port: UInt16
    var service: String?
}

/// Trạng thái phiên chiếu, do Broadcast Extension ghi và app đọc.
struct BroadcastStatus: Codable, Equatable {
    enum State: String, Codable { case connecting, live, lost, ended }
    enum Reason: String, Codable { case wifi, unreachable }
    var state: State
    var reason: Reason?
    var updated: Date
    var isFresh: Bool { Date().timeIntervalSince(updated) < 10 }
}

/// Dữ liệu dùng chung giữa app và Broadcast Extension, nằm trong App Group.
enum SharedStore {
    static let port: UInt16 = 47800

    /// AltStore đổi tên App Group khi cài app và ghi tên mới vào ALTAppGroups.
    static let group: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let own = info["SoiAppGroup"] as? String ?? ""
        let renamed = info["ALTAppGroups"] as? [String] ?? []
        return renamed.first { $0.hasPrefix(own) } ?? own
    }()
    static let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    static var isAvailable: Bool { folder != nil }
    static var stopNotification: String { group + ".stop" }

    private static func read<T: Decodable>(_ type: T.Type, _ file: String) -> T? {
        guard let url = folder?.appendingPathComponent(file), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    private static func write<T: Encodable>(_ value: T, _ file: String) {
        guard let url = folder?.appendingPathComponent(file), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    struct Identity: Codable { var id: String; var name: String }
    static var identity: Identity {
        get {
            if let saved = read(Identity.self, "identity.json") { return saved }
            let new = Identity(id: UUID().uuidString, name: "iPhone")
            write(new, "identity.json")
            return new
        }
        set { write(newValue, "identity.json") }
    }
    static var pairings: [String: PairedPC] {
        get { read([String: PairedPC].self, "pairings.json") ?? [:] }
        set { write(newValue, "pairings.json") }
    }
    /// Máy tính mà lần chiếu kế tiếp sẽ gửi tới.
    static var targetID: String? {
        get { read([String].self, "target.json")?.first }
        set { write([newValue].compactMap { $0 }, "target.json") }
    }
    static var target: PairedPC? { targetID.flatMap { pairings[$0] } }
    static var status: BroadcastStatus? {
        get { read(BroadcastStatus.self, "status.json") }
        set { if let newValue { write(newValue, "status.json") } }
    }
}
