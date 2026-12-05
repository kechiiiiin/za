import Foundation

/// 状態バッジの色の種類（Mac の座の Badge.Kind と同じ）
public enum BadgeKind: String { case idle, run, wait, done, stop }

public struct PhoneBadge: Equatable {
    public var text: String
    public var kind: BadgeKind
    public init(_ text: String, _ kind: BadgeKind) { self.text = text; self.kind = kind }
}

/// 一覧の1区切り（フォルダ1つ、またはフォルダの外）
public struct PhoneSection: Equatable {
    /// nil ＝ フォルダの外
    public var folder: String?
    public var tantos: [PhoneTanto]
    public init(folder: String?, tantos: [PhoneTanto]) { self.folder = folder; self.tantos = tantos }
}

public enum TantoRules {
    /// 担当の群: 0 確認待ち・1 動いている（指示役が走っている・動いているタスクがある）・2 そのほか（Mac と同じ）。
    /// たたんだフォルダの見出しの数に使う
    public static func group(_ t: PhoneTanto) -> Int {
        if t.status == "waiting" { return 0 }
        if t.status == "running" || t.tasks > 0 { return 1 }
        return 2
    }

    /// フォルダの名前（前後の空白を落とし、空なら nil）
    public static func folder(_ t: PhoneTanto) -> String? {
        guard let f = t.folder?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else { return nil }
        return f
    }

    /// フォルダごとに並べる（Mac と同じ: フォルダは出てくる順＝Mac のフォルダの並び順・中は届いた順・フォルダの外は最後）。
    /// 空のフォルダは届かないので出ない
    public static func sections(_ list: [PhoneTanto]) -> [PhoneSection] {
        var order: [String] = []
        for t in list { if let f = folder(t), !order.contains(f) { order.append(f) } }
        var out = order.map { f in PhoneSection(folder: f, tantos: list.filter { folder($0) == f }) }
        let outside = list.filter { folder($0) == nil }
        if !outside.isEmpty { out.append(PhoneSection(folder: nil, tantos: outside)) }
        return out
    }

    /// たたんだフォルダの見出しに出す数（確認待ち・動いている）
    public static func counts(_ list: [PhoneTanto]) -> (waiting: Int, running: Int) {
        (list.filter { group($0) == 0 }.count, list.filter { group($0) == 1 }.count)
    }

    /// たたんだフォルダの覚え方（UserDefaults に改行区切りで）
    public static func decodeFolds(_ s: String) -> Set<String> { Set(s.split(separator: "\n").map(String.init)) }
    public static func encodeFolds(_ set: Set<String>) -> String { set.sorted().joined(separator: "\n") }

    /// 一覧のバッジ。header: 会話の見出しの小さな状態
    public static func badge(_ t: PhoneTanto, now: Date) -> PhoneBadge {
        let at = ISO.parse(t.statusAt)
        switch t.status {
        case "waiting": return PhoneBadge("確認待ち", .wait)
        case "running":
            let m = max(1, Int((now.timeIntervalSince(at ?? now) / 60).rounded()))
            return PhoneBadge("動いている \(m)分", .run)
        default: break
        }
        if t.tasks > 0 { return PhoneBadge("タスク \(t.tasks)", .run) }
        switch t.status {
        case "done":
            guard let at else { return PhoneBadge("済み", .done) }
            let m = max(0, Int((now.timeIntervalSince(at) / 60).rounded()))
            return PhoneBadge(m < 120 ? "済み \(m)分前" : "済み \(m / 60)時間前", .done)
        case "interrupted": return PhoneBadge("中断", .stop)
        default: return PhoneBadge("待機", .idle)
        }
    }
}

/// Mac とつながっているか（Mac の座は開いている間、数秒ごとに中継へ来る）
public enum MacLink: Equatable {
    case connected(seconds: Int)
    case closed
    case unknown

    /// これより長く来ていなければ「座が閉じている」
    public static let closedAfter: TimeInterval = 30

