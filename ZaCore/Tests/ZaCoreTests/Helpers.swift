import Foundation
@testable import ZaCore

/// 擬似の jsonl の行（claude の stream-json と runner の目印と同じ形）
enum J {
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    static func t(_ s: String) -> Date { ZaTime.parse(s)! }

    static func json(_ o: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
    }
    static func req(_ at: String, _ text: String?) -> String {
        var o: [String: Any] = ["type": "za-request", "key": "k", "sid": "s", "at": at]
        if let text { o["text"] = text }
        return json(o)
    }
    static func legacyReq(_ at: String) -> String {
        json(["type": "leader-request", "app": "kakera-cho", "sid": "s", "at": at])
    }
    static func initLine() -> String { json(["type": "system", "subtype": "init", "session_id": "sess-1"]) }
    static func text(_ at: String, _ s: String, parent: String? = nil) -> String {
        json(["type": "assistant", "timestamp": at, "parent_tool_use_id": parent ?? NSNull(),
              "message": ["role": "assistant", "content": [["type": "text", "text": s]]]])
    }
    static func agents(_ at: String, _ list: [(id: String, desc: String)], background: Bool = false) -> String {
        json(["type": "assistant", "timestamp": at, "parent_tool_use_id": NSNull(),
              "message": ["role": "assistant", "content": list.map {
                  ["type": "tool_use", "id": $0.id, "name": "Agent",
                   "input": ["description": $0.desc, "prompt": "頼む中身: \($0.desc)", "run_in_background": background]]
              }]])
    }
    static func toolResult(_ at: String, _ id: String, _ text: String, isError: Bool = false) -> String {
        json(["type": "user", "timestamp": at, "parent_tool_use_id": NSNull(),
              "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": isError,
                                                        "content": [["type": "text", "text": text]]]]]])
    }
    static func toolUse(_ at: String, id: String, name: String, input: [String: Any]) -> String {
        json(["type": "assistant", "timestamp": at, "parent_tool_use_id": NSNull(),
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }
    static func streamTextDelta(_ at: String, _ piece: String, parent: String? = nil) -> String {
        json(["type": "stream_event", "timestamp": at, "parent_tool_use_id": parent ?? NSNull(),
              "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": piece]]])
    }
    static func streamMessageStart(_ at: String, parent: String? = nil) -> String {
        json(["type": "stream_event", "timestamp": at, "parent_tool_use_id": parent ?? NSNull(),
              "event": ["type": "message_start"]])
    }
    static func subUser(_ at: String, parent: String) -> String {
        json(["type": "user", "timestamp": at, "parent_tool_use_id": parent,
              "message": ["role": "user", "content": [["type": "text", "text": "作業者への依頼"]]]])
    }
    static func handback(_ at: String, parent: String, _ msg: String) -> String {
        json(["type": "assistant", "timestamp": at, "parent_tool_use_id": parent,
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": "toolu_hb", "name": "SubagentHandback",
                                                             "input": ["message": msg]]]]])
    }
    static func taskStarted(_ task: String, tool: String) -> String {
        json(["type": "system", "subtype": "task_started", "task_id": task, "tool_use_id": tool, "description": "x"])
    }
    static func taskUpdated(_ task: String, endMs: Double) -> String {
        json(["type": "system", "subtype": "task_updated", "task_id": task, "patch": ["status": "completed", "end_time": endMs]])
    }
    static func result(_ s: String, cost: Double = 0.5) -> String {
        json(["type": "result", "subtype": "success", "result": s, "total_cost_usd": cost, "session_id": "sess-1"])
    }
    static func exit(_ at: String, code: Int = 0) -> String {
        json(["type": "za-exit", "key": "k", "at": at, "code": code])
    }
    static func inject(_ at: String, _ text: String) -> String {
        json(["type": "za-inject", "key": "k", "at": at, "text": text, "id": UUID().uuidString])
    }

    static func parse(_ lines: [String]) -> Transcript {
        Transcript.parse(lines.joined(separator: "\n"), timeZone: tokyo)
    }

    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("za-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
