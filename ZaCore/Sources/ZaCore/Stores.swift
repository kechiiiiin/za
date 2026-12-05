import Foundation

/// 走っている間に書いた依頼の順番待ち（`~/.config/za/queue/<キー>.json`）
public struct QueuedRequest: Codable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var at: Date
    public init(id: String = UUID().uuidString, text: String, at: Date = Date()) {
        self.id = id; self.text = text; self.at = at
    }
}

public struct RequestQueue {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    private func url(_ key: String) -> URL { dir.appendingPathComponent("\(key).json") }

    public func items(_ key: String) -> [QueuedRequest] {
        JSONIO.read([QueuedRequest].self, from: url(key)) ?? []
    }

    @discardableResult
    public func enqueue(_ key: String, text: String, at: Date = Date()) throws -> QueuedRequest {
        var list = items(key)
        let q = QueuedRequest(text: text, at: at)
        list.append(q)
        try JSONIO.write(list, to: url(key))
        return q
    }

    /// 先頭を取り出す（無ければ nil）
    public func popFirst(_ key: String) throws -> QueuedRequest? {
        var list = items(key)
        guard !list.isEmpty else { return nil }
        let first = list.removeFirst()
        try save(key, list)
        return first
    }

    public func remove(_ key: String, id: String) throws {
        try save(key, items(key).filter { $0.id != id })
    }

    private func save(_ key: String, _ list: [QueuedRequest]) throws {
        if list.isEmpty { try? FileManager.default.removeItem(at: url(key)) }
        else { try JSONIO.write(list, to: url(key)) }
    }
}

/// 走っている間に送った依頼の受け箱（`<stateDir>/<キー>.inbox/`）。
/// フック（inbox-hook.sh）が走っている claude の中から古い順に拾って jsonl に za-inject として差し込む。
/// 走っていないときの送信（RequestQueue）とは別の置き場。
public struct Inbox {
    public let stateDir: URL
    public init(stateDir: URL) { self.stateDir = stateDir }

    public func dir(_ key: String) -> URL { stateDir.appendingPathComponent("\(key).inbox") }
    public func deliveredDir(_ key: String) -> URL { dir(key).appendingPathComponent("delivered") }

    /// 原子的に書く（一時名で書いて rename）。
    /// fromTask を渡すとタスクの作業者からの知らせ（名前に `-task<番号>-` を入れて送り手の区別を残す）。
    /// fromPhone は iPhone から中継を通って届いた依頼（名前に `-iphone-`）
    @discardableResult
    public func add(_ key: String, text: String, at: Date = Date(), fromTask: Int? = nil, fromPhone: Bool = false) throws -> URL {
        let d = dir(key)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let from = fromTask.map { "task\($0)-" } ?? (fromPhone ? "iphone-" : "")
        let name = "\(Inbox.stamp(at))-\(from)\(UUID().uuidString.lowercased()).txt"
        let final = d.appendingPathComponent(name)
        let tmp = d.appendingPathComponent(".\(name).tmp")
        try text.write(to: tmp, atomically: false, encoding: .utf8)
        try FileManager.default.moveItem(at: tmp, to: final)
        return final
    }

    /// まだフックに拾われていない、利用者が送った件数（delivered・タスクからの知らせは数えない）
    public func pendingCount(_ key: String) -> Int { pendingNames(key).filter { Inbox.fromTask($0) == nil }.count }

    /// 受け箱のファイル名から送り手を読む: タスクからの知らせならその番号、利用者なら nil
    public static func fromTask(_ name: String) -> Int? {
        guard let r = name.range(of: #"-task([0-9]+)-[0-9a-f]{8}-"#, options: .regularExpression) else { return nil }
        let digits = name[r].dropFirst(5).prefix { $0.isNumber }
        return Int(digits)
    }

    /// 受け箱のファイル名から: iPhone から中継を通って届いた依頼か
    public static func fromPhone(_ name: String) -> Bool {
        name.range(of: #"-iphone-[0-9a-f]{8}-"#, options: .regularExpression) != nil
    }

    /// まだ拾われていない受け箱のファイル（古い順・利用者もタスクも）
    public func pendingFiles(_ key: String) -> [URL] { pendingNames(key).map { dir(key).appendingPathComponent($0) } }

    /// 拾われないまま残った1件を自分の物にする（delivered へ mv できたら本文と送り手を返す）
    public func take(_ url: URL) -> (text: String, fromTask: Int?)? {
        let d = url.deletingLastPathComponent().appendingPathComponent("delivered")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let dst = d.appendingPathComponent(url.lastPathComponent)
        guard (try? FileManager.default.moveItem(at: url, to: dst)) != nil,
              let text = try? String(contentsOf: dst, encoding: .utf8) else { return nil }
        return (text, Inbox.fromTask(url.lastPathComponent))
    }

    func pendingNames(_ key: String) -> [String] {
        let d = dir(key)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return [] }
        return items.filter { $0.hasSuffix(".txt") && !$0.hasPrefix(".") }.sorted()
    }

    static func stamp(_ at: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: at).replacingOccurrences(of: ":", with: "")
    }
}

/// ヘスティアの会話（複数持てる）。`~/.config/za/hestia-threads.json`
public struct HestiaThread: Codable, Equatable, Identifiable {
    /// 会話キー（hestia-<uuid>）＝ jsonl の名前
    public var key: String
    public var title: String
    public var created: Date
    public var updated: Date
    public var id: String { key }

    public static let untitled = "新しい会話"

    /// 題は最初の発言から（改行は空白に・16字）
    public static func title(from message: String) -> String {
        let one = message.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if one.isEmpty { return "スクショ" }
        return String(one.prefix(16))
    }

    /// 左の一覧の右に出す「いつ」（今日 8:10・昨日・12/2）
    public static func whenLabel(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) {
            let c = calendar.dateComponents([.hour, .minute], from: d)
            return String(format: "今日 %d:%02d", c.hour ?? 0, c.minute ?? 0)
        }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "昨日" }
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }
}

public struct HestiaThreadStore {
    public let url: URL
    public init(url: URL) { self.url = url }

    /// 新しい順
    public func load() -> [HestiaThread] {
        (JSONIO.read([HestiaThread].self, from: url) ?? []).sorted { $0.updated > $1.updated }
    }

    public func save(_ list: [HestiaThread]) throws { try JSONIO.write(list, to: url) }

    @discardableResult
    public func create(now: Date = Date()) throws -> HestiaThread {
        let t = HestiaThread(key: "hestia-" + UUID().uuidString.lowercased(), title: HestiaThread.untitled,
                             created: now, updated: now)
        try save([t] + load())
        return t
    }

    /// 発言したとき: 題が未定なら最初の発言から決め、更新時刻を進める
    @discardableResult
    public func touch(_ key: String, message: String, now: Date = Date()) throws -> [HestiaThread] {
        var list = load()
        if let i = list.firstIndex(where: { $0.key == key }) {
            if list[i].title == HestiaThread.untitled { list[i].title = HestiaThread.title(from: message) }
            list[i].updated = now
        } else {
            list.append(HestiaThread(key: key, title: HestiaThread.title(from: message), created: now, updated: now))
        }
        try save(list)
        return load()
    }
}
