import Foundation

// 中継（relay/・Cloudflare Worker＋D1）との行き来。iPhone の座が担当の一覧と会話を読み、依頼を置く。
// Mac の座は開いている間、数秒ごとに: 依頼を取りに行く → 利用者が入力欄から送ったのと同じ経路で渡す → delivered を返す →
// 担当の一覧・状態・会話が変わっていれば写す。
// `~/.config/za/relay.json`（{"url": "...", "macToken": "..."}）があるときだけ動く。無ければ何もしない。
// 合言葉はログにも知らせにも出さない。通信の失敗で座を止めない（控えめにやり直す）。
//
// 中継とやりとりする JSON の形は relay/src/index.ts と ios/App/Core/Wire.swift と揃える。

/// `~/.config/za/relay.json`
public struct RelaySettings: Codable, Equatable {
    public var url: String
    public var macToken: String
    public init(url: String, macToken: String) { self.url = url; self.macToken = macToken }

    /// 使える形か（https・合言葉が空でない）
    public var baseURL: URL? {
        guard !macToken.trimmingCharacters(in: .whitespaces).isEmpty,
              let u = URL(string: url.trimmingCharacters(in: .whitespaces)),
              u.scheme == "https" || u.host == "127.0.0.1" || u.host == "localhost" else { return nil }
        return u
    }
}

extension ConfigStore {
    public var relayURL: URL { dir.appendingPathComponent("relay.json") }
    /// 渡し終えた iPhone の依頼の id（同じ依頼を二度渡さない。直近の分だけ）
    public var relayHandledURL: URL { dir.appendingPathComponent("relay-handled.json") }

    /// relay.json があって使える形のときだけ返す（無い・壊れている・空なら nil ＝中継と行き来しない）
    public func loadRelay() -> RelaySettings? {
        guard let s = JSONIO.read(RelaySettings.self, from: relayURL), s.baseURL != nil else { return nil }
        return s
    }
}

// MARK: - 中継とやりとりする形

/// 担当の一覧の1行（PUT /mac/state）
public struct RelayTanto: Codable, Equatable {
    public var id: String
    public var name: String
    /// idle / running / waiting / done / interrupted（TantoState.code）
    public var status: String
    /// running: 走り始め・done: 済んだ時刻（ISO8601）
    public var statusAt: String?
    /// 最後の一言
    public var preview: String
    /// 動いているタスクの数
    public var tasks: Int
    /// 左の一覧のフォルダ（無ければフォルダの外）。一覧はフォルダの並び順に並べて送る（iPhone は出てくる順にまとめる）
    public var folder: String?

    enum CodingKeys: String, CodingKey { case id, name, status, statusAt = "status_at", preview, tasks, folder }

    public init(id: String, name: String, status: String, statusAt: String?, preview: String, tasks: Int, folder: String? = nil) {
        self.id = id; self.name = name; self.status = status; self.statusAt = statusAt; self.preview = preview; self.tasks = tasks
        self.folder = folder
    }
}

/// 会話の表示用の項目1つ（PUT /mac/conv/:id）。k で種類を分ける:
/// sep（日付の区切り）・restart（会話を始め直した）・me（依頼）・her（指示役の言葉・全文）・
/// tools（続いた道具の行をたたんだもの・件数）・notice（タスクの知らせ）・
/// working（runner が生きている間だけ末尾に1つ。text＝直近の道具・at＝最後の動き・running＝作業者の動きがある）
public struct RelayItem: Codable, Equatable {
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

/// iPhone から届いた依頼（GET /mac/requests）。attachments は添えた写真の id（中身は GET /mac/attachments/:id）
public struct RelayRequest: Codable, Equatable {
    public var id: String
    public var tantoID: String
    public var text: String
    public var createdAt: String?
    public var attachments: [String]?

    enum CodingKeys: String, CodingKey { case id, tantoID = "tanto_id", text, createdAt = "created_at", attachments }

