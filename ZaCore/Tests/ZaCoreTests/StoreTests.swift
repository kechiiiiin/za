import XCTest
@testable import ZaCore

final class StoreTests: XCTestCase {
    func testQueueInAndOut() throws {
        let q = RequestQueue(dir: J.tempDir())
        XCTAssertNil(try q.popFirst("kakera-cho"))
        try q.enqueue("kakera-cho", text: "一つ目")
        let second = try q.enqueue("kakera-cho", text: "二つ目")
        try q.enqueue("za", text: "別の担当")
        XCTAssertEqual(q.items("kakera-cho").map(\.text), ["一つ目", "二つ目"])
        XCTAssertEqual(try q.popFirst("kakera-cho")?.text, "一つ目")
        XCTAssertEqual(q.items("kakera-cho").map(\.id), [second.id])
        try q.remove("kakera-cho", id: second.id)
        XCTAssertEqual(q.items("kakera-cho"), [])
        XCTAssertEqual(q.items("za").count, 1)
    }

    func testInboxAddAndPendingCount() throws {
        let state = J.tempDir()
        let inbox = Inbox(stateDir: state)
        XCTAssertEqual(inbox.pendingCount("demo"), 0)
        let a = try inbox.add("demo", text: "一つ目", at: J.t("2026-12-05T02:00:00Z"))
        let b = try inbox.add("demo", text: "二つ目", at: J.t("2026-12-05T02:00:01Z"))
        XCTAssertEqual(inbox.pendingCount("demo"), 2)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "一つ目")
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "二つ目")
        XCTAssertTrue(a.lastPathComponent < b.lastPathComponent, "時刻で古い順に並ぶファイル名")
        XCTAssertEqual(inbox.pendingCount("other"), 0, "キーごとに分かれる")

        // フックが拾う（delivered へ mv）のを模す。delivered は数えない
        let d = inbox.deliveredDir("demo")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: a, to: d.appendingPathComponent(a.lastPathComponent))
        XCTAssertEqual(inbox.pendingCount("demo"), 1)
    }

    func testHestiaThreadTitleIs16Chars() {
        XCTAssertEqual(HestiaThread.title(from: "今日の夜ごはんを決めてほしい。冷蔵庫には鶏むねがある"), "今日の夜ごはんを決めてほしい。冷")
        XCTAssertEqual(HestiaThread.title(from: "一行目\n二行目"), "一行目 二行目")
        XCTAssertEqual(HestiaThread.title(from: "短い"), "短い")
        XCTAssertEqual(HestiaThread.title(from: "  \n"), "スクショ")
    }

    func testHestiaThreadsNewestFirstAndTitleFromFirstMessage() throws {
        let s = HestiaThreadStore(url: J.tempDir().appendingPathComponent("hestia-threads.json"))
        let a = try s.create(now: J.t("2026-12-01T00:00:00Z"))
        let b = try s.create(now: J.t("2026-12-02T00:00:00Z"))
        XCTAssertEqual(s.load().map(\.key), [b.key, a.key])
        try s.touch(a.key, message: "筋トレの量を見直したい", now: J.t("2026-12-03T00:00:00Z"))
        try s.touch(a.key, message: "二回目の発言は題にしない", now: J.t("2026-12-03T01:00:00Z"))
        let list = s.load()
        XCTAssertEqual(list.map(\.key), [a.key, b.key])
        XCTAssertEqual(list[0].title, "筋トレの量を見直したい")
        XCTAssertEqual(list[1].title, "新しい会話")
        XCTAssertTrue(a.key.hasPrefix("hestia-"))
    }

    func testWhenLabel() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = J.tokyo
        let now = J.t("2026-12-05T02:12:00Z")
        XCTAssertEqual(HestiaThread.whenLabel(J.t("2026-12-04T23:10:00Z"), now: now, calendar: cal), "今日 8:10")
        XCTAssertEqual(HestiaThread.whenLabel(J.t("2026-12-04T03:00:00Z"), now: now, calendar: cal), "昨日")
        XCTAssertEqual(HestiaThread.whenLabel(J.t("2026-12-02T03:00:00Z"), now: now, calendar: cal), "12/2")
    }

    func testConfigAndTantoRoundTrip() throws {
        let dir = J.tempDir()
        try """
        {"vaultRoot":"~/v","rulesDir":"~/v/.claude/leaders","stateDir":"~/.local/state/app-leader","claudePath":"claude"}
        """.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let store = ConfigStore(dir: dir)
        let c = try store.loadConfig()
        XCTAssertEqual(c.vaultURL.path, NSHomeDirectory() + "/v")
        XCTAssertEqual(c.newPageFolder, "me")
        XCTAssertEqual(try store.loadTanto(), [])
        try store.appendTanto(Tanto(id: "a", name: "A", workdir: "~/w", rules: ["common.md"]))
        try store.appendTanto(Tanto(id: "b", name: "B", workdir: "~/w", rules: ["common.md", "_new.md"]))
        XCTAssertEqual(try store.loadTanto().map(\.id), ["a", "b"])
    }

    func testEffectiveRulesSwapNewForOwn() {
        let rules = URL(fileURLWithPath: "/r")
        let t = Tanto(id: "kakei", name: "家計", workdir: "~/v", rules: ["common.md", "_new.md"])
        XCTAssertEqual(t.effectiveRules(rulesDir: rules, fileExists: { _ in false }), ["/r/common.md", "/r/_new.md"])
        XCTAssertEqual(t.effectiveRules(rulesDir: rules, fileExists: { $0 == "/r/kakei.md" }), ["/r/common.md", "/r/kakei.md"])
    }

    func testMakeID() {
        XCTAssertEqual(Tanto.makeID(name: "Slides", existing: []), "slides")
        XCTAssertEqual(Tanto.makeID(name: "Slides", existing: ["slides"]), "slides-2")
        XCTAssertTrue(Tanto.makeID(name: "確定申告", existing: []).hasPrefix("tanto-"))
    }
}
