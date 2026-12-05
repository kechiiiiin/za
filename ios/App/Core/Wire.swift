import Foundation

// 中継（relay/src/index.ts）とやりとりする JSON の形。Mac 側は ZaCore/Sources/ZaCore/Relay.swift（RelayTanto・RelayItem）。
// 形を変えるときは3か所を揃える。

/// 担当の一覧の1行
public struct PhoneTanto: Codable, Equatable, Identifiable, Hashable {
    public var id: String
    public var name: String
    /// idle / running / waiting / done / interrupted
    public var status: String
    /// running: 走り始め・done: 済んだ時刻（ISO8601）
    public var statusAt: String?
    public var preview: String
    /// 動いているタスクの数
    public var tasks: Int
    /// Mac の左の一覧のフォルダ（無ければフォルダの外）。一覧は Mac がフォルダの並び順に並べて送る
    public var folder: String?

    enum CodingKeys: String, CodingKey { case id, name, status, statusAt = "status_at", preview, tasks, folder }

    public init(id: String, name: String, status: String, statusAt: String? = nil, preview: String = "", tasks: Int = 0,
                folder: String? = nil) {
        self.id = id; self.name = name; self.status = status; self.statusAt = statusAt; self.preview = preview; self.tasks = tasks
        self.folder = folder
    }
}

/// GET /phone/state
public struct PhoneState: Codable, Equatable {
    public var tantos: [PhoneTanto]
    public var macSeen: String?
    public var now: String
    enum CodingKeys: String, CodingKey { case tantos, macSeen = "mac_seen", now }
    public init(tantos: [PhoneTanto], macSeen: String?, now: String) { self.tantos = tantos; self.macSeen = macSeen; self.now = now }
}

/// 会話の表示用の項目（Mac が整えたもの）。k: sep / restart / me / her / tools / notice /
/// working（Mac の runner が生きている間だけ末尾に1つ。text＝直近の道具・at＝最後の動き・running＝作業者の動きがある）
public struct PhoneItem: Codable, Equatable, Hashable {
    public var k: String
    public var text: String?
    public var at: String?
    public var phone: Bool?
    public var injected: Bool?
    public var attachments: Int?
    public var count: Int?
    public var failed: Int?
    public var running: Bool?
    public var number: Int?

    public init(k: String, text: String? = nil, at: String? = nil, phone: Bool? = nil, injected: Bool? = nil,
                attachments: Int? = nil, count: Int? = nil, failed: Int? = nil, running: Bool? = nil, number: Int? = nil) {
        self.k = k; self.text = text; self.at = at; self.phone = phone; self.injected = injected
        self.attachments = attachments; self.count = count; self.failed = failed; self.running = running; self.number = number
    }
}

/// GET /phone/conv/:id
public struct PhoneConv: Codable, Equatable {
    public var rev: Int
    public var items: [PhoneItem]?
    public var unchanged: Bool?
}

/// 自分が送った依頼（GET /phone/requests）
public struct PhoneRequest: Codable, Equatable, Identifiable {
    public var id: String
    public var clientID: String
    public var tantoID: String
    public var text: String
    public var createdAt: String
    public var pickedAt: String?
    public var deliveredAt: String?
    /// 添えた写真の枚数（中継が覚えている。写真そのものは Mac が受け取ったら消える）
    public var attachments: Int?

    enum CodingKeys: String, CodingKey {
        case id, clientID = "client_id", tantoID = "tanto_id", text, createdAt = "created_at",
             pickedAt = "picked_at", deliveredAt = "delivered_at", attachments
    }

    public init(id: String, clientID: String, tantoID: String, text: String, createdAt: String,
                pickedAt: String? = nil, deliveredAt: String? = nil, attachments: Int? = nil) {
        self.id = id; self.clientID = clientID; self.tantoID = tantoID; self.text = text; self.createdAt = createdAt
        self.pickedAt = pickedAt; self.deliveredAt = deliveredAt; self.attachments = attachments
    }
}

public enum ISO {
    private static let frac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    public static func parse(_ s: String?) -> Date? { s.flatMap { frac.date(from: $0) ?? plain.date(from: $0) } }
    public static func format(_ d: Date) -> String { frac.string(from: d) }
}
