import XCTest
@testable import ZaCore

final class TranscriptTests: XCTestCase {
    func testConversationItemsAndSeparators() {
        let t = J.parse([
            J.req("2026-12-03T12:00:00Z", "予定を絞って"),      // JST 12/3 21:00
            J.text("2026-12-03T12:00:10Z", "引き継ぎを読みましたわ。"),
            J.text("2026-12-03T12:00:11Z", "   "),               // 空は出さない
            J.result("【済み】x"), J.exit("2026-12-03T12:05:00Z"),
            J.req("2026-12-03T16:00:00Z", "余白"),                // JST 12/4 1:00 → 区切り
        ])
        XCTAssertEqual(t.items, [
            .separator("12/3"),
            .request(text: "予定を絞って", at: J.t("2026-12-03T12:00:00Z")),
            .assistant(text: "引き継ぎを読みましたわ。", at: J.t("2026-12-03T12:00:10Z")),
            .separator("12/4"),
            .request(text: "余白", at: J.t("2026-12-03T16:00:00Z")),
        ])
    }

    func testLegacyRequestHasNoText() {
        let t = J.parse([J.legacyReq("2026-12-03T22:01:40Z")])
        XCTAssertEqual(t.items.last, .request(text: nil, at: J.t("2026-12-03T22:01:40Z")))
    }

    func testWorkerRowFinishedWithElapsedAndHandback() {
        let t = J.parse([
            J.req("2026-12-05T02:00:00Z", "直して"),
            J.agents("2026-12-05T02:00:10Z", [("toolu_1", "件数の文字を13ptに")]),
            J.subUser("2026-12-05T02:00:11Z", parent: "toolu_1"),
            J.text("2026-12-05T02:01:00Z", "作業者の独り言", parent: "toolu_1"),   // 作業者の中身は会話に出さない
            J.handback("2026-12-05T02:02:50Z", parent: "toolu_1", "直しました。commit 7a7bec5"),
            J.toolResult("2026-12-05T02:02:53Z", "toolu_1", "報告は別に届きました"),
        ])
        XCTAssertEqual(t.items.count, 3)
        let rows = WorkerRow.rows(t, now: J.t("2026-12-05T02:10:00Z"), pidAlive: true)
        XCTAssertEqual(rows, [WorkerRow(id: "toolu_1", number: 1, title: "件数の文字を13ptに", seconds: 163, phase: .finished)])
        XCTAssertEqual(ZaTime.duration(rows[0].seconds), "2分43秒")
        XCTAssertEqual(t.workers["toolu_1"]?.result, "直しました。commit 7a7bec5")
        XCTAssertEqual(t.workers["toolu_1"]?.prompt, "頼む中身: 件数の文字を13ptに")
    }

    func testTwoWorkersInParallel() {
        let lines = [
            J.req("2026-12-05T02:00:00Z", "声の差と無音"),
            J.text("2026-12-05T02:00:05Z", "作業者を2人並べますわね。"),
            J.agents("2026-12-05T02:01:00Z", [("toolu_a", "2人の声の差を測る"), ("toolu_b", "無音を詰めて書き出す")]),
        ]
        let now = J.t("2026-12-05T02:05:00Z")
        var t = J.parse(lines)
        var rows = WorkerRow.rows(t, now: now, pidAlive: true)
        XCTAssertEqual(rows.map(\.number), [1, 2])
        XCTAssertEqual(rows.map(\.phase), [.working, .working])
        XCTAssertEqual(rows.map(\.seconds), [240, 240])
        XCTAssertEqual(rows[0].statusText, "作業中")

        // 1人目だけ終わる
        t = J.parse(lines + [J.toolResult("2026-12-05T02:04:01Z", "toolu_a", "A: -19.8 LUFS")])
        rows = WorkerRow.rows(t, now: now, pidAlive: true)
        XCTAssertEqual(rows[0], WorkerRow(id: "toolu_a", number: 1, title: "2人の声の差を測る", seconds: 181, phase: .finished))
        XCTAssertEqual(rows[1].phase, .working)

        // runner が居なくなった → 中断
        rows = WorkerRow.rows(t, now: now, pidAlive: false)
        XCTAssertEqual(rows[1].phase, .interrupted)
    }

