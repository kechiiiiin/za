import Foundation

/// 会話に並べるもの（真ん中の列）
public enum ConvItem: Equatable {
    /// 日付などの区切り（── 12/3 ──）
    case separator(String)
    /// 依頼主の依頼。段階1（leader.sh）の依頼は本文が残っていないので nil
    case request(text: String?, at: Date?)
    /// 指示役の言葉（最上位の assistant の text）
    case assistant(text: String, at: Date?)
    /// 作業者の行（Agent / Task の tool_use id）
    case worker(id: String)
    /// 「会話を始め直す」
    case restart(at: Date?)
}

/// 作業者（指示役が Agent ツールで呼んだサブエージェント）
public struct Worker: Equatable {
    public var id: String
    public var title: String
    public var prompt: String
    public var start: Date?
    public var end: Date?
    public var result: String?
    public var background: Bool
    public var taskID: String?
    public var failed: Bool
    /// 何件目の依頼のときか
    public var turn: Int
    /// その依頼の中で何人目か（1 から）
    public var number: Int
}

/// 1つの会話キーの jsonl（claude の stream-json ＋ runner の目印）を読んだ結果。
/// 1行ずつ `ingest` するので、追いかけて読むときも最初から読むときも同じ結果になる。
public struct Transcript {
    public private(set) var items: [ConvItem] = []
    public private(set) var workers: [String: Worker] = [:]
    public private(set) var lastRequestSeq: Int?
    public private(set) var lastRequestAt: Date?
    public private(set) var lastResultSeq: Int?
    public private(set) var lastResultText: String?
    public private(set) var lastResultAt: Date?
    public private(set) var lastExitSeq: Int?
    public private(set) var sessionID: String?
    /// result ごとの（時刻, API 換算の目安）
    public private(set) var costs: [(at: Date?, usd: Double)] = []
    public private(set) var turn = 0

    private var seq = 0
    private var lastTime: Date?
    private var lastRequestDay: DateComponents?
    private var workersInTurn = 0
    private var taskToTool: [String: String] = [:]
    private let calendar: Calendar