    public init(id: String, tantoID: String, text: String, createdAt: String? = nil, attachments: [String]? = nil) {
        self.id = id; self.tantoID = tantoID; self.text = text; self.createdAt = createdAt; self.attachments = attachments
    }
}

// MARK: - 写すものを作る（画面に依らない）

public enum RelayMirror {
    /// 写す会話の項目の数（直近の分）
    public static let itemLimit = 150
    /// 1つの文の長さの上限（中継の1行を太らせない）
    public static let textLimit = 12000

    public static func tanto(_ t: Tanto, state: TantoState, runningTasks: Int, transcript: Transcript) -> RelayTanto {
        let at: Date?
        switch state {
        case .running(let since): at = since
        case .done(_, let d): at = d
        default: at = nil
        }
        return RelayTanto(id: t.id, name: t.name, status: state.code, statusAt: at.map(ZaTime.format),
                          preview: preview(transcript), tasks: runningTasks, folder: FolderRules.normalize(t.folder))
    }

    /// 最後の一言: 指示役の最後の言葉の、最後の空でない行（長ければ切る）
    public static func preview(_ t: Transcript) -> String {
        for item in t.items.reversed() {
            if case .assistant(let text, _) = item,
               let line = text.split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) {
                return String(line.prefix(120))
            }
        }
        return ""
    }

    /// 担当の会話を、iPhone に出す項目に直す。作業者の行は出さない（Mac の指示役の会話と同じ）。
    /// 続いた道具はいつも1つにたたんで件数だけ
    public static func items(_ t: Transcript, now: Date, pidAlive: Bool, limit: Int = itemLimit) -> [RelayItem] {
        let tools = Dictionary(uniqueKeysWithValues: ToolRow.rows(t, now: now, pidAlive: pidAlive).map { ($0.id, $0) })
        let list = LeaderConversation.items(t.items)
        var out: [RelayItem] = []
        var i = 0
        func stamp(_ d: Date?) -> String? { d.map(ZaTime.format) }
        func clip(_ s: String) -> String { s.count > textLimit ? String(s.prefix(textLimit)) + "\n…" : s }
        while i < list.count {
            switch list[i] {
            case .separator(let s):
                out.append(RelayItem(k: "sep", text: s))
            case .restart(let at):
                out.append(RelayItem(k: "restart", at: stamp(at)))
            case .stopped:
                // iPhone 側に新しい種類を足さないよう、区切りの行として写す
                out.append(RelayItem(k: "sep", text: "あなたが止めました"))
            case .request(let text, let at, let injected, let phone):
                let (body, atts) = MessageAttachments.split(text ?? "（依頼の本文は記録されていません）")
                out.append(RelayItem(k: "me", text: clip(body), at: stamp(at), phone: phone ? true : nil,
                                     injected: injected ? true : nil, attachments: atts.isEmpty ? nil : atts.count))
            case .assistant(let text, let at):
                out.append(RelayItem(k: "her", text: clip(text), at: stamp(at)))
            case .taskNotice(let number, let text, let at, let injected):
                out.append(RelayItem(k: "notice", text: clip(text), at: stamp(at), injected: injected ? true : nil, number: number))
            case .tool:
                var rows: [ToolRow] = []
                while i < list.count, case .tool(let id) = list[i] {
                    if let r = tools[id] { rows.append(r) }
                    i += 1
                }
                let g = ToolGroup.make(rows)
                out.append(RelayItem(k: "tools", count: g.count, failed: g.failedCount > 0 ? g.failedCount : nil,
                                     running: g.isRunning ? true : nil))
                continue
            case .worker:
                break
            }
            i += 1
        }
        out = Array(out.suffix(limit))
        // 作業中の行（runner が生きている間だけ・いつも末尾）。最後の動きの「n分前」は iPhone が組み立てる
        // （ここで文にすると1分ごとに会話を写し直すことになる）
        if let w = WorkingLine.of(t, pidAlive: pidAlive) {
            out.append(RelayItem(k: "working", text: w.tool, at: stamp(w.lastAt), running: w.byWorker ? true : nil))
        }
        return out
    }
}

// MARK: - 送受信

