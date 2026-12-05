import Foundation

/// タスク（指示役が `za-task new` で作る、作業者の別の会話）。
/// 一覧は `~/.config/za/tasks/<担当id>.json`。作るのは scripts/za-task（指示役が Bash で呼ぶ）、座は読むだけ。
/// 会話キーは `<担当id>-t<番号>`。出来事は担当と同じく `<stateDir>/<キー>.jsonl`。
public struct TaskRecord: Codable, Equatable, Hashable, Identifiable {
    /// 担当ごとの連番（1 から）
    public var number: Int
    /// 何をするか（短い日本語）
    public var title: String
    /// 会話キー（`<担当id>-t<番号>`）
    public var key: String
    public var created: Date
    /// 親の担当 id（終わりの報告を渡す指示役）
    public var parent: String
    public var id: String { key }

    public init(number: Int, title: String, key: String, created: Date, parent: String) {
        self.number = number; self.title = title; self.key = key; self.created = created; self.parent = parent
    }
}

/// `tasks/<担当id>.json` の中身。next は次に振る番号（消しても番号を使い回さない）
public struct TaskFile: Codable, Equatable {
    public var next: Int
    public var tasks: [TaskRecord]
    public init(next: Int = 1, tasks: [TaskRecord] = []) { self.next = next; self.tasks = tasks }
}

public struct TaskStore {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    public func url(_ tanto: String) -> URL { dir.appendingPathComponent("\(tanto).json") }

    public static func key(tanto: String, number: Int) -> String { "\(tanto)-t\(number)" }

    /// 担当のタスク（番号の小さい順）
    public func load(_ tanto: String) -> [TaskRecord] {
        (JSONIO.read(TaskFile.self, from: url(tanto))?.tasks ?? []).sorted { $0.number < $1.number }
    }

    public func file(_ tanto: String) -> TaskFile { JSONIO.read(TaskFile.self, from: url(tanto)) ?? TaskFile() }

    public func save(_ tanto: String, _ f: TaskFile) throws { try JSONIO.write(f, to: url(tanto)) }

    /// 次の番号（next と、いまある最大の番号＋1 の大きい方）
    public static func nextNumber(_ f: TaskFile) -> Int {
        max(f.next, (f.tasks.map(\.number).max() ?? 0) + 1)
    }

    /// 1件足す（座からは使わない。za-task と同じ決まりをテストで確かめるためのもの）
    @discardableResult
    public func create(tanto: String, title: String, now: Date = Date()) throws -> TaskRecord {
        var f = file(tanto)
        let n = TaskStore.nextNumber(f)
        let r = TaskRecord(number: n, title: title, key: TaskStore.key(tanto: tanto, number: n), created: now, parent: tanto)
        f.tasks.append(r)
        f.next = n + 1
        try save(tanto, f)
        return r
    }
}

/// タスクの状態（作業中・済み・中断・止めた）。jsonl と pid だけから決まる。目印（【済み】）は見ない
public enum TaskPhase: Equatable {
    case working(since: Date?)
    case finished(at: Date?)
    case interrupted(at: Date?)
    /// 依頼主が座の「止める」で止めた（最後の依頼の後に za-stopped）。中断の一種
    case stopped(at: Date?)

    public var isWorking: Bool { if case .working = self { return true } else { return false } }

    /// 状態ファイル・テスト用の短い名前
    public var code: String {
        switch self {
        case .working: return "running"
        case .finished: return "done"
        case .interrupted: return "interrupted"
        case .stopped: return "stopped"
        }
    }

    /// 終わった時刻（作業中は nil）
    public var endedAt: Date? {
        switch self {
        case .working: return nil
        case .finished(let at), .interrupted(let at), .stopped(let at): return at
        }
    }
}

public enum TaskRules {
    /// 済んだタスクを左の一覧に出し続ける長さ
    public static let recentWindow: TimeInterval = 30 * 60
    /// 作ったばかりで jsonl も pid もまだ無いあいだ、作業中と見なす長さ
    public static let startGrace: TimeInterval = 15

    public static func phase(of t: Transcript, pidAlive: Bool, created: Date?, now: Date = Date()) -> TaskPhase {
        // 依頼主が止めた（最後の依頼の後に za-stopped）。pid がまだ消えていなくても止めたことにする
        if let ss = t.lastStoppedSeq, ss > (t.lastRequestSeq ?? 0) { return .stopped(at: t.lastStoppedAt) }
        guard let rq = t.lastRequestSeq else {
            if pidAlive { return .working(since: created) }
            if let c = created, now.timeIntervalSince(c) < startGrace { return .working(since: c) }
            return .interrupted(at: t.lastExitAt ?? created)
        }
        if let rs = t.lastResultSeq, rs > rq { return .finished(at: t.lastResultAt) }
        return pidAlive ? .working(since: t.lastRequestAt ?? created) : .interrupted(at: t.lastExitAt ?? t.lastRequestAt)
    }

    /// 左の一覧に出すか: 動いているもの＋済んで（止まって）30分以内のもの
    public static func isVisible(_ p: TaskPhase, now: Date, window: TimeInterval = recentWindow) -> Bool {
        switch p {
        case .working: return true
        case .finished(let at), .interrupted(let at), .stopped(let at):
            guard let at else { return false }
            return now.timeIntervalSince(at) <= window
        }
    }

    /// タスクの行・見出しのバッジ（一覧「n分」・見出し「作業中 n分」・「済み」・「中断」）
    public static func badge(_ p: TaskPhase, now: Date, header: Bool = false) -> Badge {
        switch p {
        case .working(let since):
            let m = max(1, Int((now.timeIntervalSince(since ?? now) / 60).rounded()))
            return Badge(text: header ? "作業中 \(m)分" : "\(m)分", kind: .run)
        case .finished: return Badge(text: "済み", kind: .done)
        case .interrupted: return Badge(text: "中断", kind: .stop)
        case .stopped: return Badge(text: "止めた", kind: .stop)
        }
    }

    /// 担当のバッジ: 指示役が走っておらず確認待ちでもなく、動いているタスクがあれば「タスク n」
    public static func tantoBadge(_ s: TantoState, runningTasks: Int, now: Date) -> Badge {
        if !s.isRunning && !s.isWaiting && runningTasks > 0 { return Badge(text: "タスク \(runningTasks)", kind: .run) }
        return Badge.of(s, now: now)
    }

    /// 左の一覧の群: 確認待ち → 動いている（指示役が走っている・動いているタスクがある）→ そのほか
    public static func group(_ s: TantoState, runningTasks: Int) -> Int {
        if s.isWaiting { return 0 }
        if s.isRunning || runningTasks > 0 { return 1 }
        return 2
    }
}

/// 指示役の会話の並び: 作業者の行（Agent / Task の tool_use）は出さない（タスクの方で見る）
public enum LeaderConversation {
    public static func items(_ items: [ConvItem]) -> [ConvItem] {
        items.filter { if case .worker = $0 { return false } else { return true } }
    }
}

/// タスクの会話の並び: 最初の依頼は「指示役から頼まれたこと」として分け、その前の日付の区切りは落とす
public enum TaskConversation {
    public static func split(_ items: [ConvItem]) -> (lead: String?, rest: [ConvItem]) {
        guard let i = items.firstIndex(where: { if case .request = $0 { return true } else { return false } }),
              case .request(let text, _, _, _) = items[i] else { return (nil, items) }
        let rest = items[..<i].filter { if case .separator = $0 { return false } else { return true } } + items[(i + 1)...]
        return (text ?? "", Array(rest))
    }
}
