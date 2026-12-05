import Foundation

/// 会話に並べるもの（真ん中の列）
public enum ConvItem: Equatable {
    /// 日付などの区切り（── 12/3 ──）
    case separator(String)
    /// 依頼主の依頼。段階1（leader.sh）の依頼は本文が残っていないので nil。
    /// injected: 走っている最中にフックが受け箱から差し込んだ依頼（za-inject）。同じターンの中で並ぶ
    /// phone: iPhone から中継を通って届いた依頼（za-request／za-inject の from が "iphone"）
    case request(text: String?, at: Date?, injected: Bool = false, phone: Bool = false)
    /// 指示役の言葉（最上位の assistant の text）
    case assistant(text: String, at: Date?)
    /// 作業者の行（Agent / Task の tool_use id）
    case worker(id: String)
    /// 道具の行（Agent / Task 以外の、最上位の tool_use id）
    case tool(id: String)
    /// 「会話を始め直す」
    case restart(at: Date?)
    /// タスクの作業者からの知らせ（za-request／za-inject の from が "task"）。利用者の依頼とは分けて出す。
    /// injected: 走っている最中に受け箱から差し込んだもの
    case taskNotice(number: Int?, text: String, at: Date?, injected: Bool = false)
    /// 依頼主が座の「止める」で止めた（runner が書く za-stopped）
    case stopped(at: Date?)
}

/// 最上位（parent_tool_use_id が null）の、Agent / Task 以外の tool_use 1件
public struct ToolCall: Equatable {
    public var id: String
    /// 小さな印
    public var icon: String
    /// 日本語の動詞（「コマンド」「読む」「書き換え」など）
    public var verb: String
    /// ファイル名・パターンなど要約
    public var summary: String
    public var start: Date?
    public var end: Date?
    public var result: String?
    public var isError: Bool
    /// 何件目の依頼のときか
    public var turn: Int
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
    public private(set) var tools: [String: ToolCall] = [:]
    /// 今まさに文が流れている最中（text_delta を積んでいて、完成版がまだ届いていない）
    public private(set) var isStreaming = false
    public private(set) var lastRequestSeq: Int?
    public private(set) var lastRequestAt: Date?
    public private(set) var lastResultSeq: Int?
    public private(set) var lastResultText: String?
    public private(set) var lastResultAt: Date?
    public private(set) var lastExitSeq: Int?
    /// 最後の za-exit の時刻
    public private(set) var lastExitAt: Date?
    /// 最後の za-stopped（依頼主が止めた）の位置と時刻
    public private(set) var lastStoppedSeq: Int?
    public private(set) var lastStoppedAt: Date?
    public private(set) var sessionID: String?
    /// result ごとの（時刻, API 換算の目安）
    public private(set) var costs: [(at: Date?, usd: Double)] = []
    public private(set) var turn = 0
    /// 最後に何か動いた時刻（依頼・指示役・作業者の中の assistant／user の行）。「最後の動き」に使う
    public private(set) var lastActivityAt: Date?
    /// 最上位（指示役）の最後の動きの時刻（依頼・assistant・user の行）
    public private(set) var lastTopAt: Date?
    /// いまの依頼の中で、下位（作業者の中・parent_tool_use_id つき）が最後に動いた時刻
    public private(set) var lastSubAt: Date?
    /// いまの依頼の中で、下位が最後に使った道具の短い日本語（「DaVinci を操作」など）
    public private(set) var lastSubTool: String?

    private var seq = 0
    private var lastTime: Date?
    private var lastRequestDay: DateComponents?
    private var workersInTurn = 0
    private var taskToTool: [String: String] = [:]
    private var streamIndex: Int?
    private var streamBuffer = ""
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

    /// 道具の行を並びの順で
    public var orderedTools: [ToolCall] {
        items.compactMap { if case .tool(let id) = $0 { return tools[id] } else { return nil } }
    }

    /// フックが途中で差し込んだ依頼（za-inject）の件数。送信の仮の吹き出しをいつ消すかの合図に使う
    public var injectedCount: Int {
        items.reduce(0) { acc, item in
            if case .request(_, _, let injected, _) = item, injected { return acc + 1 }
            return acc
        }
    }