public protocol RelayTransport: AnyObject {
    /// path は `/mac/...`。返すのは HTTP の状態番号と本文
    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, data: Data)
}

public enum RelayError: Error, CustomStringConvertible, Equatable {
    case status(Int)
    case badResponse
    public var description: String {
        switch self {
        case .status(let s): return "中継が \(s) を返しました"
        case .badResponse: return "中継の返事が読めません"
        }
    }
}

/// 本物の送受信（URLSession・Bearer）。合言葉は Authorization にだけ載せ、エラーの文言には入れない
public final class HTTPRelayTransport: RelayTransport {
    let base: URL
    let token: String
    let session: URLSession

    public init?(settings: RelaySettings, session: URLSession? = nil) {
        guard let b = settings.baseURL else { return nil }
        base = b
        token = settings.macToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 10
            c.timeoutIntervalForResource = 20
            c.requestCachePolicy = .reloadIgnoringLocalCacheData
            c.waitsForConnectivity = false
            self.session = URLSession(configuration: c)
        }
    }

    public func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, data: Data) {
        var u = base
        for part in path.split(separator: "/") { u.appendPathComponent(String(part)) }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await session.data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw RelayError.badResponse }
        return (h.statusCode, data)
    }
}

// MARK: - 行き来の芯

/// 中継との行き来。座の見張り（AppModel）が数秒ごとに `run` を呼ぶ。
@MainActor
public final class RelaySync {
    public struct Snapshot {
        public var tantos: [RelayTanto]
        public var convs: [String: [RelayItem]]
        public init(tantos: [RelayTanto], convs: [String: [RelayItem]]) { self.tantos = tantos; self.convs = convs }
    }

    /// ふだんの間隔
    public static let interval: TimeInterval = 3
    /// 失敗が続いたときの最長の間隔
    public static let maxBackoff: TimeInterval = 60
    /// 写したものを覚えていても、この間隔で全部写し直す（中継の D1 を作り直したときなどに追いつく）
    public static let fullResend: TimeInterval = 300
    static let handledKeep = 300

    let transport: RelayTransport
    let handledURL: URL?
    /// iPhone の写真を置く場所（Mac で貼った画像と同じ `<stateDir>/attachments`）。nil なら写真つきの依頼は渡さない
    let attachmentsDir: URL?
    public private(set) var handled: [String]
    private var lastState: Data?
    private var lastConv: [String: Data] = [:]
    private var lastFull: Date = .distantPast
    public private(set) var failures = 0
    public private(set) var nextAttempt: Date = .distantPast
    public private(set) var inFlight = false
    /// 最後の失敗（画面には出さない・調べるとき用。合言葉は入らない）
    public private(set) var lastError: String?

    public init(transport: RelayTransport, handledURL: URL?, attachmentsDir: URL? = nil) {
        self.transport = transport
        self.handledURL = handledURL
        self.attachmentsDir = attachmentsDir
        handled = handledURL.flatMap { JSONIO.read([String].self, from: $0) } ?? []
    }

    public func isDue(_ now: Date) -> Bool { !inFlight && now >= nextAttempt }

    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()

    /// 1回分: 依頼を受け取って渡す → delivered → 状態と会話を写す。
    /// deliver は「同じ会話の経路に渡せたか」。渡せなければ delivered を返さない（中継が後でもう一度出す）。
    /// snapshot は依頼を渡した後に呼ぶ（渡した分の状態の変化も同じ回で写せるように）。
    @discardableResult
    public func run(now: Date, snapshot: () -> Snapshot, deliver: (RelayRequest) -> Bool) async -> Bool {
        guard !inFlight else { return false }
        inFlight = true
        defer { inFlight = false }
        do {
            try await exchange(now: now, snapshot: snapshot, deliver: deliver)
            failures = 0
            lastError = nil
            nextAttempt = now.addingTimeInterval(RelaySync.interval)
            return true
        } catch {
            failures += 1
            lastError = "\(error)"
            let wait = min(RelaySync.maxBackoff, RelaySync.interval * pow(2, Double(min(failures, 6))))
            nextAttempt = now.addingTimeInterval(wait)
            return false
        }
    }

