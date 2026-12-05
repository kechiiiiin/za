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
        if let rs = t.lastResultSeq, rs > rq {
            switch Marker.parse(t.lastResultText) {
            case .waiting(let what): return .waiting(what)
            case .done(let what):
                if let at = t.lastResultAt, now.timeIntervalSince(at) > doneFreshness { return .idle }
                return .done(what, at: t.lastResultAt)
            case nil: return .idle
            }
        }
        return pidAlive ? .running(since: t.lastRequestAt) : .interrupted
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
        if current && pidAlive && !resultAfter {
            return WorkerRow(id: w.id, number: w.number, title: w.title,
                             seconds: now.timeIntervalSince(start), phase: .working)
        }
        let until = (current ? t.lastResultAt : nil) ?? start
        return WorkerRow(id: w.id, number: w.number, title: w.title,
                         seconds: max(0, until.timeIntervalSince(start)), phase: .interrupted)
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
