import XCTest
@testable import ZaCore

/// 指示役が作業者を裏で走らせて返事を締めた（result の後）が、runner は生きている場面
final class WorkingTests: XCTestCase {
    let now = J.t("2026-12-05T02:12:00Z")

    static func subTool(_ at: String, parent: String, id: String, name: String, input: [String: Any] = [:]) -> String {
        J.json(["type": "assistant", "timestamp": at, "parent_tool_use_id": parent,
                "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }

    /// 依頼 → 裏の作業者 → 「終わったらお知らせしますね。」で result → 作業者の中で DaVinci
    func lines(lastSub: String = "2026-12-05T02:10:40Z") -> [String] {
        [J.req("2026-12-05T01:58:00Z", "#44 を書き出して"), J.initLine(),
         J.agents("2026-12-05T01:59:00Z", [(id: "w1", desc: "#44 を書き出す")], background: true),
         J.toolResult("2026-12-05T01:59:01Z", "w1", "Async agent launched"),
         J.text("2026-12-05T01:59:10Z", "書き出しは作業者に任せましたわ。終わったらお知らせしますね。"),
         J.result("書き出しは作業者に任せましたわ。終わったらお知らせしますね。"),
         Self.subTool("2026-12-05T02:02:00Z", parent: "w1", id: "s1", name: "Bash", input: ["description": "書き出し先を確かめる"]),
         J.subUser("2026-12-05T02:02:05Z", parent: "w1"),
         Self.subTool(lastSub, parent: "w1", id: "s2", name: "mcp__DaVinci_Resolve__run_script", input: ["script": "x"])]
    }

    func testRunningAfterResultWhilePidAlive() {
        let t = J.parse(lines())
        XCTAssertEqual(StateRules.state(of: t, pidAlive: true, now: now), .running(since: J.t("2026-12-05T01:58:00Z")),
                       "result の後でも runner が生きていれば動いている。status_at は依頼の始まり")
        let r = RelayMirror.tanto(Tanto(id: "radio", name: "いつまじラジオ", workdir: "/tmp", rules: []),
                                  state: StateRules.state(of: t, pidAlive: true, now: now), runningTasks: 0, transcript: t)
        XCTAssertEqual(r.status, "running")
        XCTAssertEqual(r.statusAt, "2026-12-05T01:58:00Z")
        // 目印つきで締めていても、生きている間は動いている
        let done = J.parse([J.req("2026-12-05T01:58:00Z", "a"), J.result("出しましたわ。\n【済み】x")])
        XCTAssertEqual(StateRules.state(of: done, pidAlive: true, now: now).code, "running")
        XCTAssertEqual(StateRules.state(of: done, pidAlive: false, now: now).code, "done", "pid が消えたら従来どおり")
        XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now), .idle)
    }

    func testLastActivityAndToolFromSubordinate() {
        let t = J.parse(lines())
        XCTAssertEqual(t.lastSubAt, J.t("2026-12-05T02:10:40Z"))
        XCTAssertEqual(t.lastActivityAt, J.t("2026-12-05T02:10:40Z"))
        XCTAssertEqual(t.lastSubTool, "DaVinci を操作")
        let w = WorkingLine.of(t, pidAlive: true)
        XCTAssertEqual(w, WorkingLine(lastAt: J.t("2026-12-05T02:10:40Z"), tool: "DaVinci を操作", byWorker: true))
        XCTAssertEqual(w?.text(now: now), "作業者が動いています · 最後の動き 1分前 · DaVinci を操作")
        // 裏の作業者の行も、result の後で作業中のまま
        XCTAssertEqual(WorkerRow.rows(t, now: now, pidAlive: true).first?.phase, .working)
    }

    func testStaleAfterTenMinutes() {
        let t = J.parse(lines(lastSub: "2026-12-05T02:00:00Z"))
        let w = WorkingLine.of(t, pidAlive: true)!
        XCTAssertTrue(w.isStale(now: now))
        XCTAssertEqual(w.text(now: now), "作業者が動いています · 最後の動き 12分前（止まっているかも） · DaVinci を操作")
        XCTAssertFalse(WorkingLine.of(J.parse(lines()), pidAlive: true)!.isStale(now: now))
    }

    func testWorkingDisappearsWhenPidGone() {
        let t = J.parse(lines())
        XCTAssertNil(WorkingLine.of(t, pidAlive: false))
        XCTAssertFalse(RelayMirror.items(t, now: now, pidAlive: false).contains { $0.k == "working" })
        let items = RelayMirror.items(t, now: now, pidAlive: true)
        XCTAssertEqual(items.last, RelayItem(k: "working", text: "DaVinci を操作", at: "2026-12-05T02:10:40Z", running: true),
                       "生きている間は末尾に working（n分前は iPhone が組み立てる）")
    }

    func testMidTurnOnlyWhenSubordinateIsNewer() {
        // 指示役がまだ締めていない: 指示役が最後に動いたなら「考えています」に任せる（作業中の行は出さない）
        let leaderLast = J.parse([J.req("2026-12-05T02:00:00Z", "a"),
                                  J.agents("2026-12-05T02:01:00Z", [(id: "w1", desc: "x")]),
                                  Self.subTool("2026-12-05T02:02:00Z", parent: "w1", id: "s1", name: "Read", input: ["file_path": "/a/b.swift"]),
                                  J.text("2026-12-05T02:03:00Z", "途中経過ですわ")])
        XCTAssertNil(WorkingLine.of(leaderLast, pidAlive: true))
        let subLast = J.parse([J.req("2026-12-05T02:00:00Z", "a"),
                               J.agents("2026-12-05T02:01:00Z", [(id: "w1", desc: "x")]),
                               Self.subTool("2026-12-05T02:02:00Z", parent: "w1", id: "s1", name: "Read", input: ["file_path": "/a/b.swift"])])
        XCTAssertEqual(WorkingLine.of(subLast, pidAlive: true)?.tool, "読む: b.swift")
        XCTAssertNil(WorkingLine.of(subLast, pidAlive: true, midTurn: false), "ヘスティアの会話は作業者の行に任せる")
        // 新しい依頼で、前の依頼の作業者の道具は忘れる
        let next = J.parse(lines() + [J.req("2026-12-05T02:11:00Z", "次")])
        XCTAssertNil(next.lastSubTool)
        XCTAssertNil(WorkingLine.of(next, pidAlive: true))
    }

    func testToolText() {
        XCTAssertEqual(WorkingLine.toolText(name: "mcp__DaVinci_Resolve_Studio__render", input: [:]), "DaVinci を操作")
        XCTAssertEqual(WorkingLine.toolText(name: "Bash", input: ["description": "書き出す"]), "コマンド: 書き出す")
        XCTAssertEqual(WorkingLine.toolText(name: "mcp__other__thing", input: [:]), "mcp__other__thing", "知らない道具は名前そのまま")
        XCTAssertEqual(WorkingLine.ago(30), "たった今")
        XCTAssertEqual(WorkingLine.ago(3900), "1時間5分前")
    }
}
