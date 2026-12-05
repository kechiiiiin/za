import XCTest
@testable import ZaCore

/// タスク（za-task が作る作業者の別の会話）の決まり
final class TaskTests: XCTestCase {
    var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    let now = J.t("2026-12-05T02:12:00Z")

    // MARK: 番号振り・一覧の読み書き

    func testNumberingAndReadWrite() throws {
        let store = TaskStore(dir: J.tempDir())
        let a = try store.create(tanto: "kakera-cho", title: "一つ目", now: now)
        let b = try store.create(tanto: "kakera-cho", title: "二つ目", now: now)
        let c = try store.create(tanto: "gento", title: "別の担当", now: now)
        XCTAssertEqual([a.number, b.number, c.number], [1, 2, 1], "番号は担当ごとの連番")
        XCTAssertEqual(b.key, "kakera-cho-t2")
        XCTAssertEqual(b.parent, "kakera-cho")
        XCTAssertEqual(store.load("kakera-cho").map(\.title), ["一つ目", "二つ目"])
        XCTAssertEqual(store.load("kakera-cho").first?.created, now)
        XCTAssertEqual(store.load("nobody"), [])

        // 消しても番号は使い回さない（next を持つ）
        var f = store.file("kakera-cho")
        f.tasks.removeAll { $0.number == 2 }
        try store.save("kakera-cho", f)
        XCTAssertEqual(try store.create(tanto: "kakera-cho", title: "三つ目", now: now).number, 3)
        XCTAssertEqual(TaskStore.nextNumber(TaskFile(next: 1, tasks: [a, b])), 3, "next が古くても最大＋1")
    }