    func testWorkerNumberingRestartsPerRequest() {
        let t = J.parse([
            J.req("2026-12-05T01:00:00Z", "a"), J.agents("2026-12-05T01:00:01Z", [("w1", "一つ目")]),
            J.toolResult("2026-12-05T01:01:00Z", "w1", "ok"), J.result("【済み】a"), J.exit("2026-12-05T01:02:00Z"),
            J.req("2026-12-05T02:00:00Z", "b"), J.agents("2026-12-05T02:00:01Z", [("w2", "二つ目")]),
        ])
        XCTAssertEqual(t.orderedWorkers.map(\.number), [1, 1])
        XCTAssertEqual(t.orderedWorkers.map(\.turn), [1, 2])
    }

    func testBackgroundWorkerEndsByTaskUpdated() {
        let endMs = J.t("2026-12-05T02:03:00Z").timeIntervalSince1970 * 1000
        let t = J.parse([
            J.req("2026-12-05T02:00:00Z", "裏で"),
            J.agents("2026-12-05T02:00:00Z", [("toolu_bg", "裏の作業")], background: true),
            J.taskStarted("task1", tool: "toolu_bg"),
            J.toolResult("2026-12-05T02:00:01Z", "toolu_bg", "Async agent launched"),
        ])
        XCTAssertEqual(WorkerRow.rows(t, now: J.t("2026-12-05T02:01:00Z"), pidAlive: true)[0].phase, .working)
        let t2 = J.parse([
            J.req("2026-12-05T02:00:00Z", "裏で"),
            J.agents("2026-12-05T02:00:00Z", [("toolu_bg", "裏の作業")], background: true),
            J.taskStarted("task1", tool: "toolu_bg"),
            J.toolResult("2026-12-05T02:00:01Z", "toolu_bg", "Async agent launched"),
            J.taskUpdated("task1", endMs: endMs),
        ])
        let r = WorkerRow.rows(t2, now: J.t("2026-12-05T02:10:00Z"), pidAlive: true)[0]
        XCTAssertEqual(r.phase, .finished)
        XCTAssertEqual(r.seconds, 180)
    }

    func testIncrementalIngestMatchesWholeParse() {
        let lines = [J.req("2026-12-05T02:00:00Z", "x"), J.agents("2026-12-05T02:00:10Z", [("w", "y")]),
                     J.toolResult("2026-12-05T02:01:00Z", "w", "ok"), J.result("【済み】z"), J.exit("2026-12-05T02:02:00Z")]
        var t = Transcript(timeZone: J.tokyo)
        for l in lines { t.ingest(line: l) }
        let whole = J.parse(lines)
        XCTAssertEqual(t.items, whole.items)
        XCTAssertEqual(t.lastResultAt, J.t("2026-12-05T02:02:00Z"))
        XCTAssertEqual(t.costs.first?.at, J.t("2026-12-05T02:02:00Z"))
    }

    func testBrokenLinesAreSkipped() {
        let t = J.parse(["{not json", "", J.req("2026-12-05T02:00:00Z", "x")])
        XCTAssertEqual(t.turn, 1)
    }

    func testToolUseAppearsAsToolRowAndMatchesResult() {
        let t = J.parse([
            J.req("2026-12-05T02:00:00Z", "直して"),
            J.toolUse("2026-12-05T02:00:01Z", id: "toolu_b1", name: "Bash", input: ["description": "make build", "command": "make build"]),
            J.toolResult("2026-12-05T02:00:10Z", "toolu_b1", "build: ok"),
        ])
        XCTAssertEqual(t.items.last, .tool(id: "toolu_b1"))
        let row = ToolRow.rows(t, now: J.t("2026-12-05T02:01:00Z"), pidAlive: true)[0]
        XCTAssertEqual(row, ToolRow(id: "toolu_b1", icon: "⚙", verb: "コマンド", summary: "make build", phase: .finished))
        XCTAssertEqual(t.tools["toolu_b1"]?.result, "build: ok")
    }

