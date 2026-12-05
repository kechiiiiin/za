import Foundation

/// 担当（またはヘスティアの会話）の状態。jsonl と pid の生き死にだけから決まる。
public enum TantoState: Equatable {
    case idle
    case running(since: Date?)
    case waiting(String)
    case done(String, at: Date?)
    /// 依頼の後に result が無く、runner も居ない
    case interrupted

    public var isRunning: Bool { if case .running = self { return true } else { return false } }
    public var isWaiting: Bool { if case .waiting = self { return true } else { return false } }

    /// 状態の短い名前（状態ファイル・テスト用）
    public var code: String {
        switch self {
        case .idle: return "idle"
        case .running: return "running"
        case .waiting: return "waiting"
        case .done: return "done"
        case .interrupted: return "interrupted"
        }
    }
}

/// 指示役が最後の返答の最後の行に置く目印
public enum Marker: Equatable {
    case waiting(String)
    case done(String)

    public static func parse(_ text: String?) -> Marker? {
        guard let text else { return nil }
        guard let last = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .last(where: { !$0.isEmpty }) else { return nil }
        if let r = last.range(of: "【確認待ち】") {
            return .waiting(String(last[r.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        for tag in ["【済み】", "【配布済み】"] {
            if let r = last.range(of: tag) {
                return .done(String(last[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}

public enum StateRules {
    /// 「済み」をどれだけ出し続けるか（過ぎたら待機に戻す）
    public static let doneFreshness: TimeInterval = 12 * 3600

    public static func state(of t: Transcript, pidAlive: Bool, now: Date = Date(),
                             doneFreshness: TimeInterval = doneFreshness) -> TantoState {
        guard let rq = t.lastRequestSeq else { return pidAlive ? .running(since: nil) : .idle }
        // runner が生きている間は、result が出ていても動いている（指示役が返事を締めた後も、裏で走らせた
        // 作業者を待って claude が残っている）。目印（【済み】など）で決めるのは runner が消えてから
        if pidAlive { return .running(since: t.lastRequestAt) }
        if let rs = t.lastResultSeq, rs > rq {
            switch Marker.parse(t.lastResultText) {
            case .waiting(let what): return .waiting(what)
            case .done(let what):
                if let at = t.lastResultAt, now.timeIntervalSince(at) > doneFreshness { return .idle }
                return .done(what, at: t.lastResultAt)
            case nil: return .idle
            }
        }
        return .interrupted
    }

    /// 順番待ちを送ってよいか（走っていないとき）
    public static func canDispatchQueue(_ s: TantoState) -> Bool { !s.isRunning }

    /// 左の一覧の並び: 確認待ち → 動いている → そのほか（中は tanto.json の順）
    public static func group(_ s: TantoState) -> Int {
        switch s {
        case .waiting: return 0
        case .running: return 1
        default: return 2
        }
    }
}

/// 状態バッジ（色の種類と文言）
public struct Badge: Equatable {
    public enum Kind: String { case idle, run, wait, done, stop }
    public var text: String
    public var kind: Kind
    public init(text: String, kind: Kind) { self.text = text; self.kind = kind }

    /// - header: 会話の見出しに出すとき（「実装中 n分」「考え中 n分」）
    public static func of(_ s: TantoState, now: Date, header: Bool = false, hestia: Bool = false) -> Badge {
        switch s {
        case .idle: return Badge(text: "待機", kind: .idle)
        case .running(let since):
            let m = max(1, Int((now.timeIntervalSince(since ?? now) / 60).rounded()))
            if header { return Badge(text: "\(hestia ? "考え中" : "実装中") \(m)分", kind: .run) }
            return Badge(text: hestia ? "考え中" : "\(m)分", kind: .run)
        case .waiting: return Badge(text: "確認待ち", kind: .wait)
        case .done(_, let at):
            guard let at else { return Badge(text: "済み", kind: .done) }
            let m = max(0, Int((now.timeIntervalSince(at) / 60).rounded()))
            return Badge(text: m < 120 ? "済み \(m)分前" : "済み \(m / 60)時間前", kind: .done)
        case .interrupted: return Badge(text: "中断", kind: .stop)
        }
    }
}

/// 作業者の行（何を・何分・終わったか）
public struct WorkerRow: Equatable {
    public enum Phase: Equatable { case working, finished, failed, interrupted }
    public var id: String
    public var number: Int
    public var title: String
    public var seconds: TimeInterval
    public var phase: Phase

    /// 「作業者 1：〇〇 ── 2分43秒 ✓ 終わり」の後ろ半分
    public var statusText: String {
        switch phase {
        case .working: return "作業中"
        case .finished: return "✓ 終わり"
        case .failed: return "× 失敗"
        case .interrupted: return "中断"
        }
    }

    public static func rows(_ t: Transcript, now: Date, pidAlive: Bool) -> [WorkerRow] {
        t.orderedWorkers.map { row($0, transcript: t, now: now, pidAlive: pidAlive) }
    }

    public static func row(_ w: Worker, transcript t: Transcript, now: Date, pidAlive: Bool) -> WorkerRow {
        let start = w.start ?? now
        if let end = w.end {
            return WorkerRow(id: w.id, number: w.number, title: w.title,
                             seconds: end.timeIntervalSince(start), phase: w.failed ? .failed : .finished)
        }
        // 終わりが無い: いまの依頼の中で runner が生きていれば作業中
        let current = w.turn == t.turn
        let resultAfter = (t.lastResultSeq ?? -1) > (t.lastRequestSeq ?? Int.max)
        // 裏で走る作業者は、指示役が返事を締めた（result の）後も runner が生きていれば作業中
        if current && pidAlive && (!resultAfter || w.background) {
            return WorkerRow(id: w.id, number: w.number, title: w.title,
                             seconds: now.timeIntervalSince(start), phase: .working)
        }
        let until = (current ? t.lastResultAt : nil) ?? start
        return WorkerRow(id: w.id, number: w.number, title: w.title,
                         seconds: max(0, until.timeIntervalSince(start)), phase: .interrupted)
    }
}

/// 会話の末尾に出す「作業中」の行。runner（claude）が生きていて、指示役は返事を締めた（result の後）か、
/// 作業者の中が指示役より後に動いているときに出す。「考えています」の代わりに出す（重ねない）
public struct WorkingLine: Equatable {
    /// 最後の動きの時刻
    public var lastAt: Date?
    /// 直近の道具（作業者の中の tool_use を短い日本語に）
    public var tool: String?
    /// 作業者（下位）の動きがあるか。無ければ主語を付けずに「動いています」
    public var byWorker: Bool

    public init(lastAt: Date?, tool: String?, byWorker: Bool) {
        self.lastAt = lastAt; self.tool = tool; self.byWorker = byWorker
    }

    /// 最後の動きからこれだけ過ぎたら「止まっているかも」と控えめに知らせる
    public static let staleAfter: TimeInterval = 10 * 60

    /// - midTurn: 指示役がまだ返事を締めていない間も、作業者の中の動きが新しければ出すか
    ///   （指示役の会話＝作業者の行を出さない画面で true。ヘスティアの会話は作業者の行が出るので false）
    public static func of(_ t: Transcript, pidAlive: Bool, midTurn: Bool = true) -> WorkingLine? {
        guard pidAlive, let rq = t.lastRequestSeq else { return nil }
        let resultAfter = (t.lastResultSeq ?? -1) > rq
        let subNewer: Bool = {
            guard let sub = t.lastSubAt else { return false }
            return sub >= (t.lastTopAt ?? .distantPast)
        }()
        if resultAfter {
            return WorkingLine(lastAt: t.lastActivityAt ?? t.lastRequestAt, tool: t.lastSubTool, byWorker: t.lastSubAt != nil)
        }
        if midTurn && subNewer {
            return WorkingLine(lastAt: t.lastSubAt, tool: t.lastSubTool, byWorker: true)
        }
        return nil
    }

    public func isStale(now: Date) -> Bool {
        guard let lastAt else { return false }
        return now.timeIntervalSince(lastAt) >= WorkingLine.staleAfter
    }

    /// 「作業者が動いています · 最後の動き 1分前 · DaVinci を操作」
    public func text(now: Date) -> String {
        WorkingLine.text(byWorker: byWorker, lastAt: lastAt, tool: tool, now: now)
    }

    /// iPhone と同じ組み立て（ios/App/Core/Rules.swift の ConvRules.workingText と揃える）
    public static func text(byWorker: Bool, lastAt: Date?, tool: String?, now: Date) -> String {
        var parts = [byWorker ? "作業者が動いています" : "動いています"]
        if let lastAt {
            let sec = max(0, now.timeIntervalSince(lastAt))
            var s = "最後の動き \(ago(sec))"
            if sec >= staleAfter { s += "（止まっているかも）" }
            parts.append(s)
        }
        if let tool, !tool.isEmpty { parts.append(tool) }
        return parts.joined(separator: " · ")
    }

    /// たった今・3分前・1時間5分前
    public static func ago(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "たった今" }
        if m < 60 { return "\(m)分前" }
        return m % 60 == 0 ? "\(m / 60)時間前" : "\(m / 60)時間\(m % 60)分前"
    }

    /// 道具の名前を短い日本語に。知っている MCP は「〜を操作」、よく使う道具は動詞＋対象、それ以外は名前そのまま
    public static func toolText(name: String, input: [String: Any]) -> String {
        let table: [(prefix: String, text: String)] = [
            ("mcp__DaVinci_Resolve", "DaVinci を操作"),
            ("mcp__claude-in-chrome__", "Chrome を操作"),
            ("mcp__Claude_Browser__", "ブラウザを操作"),
            ("mcp__computer-use__", "画面を操作"),
            ("mcp__Claude_Code_iOS_Simulator__", "シミュレータを操作"),
        ]
        if let hit = table.first(where: { name.hasPrefix($0.prefix) }) { return hit.text }
        func clip(_ s: String) -> String { s.count > 40 ? String(s.prefix(40)) + "…" : s }
        switch name {
        case "Bash", "Read", "Edit", "Write", "Grep", "Glob", "WebSearch", "WebFetch", "Skill":
            let l = Transcript.toolLabel(name: name, input: input)
            let summary = clip(l.summary.trimmingCharacters(in: .whitespacesAndNewlines))
            return summary.isEmpty ? l.verb : "\(l.verb): \(summary)"
        case "Agent", "Task":
            return "作業者を呼ぶ"
        default:
            return name
        }
    }
}

/// 道具の行（走っている・済み・失敗）
public struct ToolRow: Equatable {
    public enum Phase: Equatable { case working, finished, failed, interrupted }
    public var id: String
    public var icon: String
    public var verb: String
    public var summary: String
    public var phase: Phase

    public static func rows(_ t: Transcript, now: Date, pidAlive: Bool) -> [ToolRow] {
        t.orderedTools.map { row($0, transcript: t, now: now, pidAlive: pidAlive) }
    }

    public static func row(_ c: ToolCall, transcript t: Transcript, now: Date, pidAlive: Bool) -> ToolRow {
        if c.end != nil {
            return ToolRow(id: c.id, icon: c.icon, verb: c.verb, summary: c.summary,
                           phase: c.isError ? .failed : .finished)
        }
        let current = c.turn == t.turn
        let resultAfter = (t.lastResultSeq ?? -1) > (t.lastRequestSeq ?? Int.max)
        if current && pidAlive && !resultAfter {
            return ToolRow(id: c.id, icon: c.icon, verb: c.verb, summary: c.summary, phase: .working)
        }
        return ToolRow(id: c.id, icon: c.icon, verb: c.verb, summary: c.summary, phase: .interrupted)
    }
}

/// 連続する道具をひとまとめにした「道具のまとまり」。いつも1行にたたむための元
public struct ToolGroup: Equatable {
    public var count: Int
    public var failedCount: Int
    public var isRunning: Bool
    public var currentVerb: String
    public var currentSummary: String

    public init(count: Int, failedCount: Int, isRunning: Bool, currentVerb: String = "", currentSummary: String = "") {
        self.count = count
        self.failedCount = failedCount
        self.isRunning = isRunning
        self.currentVerb = currentVerb
        self.currentSummary = currentSummary
    }

    /// rows は同じまとまりに属する道具の行（順番どおり）。走っているのは最後の道具がまだ走っているときだけ
    public static func make(_ rows: [ToolRow]) -> ToolGroup {
        let failed = rows.filter { $0.phase == .failed }.count
        let running = rows.last?.phase == .working
        let last = rows.last
        return ToolGroup(count: rows.count, failedCount: failed, isRunning: running,
                         currentVerb: running ? (last?.verb ?? "") : "",
                         currentSummary: running ? (last?.summary ?? "") : "")
    }
}

public enum Usage {
    /// 今日の result の API 換算の目安を足す
    public static func today(_ transcripts: [Transcript], now: Date, calendar: Calendar = .current) -> Double {
        transcripts.flatMap(\.costs).filter { c in
            guard let at = c.at else { return false }
            return calendar.isDate(at, inSameDayAs: now)
        }.reduce(0) { $0 + $1.usd }
    }
}

/// 依頼の欄で送るかどうか。⌘Enter で送る。IME の変換中（marked text がある）は送らない。
public enum ComposerPolicy {
    public static func shouldSend(isReturn: Bool, command: Bool, hasMarkedText: Bool) -> Bool {
        isReturn && command && !hasMarkedText
    }
}