    /// 本物の受け口（scripts/za-task）で番号を振り、座（TaskStore）が同じファイルを読めること。
    /// za-task は runner を起こさず起こし依頼を書くだけで、座（ここでは LaunchDispatch を回す見張りのまね）が起こす。
    /// 擬似の claude で作業者が終わると、報告が指示役の会話にタスクからの知らせ（from: task）として届くこと
    func testZaTaskScriptNumbersAndReportsToLeader() throws {
        let tmp = J.tempDir()
        let config = tmp.appendingPathComponent("config"), state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        for d in [config, state, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try """
        {"vaultRoot": "\(work.path)", "rulesDir": "\(tmp.path)", "stateDir": "\(state.path)",
         "claudePath": "\(repo.appendingPathComponent("scripts/fake-claude.sh").path)"}
        """.write(to: config.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try """
        [{"id": "demo", "name": "擬似", "workdir": "\(work.path)", "rules": []}]
        """.write(to: config.appendingPathComponent("tanto.json"), atomically: true, encoding: .utf8)
        setenv("FAKE_CLAUDE_DELAY", "0.2", 1)
        unsetenv("FAKE_SLEEP"); unsetenv("FAKE_NO_HOOKS")
        // 起こした runner（→ za-task finished）が本物の ~/.config/za に書かないよう、このテストの設定を引き継がせる
        setenv("ZA_CONFIG_DIR", config.path, 1)
        defer { unsetenv("ZA_CONFIG_DIR") }

        func zaTask(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [repo.appendingPathComponent("scripts/za-task").path] + args
            var env = ProcessInfo.processInfo.environment
            env["ZA_CONFIG_DIR"] = config.path
            p.environment = env
            let out = Pipe(); p.standardOutput = out
            try p.run(); p.waitUntilExit()
            return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        }
        let t0 = Date()
        let o1 = try zaTask(["new", "--tanto", "demo", "--title", "一つ目の作業", "--prompt", "擬似の作業1"])
        let o2 = try zaTask(["new", "--tanto", "demo", "--title", "二つ目の作業", "--prompt", "擬似の作業2"])
        XCTAssertLessThan(Date().timeIntervalSince(t0), 3, "作ったらすぐ終わる（作業者を待たない）")
        XCTAssertEqual(o1.trimmingCharacters(in: .whitespacesAndNewlines), "タスク #1 を作りました（demo-t1）")
        XCTAssertTrue(o2.contains("タスク #2"))

        let recs = TaskStore(dir: ConfigStore(dir: config).tasksDir).load("demo")
        XCTAssertEqual(recs.map(\.number), [1, 2])
        XCTAssertEqual(recs.map(\.key), ["demo-t1", "demo-t2"])
        XCTAssertEqual(recs.map(\.title), ["一つ目の作業", "二つ目の作業"])

        // za-task は runner を起こさない（起こし依頼が2件溜まるだけ）
        let launches = LaunchRequestStore(dir: ConfigStore(dir: config).launchDir)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(launches.pending().compactMap(\.request?.key), ["demo-t1", "demo-t2"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.appendingPathComponent("demo-t1.jsonl").path),
                       "za-task 自身は runner を起こさない（起こすのは座）")

        // 座の見張りのまね: 起こし依頼を受け取って起こす（走っていれば受け箱へ）
        let cfg = try ConfigStore(dir: config).loadConfig()
        let runner = repo.appendingPathComponent("scripts/runner.sh").path
        let inbox = Inbox(stateDir: state)
        var launchedAt: [String: Date] = [:]
        func pump() {
            for (url, req) in launches.pending() {
                guard let req else { launches.setAside(url); continue }
                let out = LaunchDispatch.handle(req, config: cfg, runner: runner, inbox: inbox, busy: { k in
                    PidFile.isAlive(stateDir: state, key: k) || (launchedAt[k].map { Date().timeIntervalSince($0) < 3 } ?? false)
                })
                if case .failed(let why) = out { XCTFail(why) }
                if out == .launched { launchedAt[req.key] = Date() }
                launches.remove(url)
            }
        }

        // 2つの作業者が終わり、指示役の会話に2件とも届く（走っていなければ起こし、走っていれば受け箱へ）
        let leader = state.appendingPathComponent("demo.jsonl")
        XCTAssertTrue(wait(60) {
            pump()
            let s = (try? String(contentsOf: leader, encoding: .utf8)) ?? ""
            return s.contains("タスク #1（一つ目の作業）が終わりました。報告:") && s.contains("タスク #2（二つ目の作業）が終わりました。報告:")
        }, "指示役の会話に報告が届く")
        let leaderT = J.parse([try String(contentsOf: leader, encoding: .utf8)])
        let notices = leaderT.items.compactMap { item -> Int? in
            if case .taskNotice(let n, _, _, _) = item { return n } else { return nil }
        }
        XCTAssertEqual(Set(notices), [1, 2], "報告はタスクからの知らせとして並ぶ（利用者の吹き出しにしない）")
        XCTAssertFalse(leaderT.items.contains { if case .request = $0 { return true } else { return false } },
                       "指示役の会話に利用者の依頼は無い")
        let worker = J.parse([try String(contentsOf: state.appendingPathComponent("demo-t1.jsonl"), encoding: .utf8)])
        XCTAssertEqual(TaskRules.phase(of: worker, pidAlive: false, created: recs[0].created, now: Date()).code, "done")
        let list = try zaTask(["list", "--tanto", "demo"])
        XCTAssertTrue(list.contains("#1\t済み\t一つ目の作業"), list)
        // 後片づけ: 起こした runner が終わるのを待つ（その間に来た起こし依頼も受け取る）
        XCTAssertTrue(wait(30) {
            pump()
            return ["demo", "demo-t1", "demo-t2"].allSatisfy { !PidFile.isAlive(stateDir: state, key: $0) } && launches.pending().isEmpty
        })
    }

    // MARK: 状態（作業中・済み・中断）

    func testPhase() {
        let created = J.t("2026-12-05T02:00:00Z")
        let running = J.parse([J.req("2026-12-05T02:00:01Z", "頼みます"), J.initLine(), J.text("2026-12-05T02:01:00Z", "読みました")])
        XCTAssertEqual(TaskRules.phase(of: running, pidAlive: true, created: created, now: now),
                       .working(since: J.t("2026-12-05T02:00:01Z")))
        XCTAssertEqual(TaskRules.phase(of: running, pidAlive: false, created: created, now: now).code, "interrupted")

        let done = J.parse([J.req("2026-12-05T02:00:01Z", "頼みます"), J.text("2026-12-05T02:03:00Z", "直しました"),
                            J.result("直しました。commit abc"), J.exit("2026-12-05T02:04:00Z")])
        XCTAssertEqual(TaskRules.phase(of: done, pidAlive: false, created: created, now: now),
                       .finished(at: J.t("2026-12-05T02:04:00Z")), "目印（【済み】）が無くても result で済み")

        let killed = J.parse([J.req("2026-12-05T02:00:01Z", "頼みます"), J.exit("2026-12-05T02:05:00Z", code: 143)])
        XCTAssertEqual(TaskRules.phase(of: killed, pidAlive: false, created: created, now: now),
                       .interrupted(at: J.t("2026-12-05T02:05:00Z")))

        // 作ったばかり（jsonl も pid もまだ無い）は作業中・しばらく経っても何も無ければ中断
        let empty = Transcript()
        XCTAssertTrue(TaskRules.phase(of: empty, pidAlive: false, created: now.addingTimeInterval(-5), now: now).isWorking)
        XCTAssertEqual(TaskRules.phase(of: empty, pidAlive: false, created: now.addingTimeInterval(-60), now: now).code, "interrupted")

        // 直接送った2件目の依頼で、済みから作業中に戻る
        let again = J.parse([J.req("2026-12-05T02:00:01Z", "頼みます"), J.result("済み"), J.exit("2026-12-05T02:04:00Z"),
                             J.req("2026-12-05T02:10:00Z", "点線にして")])
        XCTAssertTrue(TaskRules.phase(of: again, pidAlive: true, created: created, now: now).isWorking)
    }

    /// 依頼主が止めた（za-stopped）: 中断相当の「止めた」・バッジ kind .stop・会話に区切り行。pid が残っていても止めたことにする。
    /// 止めた後に直接もう一度頼めば、作業中に戻る
    func testStoppedByUser() {
        let created = J.t("2026-12-05T02:00:00Z")
        let stoppedLine = J.json(["type": "za-stopped", "key": "demo-t1", "at": "2026-12-05T02:06:00Z", "by": "user"])
        let lines = [J.req("2026-12-05T02:00:01Z", "頼みます"), J.initLine(), J.text("2026-12-05T02:01:00Z", "読みました"),
                     stoppedLine, J.exit("2026-12-05T02:06:00Z", code: 143)]
        let t = J.parse(lines)
        XCTAssertEqual(t.lastStoppedAt, J.t("2026-12-05T02:06:00Z"))
        XCTAssertEqual(t.items.last, .stopped(at: J.t("2026-12-05T02:06:00Z")))
        let p = TaskRules.phase(of: t, pidAlive: false, created: created, now: now)
        XCTAssertEqual(p, .stopped(at: J.t("2026-12-05T02:06:00Z")))
        XCTAssertEqual(p.code, "stopped")
        XCTAssertFalse(p.isWorking)
        XCTAssertEqual(TaskRules.phase(of: J.parse(Array(lines.prefix(4))), pidAlive: true, created: created, now: now).code,
                       "stopped", "za-stopped の後は pid が消える前でも止めた")
        XCTAssertEqual(TaskRules.badge(p, now: now), Badge(text: "止めた", kind: .stop))
        XCTAssertEqual(TaskRules.badge(p, now: now, header: true), Badge(text: "止めた", kind: .stop))
        XCTAssertTrue(TaskRules.isVisible(p, now: J.t("2026-12-05T02:30:00Z")))
        XCTAssertFalse(TaskRules.isVisible(p, now: J.t("2026-12-05T02:40:00Z")))

        let again = J.parse(lines + [J.req("2026-12-05T02:10:00Z", "やっぱり続けて")])
        XCTAssertTrue(TaskRules.phase(of: again, pidAlive: true, created: created, now: now).isWorking)
    }

    // MARK: 左の一覧に出すタスク・バッジ・群

    func testVisibilityBadgeAndGroup() {
        XCTAssertTrue(TaskRules.isVisible(.working(since: nil), now: now))
        XCTAssertTrue(TaskRules.isVisible(.finished(at: now.addingTimeInterval(-29 * 60)), now: now))
        XCTAssertFalse(TaskRules.isVisible(.finished(at: now.addingTimeInterval(-31 * 60)), now: now), "済んで30分を過ぎたら出さない")
        XCTAssertTrue(TaskRules.isVisible(.interrupted(at: now.addingTimeInterval(-60)), now: now))
        XCTAssertFalse(TaskRules.isVisible(.interrupted(at: nil), now: now))

        XCTAssertEqual(TaskRules.badge(.working(since: now.addingTimeInterval(-240)), now: now), Badge(text: "4分", kind: .run))
        XCTAssertEqual(TaskRules.badge(.working(since: now.addingTimeInterval(-240)), now: now, header: true).text, "作業中 4分")
        XCTAssertEqual(TaskRules.badge(.finished(at: now), now: now), Badge(text: "済み", kind: .done))
        XCTAssertEqual(TaskRules.badge(.interrupted(at: now), now: now).text, "中断")

        XCTAssertEqual(TaskRules.tantoBadge(.idle, runningTasks: 2, now: now), Badge(text: "タスク 2", kind: .run))
        XCTAssertEqual(TaskRules.tantoBadge(.idle, runningTasks: 0, now: now).text, "待機")
        XCTAssertEqual(TaskRules.tantoBadge(.waiting("D1"), runningTasks: 1, now: now).text, "確認待ち", "確認待ちが先")
        XCTAssertEqual(TaskRules.tantoBadge(.done("1.0", at: now), runningTasks: 1, now: now).text, "タスク 1")

        XCTAssertEqual(TaskRules.group(.idle, runningTasks: 1), 1, "動いているタスクがあれば「動いている」")
        XCTAssertEqual(TaskRules.group(.idle, runningTasks: 0), 2)
        XCTAssertEqual(TaskRules.group(.waiting("x"), runningTasks: 1), 0)
        XCTAssertEqual(TaskRules.group(.running(since: nil), runningTasks: 0), 1)
    }

    // MARK: 指示役の会話から作業者の行が消える・タスクの会話の頭

    func testLeaderConversationHidesWorkers() {
        let t = J.parse([J.req("2026-12-05T01:00:00Z", "直して"), J.text("2026-12-05T01:00:10Z", "頼みますわね"),
                         J.agents("2026-12-05T01:00:20Z", [("w1", "作業者の仕事")]),
                         J.toolUse("2026-12-05T01:00:30Z", id: "b1", name: "Bash", input: ["description": "タスクを作る", "command": "za-task new"]),
                         J.toolResult("2026-12-05T01:00:31Z", "b1", "タスク #1 を作りました（demo-t1）"),
                         J.toolResult("2026-12-05T01:05:00Z", "w1", "済み")])
        XCTAssertTrue(t.items.contains(.worker(id: "w1")))
        let shown = LeaderConversation.items(t.items)
        XCTAssertFalse(shown.contains { if case .worker = $0 { return true } else { return false } }, "作業者の行は出さない")
        XCTAssertTrue(shown.contains(.tool(id: "b1")), "za-task を呼んだ Bash は道具の行として残る")
        XCTAssertEqual(shown.count, t.items.count - 1)
    }

    func testTaskConversationSplitsLead() {
        let t = J.parse([J.req("2026-12-05T01:00:00Z", "指示役からの依頼"), J.text("2026-12-05T01:00:10Z", "始めます"),
                         J.req("2026-12-05T01:02:00Z", "直接の依頼")])
        let s = TaskConversation.split(t.items)
        XCTAssertEqual(s.lead, "指示役からの依頼")
        XCTAssertFalse(s.rest.contains { if case .separator = $0 { return true } else { return false } })
        XCTAssertEqual(s.rest.count, 2)
        XCTAssertEqual(TaskConversation.split([]).lead, nil)
    }

    private func wait(_ seconds: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return cond()
    }
}