    func testToolUseLabelsPerKind() {
        XCTAssertEqual(Transcript.toolLabel(name: "Read", input: ["file_path": "/a/b/AGENTS.md"]).summary, "AGENTS.md")
        XCTAssertEqual(Transcript.toolLabel(name: "Read", input: ["file_path": "/a/b/AGENTS.md"]).verb, "読む")
        XCTAssertEqual(Transcript.toolLabel(name: "Edit", input: ["file_path": "/x/App/Y.swift"]).verb, "書き換え")
        XCTAssertEqual(Transcript.toolLabel(name: "Write", input: ["file_path": "/x/App/Y.swift"]).verb, "書く")
        XCTAssertEqual(Transcript.toolLabel(name: "Grep", input: ["pattern": "foo"]).summary, "foo")
        XCTAssertEqual(Transcript.toolLabel(name: "Skill", input: ["skill": "wiki"]).verb, "スキル")
    }

    func testToolUseStillRunningThenFailed() {
        let lines = [
            J.req("2026-12-05T02:00:00Z", "直して"),
            J.toolUse("2026-12-05T02:00:01Z", id: "toolu_e1", name: "Edit", input: ["file_path": "/x/A.swift"]),
        ]
        let running = J.parse(lines)
        XCTAssertEqual(ToolRow.rows(running, now: J.t("2026-12-05T02:00:30Z"), pidAlive: true)[0].phase, .working)

        let failed = J.parse(lines + [J.toolResult("2026-12-05T02:00:05Z", "toolu_e1", "エラー", isError: true)])
        XCTAssertEqual(ToolRow.rows(failed, now: J.t("2026-12-05T02:00:30Z"), pidAlive: true)[0].phase, .failed)
    }

    func testAgentAndTaskStillGoThroughWorkerNotTool() {
        let t = J.parse([J.req("2026-12-05T02:00:00Z", "a"), J.agents("2026-12-05T02:00:01Z", [("w1", "一つ目")])])
        XCTAssertEqual(t.items.last, .worker(id: "w1"))
        XCTAssertTrue(t.tools.isEmpty)
    }

    func testStreamingTextDeltaAccumulatesThenFinalizesWithoutDuplicate() {
        var t = Transcript(timeZone: J.tokyo)
        for l in [J.req("2026-12-05T02:00:00Z", "書いて")] { t.ingest(line: l) }
        t.ingest(line: J.streamMessageStart("2026-12-05T02:00:01Z"))
        t.ingest(line: J.streamTextDelta("2026-12-05T02:00:01Z", "引き継ぎ"))
        XCTAssertTrue(t.isStreaming)
        XCTAssertEqual(t.items.last, .assistant(text: "引き継ぎ", at: J.t("2026-12-05T02:00:01Z")))
        t.ingest(line: J.streamTextDelta("2026-12-05T02:00:02Z", "を読みましたわ。"))
        XCTAssertEqual(t.items.last, .assistant(text: "引き継ぎを読みましたわ。", at: J.t("2026-12-05T02:00:02Z")))
        let countWhileStreaming = t.items.count
        // 完成版が届く → 置き換わる（二重に出さない）
        t.ingest(line: J.text("2026-12-05T02:00:03Z", "引き継ぎを読みましたわ。作業者に頼みますわね。"))
        XCTAssertFalse(t.isStreaming)
        XCTAssertEqual(t.items.count, countWhileStreaming, "積んでいる間と完成版の置き換えで件数は変わらない")
        XCTAssertEqual(t.items.last, .assistant(text: "引き継ぎを読みましたわ。作業者に頼みますわね。", at: J.t("2026-12-05T02:00:03Z")))
    }