    private func exchange(now: Date, snapshot: () -> Snapshot, deliver: (RelayRequest) -> Bool) async throws {
        // 1. 依頼（Mac の最終接続もここで進む）
        let (st, data) = try await transport.send("GET", "/mac/requests", body: nil)
        guard st == 200 else { throw RelayError.status(st) }
        struct List: Decodable { var requests: [RelayRequest] }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw RelayError.badResponse }
        for r in list.requests {
            if !handled.contains(r.id) {
                // 写真つきなら先に取ってきて保存し、本文に `添付: <パス>` を積む。取れなければ delivered にせず次の回に
                guard let ready = await fetchAttachments(r) else { continue }
                guard deliver(ready.request) else {
                    for u in ready.files { try? FileManager.default.removeItem(at: u) }
                    continue
                }
                remember(r.id)
            }
            let (s2, _) = try await transport.send("POST", "/mac/requests/\(r.id)/delivered", body: nil)
            guard s2 == 200 || s2 == 404 else { throw RelayError.status(s2) }
        }

        // 2. 状態と会話（変わったものだけ）
        if now.timeIntervalSince(lastFull) >= RelaySync.fullResend {
            lastState = nil
            lastConv = [:]
            lastFull = now
        }
        let snap = snapshot()
        struct StateBody: Encodable { var tantos: [RelayTanto] }
        let stateData = try encoder.encode(StateBody(tantos: snap.tantos))
        if stateData != lastState {
            let (s3, _) = try await transport.send("PUT", "/mac/state", body: stateData)
            guard s3 == 200 else { throw RelayError.status(s3) }
            lastState = stateData
            // 一覧が変わった（担当が消えた）なら、会話の覚えも一覧に合わせる
            let ids = Set(snap.tantos.map(\.id))
            lastConv = lastConv.filter { ids.contains($0.key) }
        }
        struct ConvBody: Encodable { var items: [RelayItem] }
        for t in snap.tantos {
            guard let items = snap.convs[t.id] else { continue }
            let d = try encoder.encode(ConvBody(items: items))
            guard d != lastConv[t.id] else { continue }
            let (s4, _) = try await transport.send("PUT", "/mac/conv/\(t.id)", body: d)
            guard s4 == 200 else { throw RelayError.status(s4) }
            lastConv[t.id] = d
        }
    }

    /// 依頼に添えた写真を取ってきて attachmentsDir に `<uuid>.jpg`（Mac で貼った画像と同じ名付け・拡張子は中身に合わせる）で保存し、
    /// 本文の末尾に `添付: <パス>` を積んだ依頼を返す。1枚でも取れなければ保存した分を消して nil
    private func fetchAttachments(_ r: RelayRequest) async -> (request: RelayRequest, files: [URL])? {
        let ids = r.attachments ?? []
        guard !ids.isEmpty else { return (r, []) }
        guard let dir = attachmentsDir else { return nil }
        var files: [URL] = []
        func fail() -> (request: RelayRequest, files: [URL])? {
            for u in files { try? FileManager.default.removeItem(at: u) }
            return nil
        }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return fail() }
        for id in ids {
            guard id.range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil,
                  let (st, data) = try? await transport.send("GET", "/mac/attachments/\(id)", body: nil),
                  st == 200, !data.isEmpty else {
                lastError = "写真を取れませんでした"
                return fail()
            }
            let url = dir.appendingPathComponent("\(UUID().uuidString.lowercased()).\(MessageAttachments.fileExtension(for: data))")
            do { try data.write(to: url, options: .atomic) } catch { return fail() }
            files.append(url)
        }
        var out = r
        out.text = MessageAttachments.compose(r.text, paths: files.map(\.path))
        return (out, files)
    }

    private func remember(_ id: String) {
        handled.append(id)
        if handled.count > RelaySync.handledKeep { handled.removeFirst(handled.count - RelaySync.handledKeep) }
        if let handledURL { try? JSONIO.write(handled, to: handledURL) }
    }
}