    /// 依頼の行（za-request／za-inject）を、送り手（from）で利用者の依頼かタスクの知らせに分ける
    static func requestItem(_ obj: [String: Any], at: Date?, injected: Bool) -> ConvItem {
        let text = obj["text"] as? String
        if (obj["from"] as? String) == "task" {
            let n = (obj["task"] as? Int) ?? (obj["task"] as? String).flatMap { Int($0) }
            return .taskNotice(number: n == 0 ? nil : n, text: text ?? "", at: at, injected: injected)
        }
        return .request(text: text, at: at, injected: injected, phone: (obj["from"] as? String) == "iphone")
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
            items.append(Transcript.requestItem(obj, at: at, injected: false))
            lastRequestSeq = seq
            lastRequestAt = at
            turn += 1
            workersInTurn = 0
            lastSubAt = nil
            lastSubTool = nil
            if let at { lastActivityAt = at; lastTopAt = at }
        case "za-inject":
            // フックが走っている最中に受け箱から差し込んだ依頼。新しい依頼として数えない
            // （turn・lastRequestSeq・lastRequestAt は進めない。同じターンの中に並べるだけ）
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            if let at { lastTime = at }
            addDaySeparator(at)
            items.append(Transcript.requestItem(obj, at: at, injected: true))
            if let at { lastActivityAt = at; lastTopAt = at }
        case "za-restart":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            items.append(.restart(at: at))
        case "za-stopped":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            if let at { lastTime = at }
            lastStoppedSeq = seq
            lastStoppedAt = at
            isStreaming = false
            streamIndex = nil
            streamBuffer = ""
            items.append(.stopped(at: at))
        case "za-exit":
            let at = (obj["at"] as? String).flatMap(ZaTime.parse) ?? lastTime
            if let at { lastTime = at }
            lastExitSeq = seq
            lastExitAt = at
            if let rs = lastResultSeq, let rq = lastRequestSeq, rs > rq {
                lastResultAt = at ?? lastResultAt
                if !costs.isEmpty, costs[costs.count - 1].at == nil { costs[costs.count - 1].at = at }
            }
        case "system":
            ingestSystem(obj)
        case "assistant":
            guard let msg = obj["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            noteActivity(parent: parent)
            for c in content {
                let ctype = c["type"] as? String
                if parent == nil {
                    if ctype == "text", let text = c["text"] as? String,
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let idx = streamIndex, idx < items.count {
                            items[idx] = .assistant(text: text, at: lastTime)
                        } else {
                            items.append(.assistant(text: text, at: lastTime))
                        }
                        streamIndex = nil
                        streamBuffer = ""
                        isStreaming = false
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
                    } else if ctype == "tool_use", let name = c["name"] as? String, name != "SubagentHandback",
                              let id = c["id"] as? String {
                        let input = c["input"] as? [String: Any] ?? [:]
                        let label = Transcript.toolLabel(name: name, input: input)
                        tools[id] = ToolCall(id: id, icon: label.icon, verb: label.verb, summary: label.summary,
                                             start: lastTime, end: nil, result: nil, isError: false, turn: turn)
                        items.append(.tool(id: id))
                    }
                } else if let parent, ctype == "tool_use", (c["name"] as? String) == "SubagentHandback",
                          let input = c["input"] as? [String: Any], let m = input["message"] as? String {
                    workers[parent]?.result = m
                } else if parent != nil, ctype == "tool_use", let name = c["name"] as? String {
                    lastSubTool = WorkingLine.toolText(name: name, input: c["input"] as? [String: Any] ?? [:])
                }
            }
        case "stream_event":
            guard parent == nil, let event = obj["event"] as? [String: Any] else { return }
            ingestStreamEvent(event)
        case "user":
            noteActivity(parent: parent)
            guard parent == nil, let msg = obj["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for c in content where (c["type"] as? String) == "tool_result" {
                guard let id = c["tool_use_id"] as? String else { continue }
                if var w = workers[id] {
                    if w.background { continue } // 裏で走る作業者は task_updated で終わりを知る
                    w.end = lastTime
                    if (c["is_error"] as? Bool) == true { w.failed = true }
                    if w.result == nil { w.result = Transcript.text(of: c["content"]) }
                    workers[id] = w
                } else if var tc = tools[id] {
                    tc.end = lastTime
                    if (c["is_error"] as? Bool) == true { tc.isError = true }
                    if tc.result == nil { tc.result = Transcript.text(of: c["content"]) }
                    tools[id] = tc
                }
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

    /// assistant／user の行が来たら、最後の動きの時刻を進める（時刻の無い行は進めない）
    private mutating func noteActivity(parent: String?) {
        guard let at = lastTime else { return }
        lastActivityAt = at
        if parent == nil { lastTopAt = at } else { lastSubAt = at }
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

    /// --include-partial-messages の文の断片。最上位（parent_tool_use_id が null）の text_delta だけ積む。
    /// thinking_delta・input_json_delta などは捨てる。完成版の assistant が届いたら置き換えるので二重に出さない
    private mutating func ingestStreamEvent(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "message_start":
            streamIndex = nil
            streamBuffer = ""
            isStreaming = false
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let piece = delta["text"] as? String else { return }
            streamBuffer += piece
            if let idx = streamIndex, idx < items.count {
                items[idx] = .assistant(text: streamBuffer, at: lastTime)
            } else {
                items.append(.assistant(text: streamBuffer, at: lastTime))
                streamIndex = items.count - 1
            }
            isStreaming = true
        default:
            break
        }
    }

    /// 道具の種類ごとの、小さな印・日本語の動詞・要約
    static func toolLabel(name: String, input: [String: Any]) -> (icon: String, verb: String, summary: String) {
        func last(_ key: String) -> String { ((input[key] as? String) as NSString?)?.lastPathComponent ?? "" }
        switch name {
        case "Bash":
            let desc = input["description"] as? String
            let cmd = (input["command"] as? String)?.split(separator: "\n").first.map(String.init)
            return ("⚙", "コマンド", desc ?? cmd ?? "")
        case "Read":
            return ("📄", "読む", last("file_path"))
        case "Edit":
            return ("✎", "書き換え", last("file_path"))
        case "Write":
            return ("✎", "書く", last("file_path"))
        case "Grep":
            return ("🔍", "探す", (input["pattern"] as? String) ?? "")
        case "Glob":
            return ("🔍", "探す", (input["pattern"] as? String) ?? "")
        case "WebSearch":
            return ("🌐", "調べる", (input["query"] as? String) ?? "")
        case "WebFetch":
            return ("🌐", "調べる", (input["url"] as? String) ?? "")
        case "Skill":
            return ("🧩", "スキル", (input["skill"] as? String) ?? "")
        default:
            let arg = input.values.compactMap { $0 as? String }.first ?? ""
            return ("▪", name, arg)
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
