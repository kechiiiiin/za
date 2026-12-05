import XCTest
@testable import ZaCore

final class StateTests: XCTestCase {
    let now = J.t("2026-12-05T02:12:00Z")

    func testRunningWhileNoResultAndPidAlive() {
        let t = J.parse([J.req("2026-12-05T02:00:00Z", "直して"), J.initLine(), J.text("2026-12-05T02:00:05Z", "読みますわ")])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: true, now: now), .running(since: J.t("2026-12-05T02:00:00Z")))
        XCTAssertEqual(Badge.of(.running(since: J.t("2026-12-05T02:00:00Z")), now: now).text, "12分")
        XCTAssertEqual(Badge.of(.running(since: J.t("2026-12-05T02:00:00Z")), now: now, header: true).text, "実装中 12分")
        XCTAssertEqual(Badge.of(.running(since: J.t("2026-12-05T02:00:00Z")), now: now, header: true, hestia: true).text, "考え中 12分")
    }

    func testInterruptedWhenNoResultAndPidDead() {
        let t = J.parse([J.req("2026-12-05T02:00:00Z", "直して"), J.text("2026-12-05T02:00:05Z", "読みますわ"),
                         J.exit("2026-12-05T02:01:00Z", code: 1)])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now), .interrupted)
        XCTAssertEqual(Badge.of(.interrupted, now: now).text, "中断")
    }

    func testWaiting() {
        let body = "本番の D1 に migration を流してよいかしら？\n【確認待ち】本番 D1 に列を足す"
        let t = J.parse([J.req("2026-12-05T02:00:00Z", "目次"), J.text("2026-12-05T02:03:00Z", body),
                         J.result(body), J.exit("2026-12-05T02:03:01Z")])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now), .waiting("本番 D1 に列を足す"))
        XCTAssertEqual(Badge.of(.waiting("x"), now: now), Badge(text: "確認待ち", kind: .wait))
    }

    func testDoneAndLegacyDistributed() {
        for tag in ["【済み】", "【配布済み】"] {
            let body = "出しましたわ。\n\(tag)20261204.0912\n"
            let t = J.parse([J.req("2026-12-05T01:30:00Z", "余白"), J.text("2026-12-05T01:40:00Z", body),
                             J.result(body), J.exit("2026-12-05T01:52:00Z")])
            XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now),
                           .done("20261204.0912", at: J.t("2026-12-05T01:52:00Z")), tag)
            XCTAssertEqual(Badge.of(StateRules.state(of: t, pidAlive: false, now: now), now: now).text, "済み 20分前")
        }
    }

    func testDoneFadesToIdleAfterADay() {
        let body = "出しましたわ。\n【済み】x"
        let t = J.parse([J.req("2026-12-03T01:30:00Z", "a"), J.result(body), J.exit("2026-12-03T01:52:00Z")])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now), .idle)
    }

    func testIdle() {
        XCTAssertEqual(StateRules.state(of: J.parse([]), pidAlive: false, now: now), .idle)
        let t = J.parse([J.req("2026-12-05T01:30:00Z", "質問"), J.result("答えだけですわ。"), J.exit("2026-12-05T01:31:00Z")])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: false, now: now), .idle)
        XCTAssertEqual(Badge.of(.idle, now: now).text, "待機")
    }

    func testMarkerOnlyOnLastLine() {
        XCTAssertNil(Marker.parse("【済み】は前の行\nでも最後は普通"))
        XCTAssertEqual(Marker.parse("a\n【済み】 0.1.1  \n\n"), .done("0.1.1"))
    }

    func testNewRequestAfterResultIsRunning() {
        let t = J.parse([J.req("2026-12-05T01:00:00Z", "a"), J.result("【済み】x"), J.exit("2026-12-05T01:10:00Z"),
                         J.req("2026-12-05T02:10:00Z", "b")])
        XCTAssertEqual(StateRules.state(of: t, pidAlive: true, now: now), .running(since: J.t("2026-12-05T02:10:00Z")))
        XCTAssertEqual(t.turn, 2)
    }

    func testGroupOrder() {
        XCTAssertLessThan(StateRules.group(.waiting("x")), StateRules.group(.running(since: nil)))
        XCTAssertLessThan(StateRules.group(.running(since: nil)), StateRules.group(.idle))
        XCTAssertFalse(StateRules.canDispatchQueue(.running(since: nil)))
        XCTAssertTrue(StateRules.canDispatchQueue(.done("x", at: nil)))
    }

    func testComposerPolicy() {
        XCTAssertTrue(ComposerPolicy.shouldSend(isReturn: true, command: true, hasMarkedText: false))
        XCTAssertFalse(ComposerPolicy.shouldSend(isReturn: true, command: true, hasMarkedText: true), "変換中は送らない")
        XCTAssertFalse(ComposerPolicy.shouldSend(isReturn: true, command: false, hasMarkedText: false), "Enter だけでは送らない")
        XCTAssertFalse(ComposerPolicy.shouldSend(isReturn: true, command: false, hasMarkedText: true))
    }

    func testUsageToday() {
        let t = J.parse([J.req("2026-12-05T01:00:00Z", "a"), J.result("x", cost: 1.1), J.exit("2026-12-05T01:10:00Z"),
                         J.req("2026-12-03T01:00:00Z", "old"), J.result("y", cost: 9), J.exit("2026-12-03T01:10:00Z")])
        var cal = Calendar(identifier: .gregorian); cal.timeZone = J.tokyo
        XCTAssertEqual(Usage.today([t], now: now, calendar: cal), 1.1, accuracy: 0.001)
    }

    // MARK: ToolGroup（道具のまとまり：いつも1行にたたむ・件数・失敗数・いまの1件）

    private func row(_ id: String, verb: String = "コマンド", summary: String = "make build", phase: ToolRow.Phase) -> ToolRow {
        ToolRow(id: id, icon: "⚙", verb: verb, summary: summary, phase: phase)
    }

    func testToolGroupSingleFinishedRow() {
        let g = ToolGroup.make([row("1", phase: .finished)])
        XCTAssertEqual(g, ToolGroup(count: 1, failedCount: 0, isRunning: false))
    }

    func testToolGroupFinishedWithFailure() {
        let g = ToolGroup.make([row("1", phase: .finished), row("2", phase: .failed), row("3", phase: .finished)])
        XCTAssertEqual(g.count, 3)
        XCTAssertEqual(g.failedCount, 1)
        XCTAssertFalse(g.isRunning)
    }

    func testToolGroupRunningShowsCurrentOneOnly() {
        let g = ToolGroup.make([row("1", verb: "読む", summary: "a.swift", phase: .finished),
                                row("2", verb: "コマンド", summary: "make build", phase: .working)])
        XCTAssertEqual(g, ToolGroup(count: 2, failedCount: 0, isRunning: true,
                                   currentVerb: "コマンド", currentSummary: "make build"))
    }

    func testToolGroupInterruptedIsNotRunning() {
        let g = ToolGroup.make([row("1", phase: .interrupted)])
        XCTAssertFalse(g.isRunning)
        XCTAssertEqual(g.currentVerb, "")
    }
}