    func testStreamEventIgnoredByStateRulesAndOldJsonlStillWorks() {
        let withStream = J.parse([
            J.req("2026-12-05T02:00:00Z", "a"), J.streamMessageStart("2026-12-05T02:00:01Z"),
            J.streamTextDelta("2026-12-05T02:00:01Z", "x"), J.text("2026-12-05T02:00:02Z", "x"),
            J.result("【済み】x"), J.exit("2026-12-05T02:01:00Z"),
        ])
        let withoutStream = J.parse([
            J.req("2026-12-05T02:00:00Z", "a"), J.text("2026-12-05T02:00:02Z", "x"),
            J.result("【済み】x"), J.exit("2026-12-05T02:01:00Z"),
        ])
        let now = J.t("2026-12-05T02:10:00Z")
        XCTAssertEqual(StateRules.state(of: withStream, pidAlive: false, now: now),
                       StateRules.state(of: withoutStream, pidAlive: false, now: now))
    }

    func testSubAgentStreamEventsAreIgnored() {
        var t = Transcript(timeZone: J.tokyo)
        for l in [J.req("2026-12-05T02:00:00Z", "a"), J.agents("2026-12-05T02:00:01Z", [("w1", "一つ目")])] { t.ingest(line: l) }
        let before = t.items.count
        t.ingest(line: J.streamTextDelta("2026-12-05T02:00:02Z", "作業者の独り言", parent: "w1"))
        XCTAssertEqual(t.items.count, before, "parent 付きの stream_event は無視する")
        XCTAssertFalse(t.isStreaming)
    }

    func testInjectedRequestAppearsButDoesNotCountAsNewTurn() {
        let t = J.parse([
            J.req("2026-12-05T02:00:00Z", "直して"),
            J.agents("2026-12-05T02:00:10Z", [("w1", "一つ目")]),
            J.inject("2026-12-05T02:00:20Z", "途中で届いた依頼"),
            J.toolResult("2026-12-05T02:01:00Z", "w1", "ok"),
        ])
        XCTAssertEqual(t.turn, 1, "za-inject は新しい依頼として数えない（同じターンの中）")
        XCTAssertEqual(t.lastRequestSeq, 1, "lastRequestSeq も進めない")
        XCTAssertEqual(t.injectedCount, 1)
        XCTAssertEqual(t.items, [
            .separator("12/5"),
            .request(text: "直して", at: J.t("2026-12-05T02:00:00Z")),
            .worker(id: "w1"),
            .request(text: "途中で届いた依頼", at: J.t("2026-12-05T02:00:20Z"), injected: true),
        ])
        // 作業者の「現在のターン」の判定（WorkerRow）にも影響しない
        let rows = WorkerRow.rows(t, now: J.t("2026-12-05T02:02:00Z"), pidAlive: true)
        XCTAssertEqual(rows[0].phase, .finished)
    }

    func testInjectedRequestDoesNotChangeStateRules() {
        let withInject = J.parse([
            J.req("2026-12-05T02:00:00Z", "a"), J.inject("2026-12-05T02:00:05Z", "b"),
            J.result("【済み】x"), J.exit("2026-12-05T02:01:00Z"),
        ])
        let withoutInject = J.parse([
            J.req("2026-12-05T02:00:00Z", "a"),
            J.result("【済み】x"), J.exit("2026-12-05T02:01:00Z"),
        ])
        let now = J.t("2026-12-05T02:10:00Z")
        XCTAssertEqual(StateRules.state(of: withInject, pidAlive: false, now: now),
                       StateRules.state(of: withoutInject, pidAlive: false, now: now))
        XCTAssertEqual(withInject.turn, withoutInject.turn)
    }

    func testTailReadsOnlyClosedLines() throws {
        let dir = J.tempDir()
        let u = dir.appendingPathComponent("k.jsonl")
        try "a\nb".write(to: u, atomically: true, encoding: .utf8)
        let tail = JsonlTail(url: u)
        XCTAssertEqual(tail.poll().lines, ["a"])
        let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); h.write("c\nd\n".data(using: .utf8)!); try h.close()
        XCTAssertEqual(tail.poll().lines, ["bc", "d"])
        XCTAssertEqual(tail.poll().lines, [])
        try "z\n".write(to: u, atomically: true, encoding: .utf8)
        let r = tail.poll()
        XCTAssertTrue(r.reset)
        XCTAssertEqual(r.lines, ["z"])
    }
}