    public init(timeZone: TimeZone = .current) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        calendar = c
    }

    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Transcript {
        var t = Transcript(timeZone: timeZone)
        text.enumerateLines { line, _ in t.ingest(line: line) }
        return t
    }

    /// 作業者を並びの順で
    public var orderedWorkers: [Worker] {
        items.compactMap { if case .worker(let id) = $0 { return workers[id] } else { return nil } }
    }

    public mutating func ingest(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        seq += 1
        if let ts = obj["timestamp"] as? String, let d = ZaTime.parse(ts) { lastTime = d }
        let parent = obj["parent_tool_use_id"] as? String

        switch type {
        case "za-request", "leader-request":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            if let at { lastTime = at }
            addDaySeparator(at)
            items.append(.request(text: obj["text"] as? String, at: at))
            lastRequestSeq = seq
            lastRequestAt = at
            turn += 1
            workersInTurn = 0
        case "za-restart":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            items.append(.restart(at: at))
        case "za-exit":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            if let at { lastTime = at }
            lastExitSeq = seq
            if let rs = lastResultSeq, let rq = lastRequestSeq, rs > rq {
                lastResultAt = at ?? lastResultAt
                if !costs.isEmpty, costs[costs.count - 1].at == nil { costs[costs.count - 1].at = at }
            }
        case "system":
            ingestSystem(obj)
        case "assistant":
            guard let msg = obj["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for c in content {
                let ctype = c["type"] as? String
                if parent == nil {
                    if ctype == "text", let text = c["text"] as? String,
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        items.append(.assistant(text: text, at: lastTime))
                    } else if ctype == "tool_use", let name = c["name"] as? String,
                              name == "Agent" || name == "Task", let id = c["id"] as? String {
                        let input = c["input"] as? [String: Any] ?? [:]
                        workersInTurn += 1
                        let w = Worker(id: id,
                                       title: (input["description"] as? String) ?? "作業者",
                                       prompt: (input["prompt"] as? String) ?? "",
                                       start: lastTime, end: nil, result: nil,
                                       background: (input["run_in_background"] as? Bool) ?? false,
                                       taskID: nil, failed: false, turn: turn, number: workersInTurn)
                        workers[id] = w
                        items.append(.worker(id: id))
                    }
                } else if let parent, ctype == "tool_use", (c["name"] as? String) == "SubagentHandback",
                          let input = c["input"] as? [String: Any], let m = input["message"] as? String {
                    workers[parent]?.result = m
                }
            }
        case "user":
            guard parent == nil, let msg = obj["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for c in content where (c["type"] as? String) == "tool_result" {
                guard let id = c["tool_use_id"] as? String, var w = workers[id] else { continue }
                if w.background { continue } // 裏で走る作業者は task_updated で終わりを知る
                w.end = lastTime
                if (c["is_error"] as? Bool) == true { w.failed = true }
                if w.result == nil { w.result = Transcript.text(of: c["content"]) }
                workers[id] = w
            }
        case "result":
            lastResultSeq = seq
            lastResultText = obj["result"] as? String
            lastResultAt = lastTime
            if let sid = obj["session_id"] as? String { sessionID = sid }
            costs.append((at: nil, usd: (obj["total_cost_usd"] as? Double) ?? 0))
        default:
            break
        }
    }

    private mutating func ingestSystem(_ obj: [String: Any]) {
        let sub = obj["subtype"] as? String
        switch sub {
        case "init":
            if let sid = obj["session_id"] as? String { sessionID = sid }
        case "task_started":
            if let tid = obj["task_id"] as? String, let tool = obj["tool_use_id"] as? String {
                taskToTool[tid] = tool
                workers[tool]?.taskID = tid
            }
        case "task_updated":
            guard let tid = obj["task_id"] as? String, let tool = taskToTool[tid],
                  let patch = obj["patch"] as? [String: Any], let status = patch["status"] as? String,
                  ["completed", "failed", "killed", "stopped"].contains(status) else { return }
            if workers[tool]?.end == nil {
                if let ms = patch["end_time"] as? Double { workers[tool]?.end = Date(timeIntervalSince1970: ms / 1000) }
                else { workers[tool]?.end = lastTime }
            }
            if status != "completed" { workers[tool]?.failed = true }
        case "task_notification":
            guard let tool = obj["tool_use_id"] as? String, let status = obj["status"] as? String,
                  workers[tool]?.background == true, workers[tool]?.end == nil else { return }
            if ["completed", "failed", "killed", "stopped"].contains(status) {
                workers[tool]?.end = lastTime ?? Date()
                if status != "completed" { workers[tool]?.failed = true }
                if workers[tool]?.result == nil, let s = obj["summary"] as? String { workers[tool]?.result = s }
            }
        default:
            break
        }
    }

    private mutating func addDaySeparator(_ at: Date?) {
        guard let at else { return }
        let day = calendar.dateComponents([.year, .month, .day], from: at)
        if day != lastRequestDay {
            items.append(.separator("\(day.month ?? 0)/\(day.day ?? 0)"))
            lastRequestDay = day
        }
    }

    static func text(of content: Any?) -> String? {
        if let s = content as? String { return s }
        if let arr = content as? [[String: Any]] {
            let s = arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return s.isEmpty ? nil : s
        }
        return nil
    }
}

public enum ZaTime {
    private static let frac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    public static func parse(_ s: String) -> Date? { frac.date(from: s) ?? plain.date(from: s) }
    public static func format(_ d: Date) -> String { plain.string(from: d) }

    /// 2分43秒・45秒・1時間5分
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s >= 3600 { return "\(s / 3600)時間\((s % 3600) / 60)分" }
        if s >= 60 { return "\(s / 60)分\(s % 60)秒" }
        return "\(s)秒"
    }
}