    /// serverNow は中継の時計（state を受け取った時刻）・elapsed はその後こちらで過ぎた秒
    public static func of(macSeen: String?, serverNow: String?, elapsed: TimeInterval) -> MacLink {
        guard let seen = ISO.parse(macSeen) else { return macSeen == nil && serverNow != nil ? .closed : .unknown }
        guard let now = ISO.parse(serverNow) else { return .unknown }
        let s = max(0, now.timeIntervalSince(seen) + max(0, elapsed))
        return s > closedAfter ? .closed : .connected(seconds: Int(s.rounded()))
    }

    public var text: String {
        switch self {
        case .connected(let s): return "● Mac とつながっています（\(s)秒前）"
        case .closed: return "● Mac の座が閉じています。送った依頼は座を開いたときに届きます"
        case .unknown: return "中継につないでいます…"
        }
    }

    public var isClosed: Bool { self == .closed }
}

/// 送った依頼の吹き出し（会話にまだ出ていない分）
public struct PendingBubble: Equatable, Identifiable {
    public enum Phase: Equatable { case sending, failed, delivered }
    public var id: String
    public var text: String
    public var phase: Phase
    /// 添えた写真の枚数
    public var attachments: Int = 0

    public var caption: String {
        switch phase {
        case .sending: return "送信中"
        case .failed: return "送れていません。つながったら送り直します"
        case .delivered: return "Mac に届きました"
        }
    }
}

/// まだ中継に届いていない、この iPhone の送信（client_id で中継と突き合わせる）
public struct LocalSend: Equatable, Codable {
    public var clientID: String
    public var tantoID: String
    public var text: String
    public var created: Date
    public var failed: Bool
    /// 添えた写真の枚数（写真そのものは Store が端末のキャッシュに client_id ごとに置く）
    public var attachments: Int
    public init(clientID: String, tantoID: String, text: String, created: Date, failed: Bool = false, attachments: Int = 0) {
        self.clientID = clientID; self.tantoID = tantoID; self.text = text; self.created = created; self.failed = failed
        self.attachments = attachments
    }

    enum CodingKeys: String, CodingKey { case clientID, tantoID, text, created, failed, attachments }

    /// 写真の前に保存した控え（attachments が無い）も読めるように
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        clientID = try c.decode(String.self, forKey: .clientID)
        tantoID = try c.decode(String.self, forKey: .tantoID)
        text = try c.decode(String.self, forKey: .text)
        created = try c.decode(Date.self, forKey: .created)
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        attachments = try c.decodeIfPresent(Int.self, forKey: .attachments) ?? 0
    }
}

public enum PendingRules {
    /// 届いた依頼を吹き出しで出し続ける長さ（会話に現れなかったとき）
    public static let deliveredWindow: TimeInterval = 30 * 60

    /// 会話の下に出す「送った依頼」の吹き出し。
    /// 会話（Mac が写したもの）に iPhone からの依頼として同じ本文が現れたら、そちらに任せて出さない
    public static func bubbles(local: [LocalSend], server: [PhoneRequest], items: [PhoneItem], now: Date) -> [PendingBubble] {
        var shown: [String: Int] = [:]
        for i in items where i.k == "me" && i.phone == true { shown[ConvRules.meText(i).body, default: 0] += 1 }
        var out: [PendingBubble] = []
        let serverClients = Set(server.map(\.clientID))
        // 古い順に突き合わせる（会話に同じ本文が2回あれば、古い2件が会話に出たと見なす）
        for r in server.sorted(by: { $0.createdAt < $1.createdAt }) {
            if let n = shown[r.text], n > 0 { shown[r.text] = n - 1; continue }
            if r.deliveredAt != nil {
                guard let d = ISO.parse(r.deliveredAt), now.timeIntervalSince(d) < deliveredWindow else { continue }
                out.append(PendingBubble(id: r.clientID, text: r.text, phase: .delivered, attachments: r.attachments ?? 0))
            } else {
                out.append(PendingBubble(id: r.clientID, text: r.text, phase: .sending, attachments: r.attachments ?? 0))
            }
        }
        for l in local.sorted(by: { $0.created < $1.created }) where !serverClients.contains(l.clientID) {
            out.append(PendingBubble(id: l.clientID, text: l.text, phase: l.failed ? .failed : .sending, attachments: l.attachments))
        }
        return out
    }
}

/// 会話の並びの見せ方
public enum ConvRules {
    /// 指示役の言葉の最後の目印（【確認待ち】【済み】）の行を分ける
    public static func marker(_ text: String) -> (body: String, marker: String?, kind: BadgeKind?) {
        var lines = text.components(separatedBy: "\n")
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last?.trimmingCharacters(in: .whitespaces) else { return (text, nil, nil) }
        for (tag, kind) in [("【確認待ち】", BadgeKind.wait), ("【済み】", .done), ("【配布済み】", .done)] where last.contains(tag) {
            lines.removeLast()
            return (lines.joined(separator: "\n"), last, kind)
        }
        return (text, nil, nil)
    }

    /// 依頼の吹き出しの本文と写真の枚数。Mac は `添付: <パス>` の行を外して件数（attachments）で写すが、
    /// 本文に行が残って届いても生のパスは見せず、枚数に数える
    public static func meText(_ i: PhoneItem) -> (body: String, photos: Int) {
        var lines = (i.text ?? "").components(separatedBy: "\n")
        var n = 0
        while let last = lines.last, last.hasPrefix("添付: ") { lines.removeLast(); n += 1 }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty, n > 0 { lines.removeLast() }
        return (lines.joined(separator: "\n"), (i.attachments ?? 0) + n)
    }

    /// 依頼の吹き出しの下の小さな文字
    public static func caption(_ i: PhoneItem) -> String? {
        var parts: [String] = []
        if i.phone == true { parts.append("Mac に届きました") }
        if i.injected == true { parts.append("作業の途中で渡しました") }
        let n = meText(i).photos
        if n > 0 { parts.insert(photosText(n), at: 0) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 「写真 2枚」
    public static func photosText(_ n: Int) -> String { "写真 \(n)枚" }

    /// 道具の行（たたんだもの）
    public static func toolsText(_ i: PhoneItem) -> String {
        var s = "▸ 道具 \(i.count ?? 0)件"
        if let f = i.failed, f > 0 { s += " · ✗ \(f)件" }
        if i.running == true { s += " · 動いています" }
        return s
    }

    /// 最後の動きからこれだけ過ぎたら「止まっているかも」（Mac の WorkingLine.staleAfter と同じ）
    public static let workingStaleAfter: TimeInterval = 10 * 60

    /// 末尾の作業中の行（k == "working"）。「作業者が動いています · 最後の動き 1分前 · DaVinci を操作」
    /// Mac の ZaCore WorkingLine.text と同じ組み立て
    public static func workingText(_ i: PhoneItem, now: Date) -> (text: String, stale: Bool) {
        var parts = [i.running == true ? "作業者が動いています" : "動いています"]
        var stale = false
        if let at = ISO.parse(i.at) {
            let sec = max(0, now.timeIntervalSince(at))
            stale = sec >= workingStaleAfter
            parts.append("最後の動き \(ago(sec))" + (stale ? "（止まっているかも）" : ""))
        }
        if let t = i.text, !t.isEmpty { parts.append(t) }
        return (parts.joined(separator: " · "), stale)
    }

    /// たった今・3分前・1時間5分前
    public static func ago(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "たった今" }
        if m < 60 { return "\(m)分前" }
        return m % 60 == 0 ? "\(m / 60)時間前" : "\(m / 60)時間\(m % 60)分前"
    }

    /// 会話の末尾の作業中の行（無ければ nil）
    public static func working(_ items: [PhoneItem]) -> PhoneItem? {
        items.last.flatMap { $0.k == "working" ? $0 : nil }
    }

    public static func noticeTitle(_ i: PhoneItem) -> String {
        i.number.map { "⚑ タスク #\($0) からの知らせ" } ?? "⚑ タスクからの知らせ"
    }
}

/// 依頼の欄: 本文か写真があり、日本語の変換中（確定していない文字がある）でなければ送れる
public enum ComposerPolicy {
    /// 1つの依頼に添えられる写真の数（中継の MAX_ATTACHMENTS と同じ）
    public static let maxPhotos = 4

    public static func canSend(text: String, hasMarkedText: Bool, photos: Int = 0) -> Bool {
        !hasMarkedText && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photos > 0)
    }
}
