import XCTest
@testable import ZaCore

/// 起こし依頼（za-task が書き、座が受け取って runner を起こす）と、送り手の区別（from: task）
final class LaunchTests: XCTestCase {
    var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: 起こし依頼の書き出し・読み取り

    func testWriteAndReadLaunchRequests() throws {
        let store = LaunchRequestStore(dir: J.tempDir().appendingPathComponent("launch"))
        XCTAssertTrue(store.pending().isEmpty, "置き場が無ければ空")
        let a = LaunchRequest(key: "demo-t1", workdir: "/w", rules: ["/r/worker-rules.md"], request: "作業して",
                              model: "sonnet", newSession: true)
        let b = LaunchRequest(key: "demo", workdir: "/w", rules: [], request: "タスク #1（x）が終わりました。報告:\n済み",
                              model: "opus", newSession: false, from: "task", task: 1)
        let ua = try store.write(a, at: J.t("2026-12-05T02:00:00Z"))
        try store.write(b, at: J.t("2026-12-05T02:00:01Z"))
        XCTAssertTrue(ua.lastPathComponent.contains("demo-t1"))
        let list = store.pending()
        XCTAssertEqual(list.map(\.request), [a, b], "古い順に読める")
        XCTAssertTrue(list[1].request!.isFromTask)

        // 読めないファイルは nil で返り、脇へ寄せられる。一時名（. で始まる）は数えない
        let broken = store.dir.appendingPathComponent("2026-12-05T020002.000Z-x.json")
        try "{".write(to: broken, atomically: true, encoding: .utf8)
        try "{}".write(to: store.dir.appendingPathComponent(".tmp.json.tmp"), atomically: true, encoding: .utf8)
        XCTAssertEqual(store.pending().count, 3)
        XCTAssertNil(store.pending()[2].request)
        store.setAside(broken)
        store.remove(ua)
        XCTAssertEqual(store.pending().map(\.request), [b])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.dir.appendingPathComponent("failed/\(broken.lastPathComponent)").path))
    }

    /// 本物の za-task が書く起こし依頼を、座（LaunchRequestStore）が読める。runner は起こさない
    func testZaTaskWritesLaunchRequestsInsteadOfLaunching() throws {
        let env = try makeEnv()
        XCTAssertEqual(try zaTask(env, ["new", "--tanto", "demo", "--title", "一つ目", "--prompt", "擬似の作業"]).trimmingCharacters(in: .whitespacesAndNewlines),
                       "タスク #1 を作りました（demo-t1）")
        let list = LaunchRequestStore(dir: env.config.appendingPathComponent("launch")).pending()
        XCTAssertEqual(list.count, 1)
        let r = try XCTUnwrap(list.first?.request)
        XCTAssertEqual(r.key, "demo-t1")
        XCTAssertEqual(r.workdir, env.work.path)
        XCTAssertEqual(r.request, "擬似の作業")
        XCTAssertEqual(r.model, "sonnet")
        XCTAssertTrue(r.newSession)
        XCTAssertNil(r.from)
        XCTAssertEqual(r.rules.map { URL(fileURLWithPath: $0).lastPathComponent }, ["worker-rules.md"])
        XCTAssertNotNil(r.created)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.state.appendingPathComponent("demo-t1.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.state.appendingPathComponent("demo-t1.pid").path))
    }

    /// za-task finished: 指示役が止まっていれば from: task つきの起こし依頼（--resume）、走っていれば受け箱（名前に -task<番号>-）
    func testZaTaskFinishedMarksSenderAsTask() throws {
        let env = try makeEnv()
        _ = try zaTask(env, ["new", "--tanto", "demo", "--title", "一つ目", "--prompt", "擬似の作業"])
        let launches = LaunchRequestStore(dir: env.config.appendingPathComponent("launch"))
        for (u, _) in launches.pending() { launches.remove(u) }
        try [J.req("2026-12-05T02:00:00Z", "擬似の作業"), J.result("直しました。commit abc"), J.exit("2026-12-05T02:01:00Z")]
            .joined(separator: "\n").appending("\n")
            .write(to: env.state.appendingPathComponent("demo-t1.jsonl"), atomically: true, encoding: .utf8)

        // 指示役は止まっている → 起こし依頼
        _ = try zaTask(env, ["finished", "--key", "demo-t1", "--code", "0"])
        let r = try XCTUnwrap(launches.pending().first?.request)
        XCTAssertEqual(r.key, "demo")
        XCTAssertEqual(r.from, "task")
        XCTAssertEqual(r.task, 1)
        XCTAssertFalse(r.newSession)
        XCTAssertEqual(r.model, "opus")
        XCTAssertTrue(r.request.hasPrefix("タスク #1（一つ目）が終わりました。報告:\n直しました。commit abc"), r.request)
        for (u, _) in launches.pending() { launches.remove(u) }

        // 指示役が走っている（pid がこのテストのプロセス）→ 受け箱に、送り手の区別つきで
        try "\(getpid())\n".write(to: env.state.appendingPathComponent("demo.pid"), atomically: true, encoding: .utf8)
        _ = try zaTask(env, ["finished", "--key", "demo-t1", "--code", "0"])
        XCTAssertTrue(launches.pending().isEmpty, "走っていれば起こし依頼は書かない")
        let inbox = Inbox(stateDir: env.state)
        let files = inbox.pendingFiles("demo")
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(Inbox.fromTask(files[0].lastPathComponent), 1)
        XCTAssertEqual(inbox.pendingCount("demo"), 0, "タスクからの知らせは「次の区切りで渡す依頼」に数えない")
    }

    // MARK: 座の受け取り方（LaunchDispatch）

    func testDispatchLaunchesOrPutsInInbox() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path, claudePath: "/usr/bin/false")
        let inbox = Inbox(stateDir: state)
        let report = LaunchRequest(key: "demo", workdir: "/w", rules: ["/r/demo.md"], request: "タスク #2（x）が終わりました。",
                                   model: "opus", newSession: false, from: "task", task: 2)

        // 止まっている → 起こす（runner の環境に送り手が入る）
        var jobs: [RunnerLauncher.Job] = []
        XCTAssertEqual(LaunchDispatch.handle(report, config: config, runner: "/x/runner.sh", inbox: inbox,
                                             busy: { _ in false }, launch: { jobs.append($0) }), .launched)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].arguments, ["/x/runner.sh", "demo", "/w", "/r/demo.md", "--", "タスク #2（x）が終わりました。"])
        let env = jobs[0].environment(base: ["ZA_FROM": "stale"])
        XCTAssertEqual(env["ZA_FROM"], "task")
        XCTAssertEqual(env["ZA_FROM_TASK"], "2")
        XCTAssertEqual(env["ZA_MODEL"], "opus")
        XCTAssertNil(env["ZA_NEW"])

        // 利用者の依頼と同じ形の新しいタスク: 送り手は残さない・新しい会話
        let fresh = LaunchRequest(key: "demo-t3", workdir: "/w", rules: [], request: "作業", model: "sonnet", newSession: true)
        _ = LaunchDispatch.handle(fresh, config: config, runner: "/x/runner.sh", inbox: inbox, busy: { _ in false }, launch: { jobs.append($0) })
        let env2 = jobs[1].environment(base: ["ZA_FROM": "task", "ZA_FROM_TASK": "9"])
        XCTAssertNil(env2["ZA_FROM"], "送り手の無い依頼に前の値を持ち込まない")
        XCTAssertNil(env2["ZA_FROM_TASK"])
        XCTAssertEqual(env2["ZA_NEW"], "1")
        XCTAssertEqual(env2["ZA_MODEL"], "sonnet")

        // 走っている → 受け箱へ（起こさない）
        XCTAssertEqual(LaunchDispatch.handle(report, config: config, runner: "/x/runner.sh", inbox: inbox,
                                             busy: { $0 == "demo" }, launch: { jobs.append($0) }), .inbox)
        XCTAssertEqual(jobs.count, 2)
        let f = try XCTUnwrap(inbox.pendingFiles("demo").first)
        XCTAssertEqual(Inbox.fromTask(f.lastPathComponent), 2)
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), "タスク #2（x）が終わりました。")

        // 起こせなかった
        struct Boom: Error {}
        if case .failed = LaunchDispatch.handle(report, config: config, runner: "/x", inbox: inbox, busy: { _ in false },
                                                launch: { _ in throw Boom() }) {} else { XCTFail("起こせなければ failed") }
    }

    func testInboxSenderInName() throws {
        let inbox = Inbox(stateDir: J.tempDir())
        let u1 = try inbox.add("k", text: "利用者の依頼")
        let u2 = try inbox.add("k", text: "知らせ", fromTask: 12)
        XCTAssertNil(Inbox.fromTask(u1.lastPathComponent))
        XCTAssertEqual(Inbox.fromTask(u2.lastPathComponent), 12)
        XCTAssertEqual(inbox.pendingCount("k"), 1)
        XCTAssertEqual(inbox.pendingFiles("k").count, 2)
        let got = try XCTUnwrap(inbox.take(u2))
        XCTAssertEqual(got.text, "知らせ")
        XCTAssertEqual(got.fromTask, 12)
        XCTAssertNil(inbox.take(u2), "取れるのは1度だけ")
        XCTAssertEqual(inbox.pendingFiles("k"), [u1])
    }

    // MARK: 会話での扱い（from: task）

    func testTaskNoticeInTranscript() {
        let fromTaskReq = J.json(["type": "za-request", "key": "k", "sid": "s", "at": "2026-12-05T02:05:00Z",
                                  "text": "タスク #1（x）が終わりました。報告:\n済み", "from": "task", "task": 1])
        let fromTaskInject = J.json(["type": "za-inject", "key": "k", "at": "2026-12-05T02:06:00Z",
                                     "text": "タスク #2（y）が終わりました。", "from": "task", "task": 2, "id": "i1"])
        let t = J.parse([J.req("2026-12-05T02:00:00Z", "直して"), J.result("頼みました"), J.exit("2026-12-05T02:01:00Z"),
                         fromTaskReq, J.text("2026-12-05T02:05:10Z", "受け取りましたわ"), fromTaskInject,
                         J.inject("2026-12-05T02:06:30Z", "利用者の途中の依頼")])
        let kinds = t.items.compactMap { item -> String? in
            switch item {
            case .request(_, _, let inj, _): return inj ? "req+" : "req"
            case .taskNotice(let n, _, _, let inj): return "task\(n ?? 0)" + (inj ? "+" : "")
            default: return nil
            }
        }
        XCTAssertEqual(kinds, ["req", "task1", "task2+", "req+"])
        XCTAssertEqual(t.turn, 2, "タスクからの起こしも1件の依頼として数える（状態の決まりはそのまま）")
        XCTAssertEqual(t.lastRequestAt, J.t("2026-12-05T02:05:00Z"))
        XCTAssertEqual(t.injectedCount, 1, "タスクの知らせは送信の仮の吹き出しを消す合図にしない")
        XCTAssertTrue(StateRules.state(of: t, pidAlive: true).isRunning)
    }

    /// 本物の runner・フック: 起こすときの送り手が za-request に、受け箱の -task<番号>- が za-inject に残る
    func testRunnerKeepsSenderThroughRequestAndInbox() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "lead",
                                     workdir: work.path, rules: [], request: "タスク #4（x）が終わりました。", config: config,
                                     newSession: true)
        job.fromTask = 4
        unsetenv("FAKE_NO_HOOKS")
        setenv("FAKE_CLAUDE_DELAY", "0.3", 1)
        setenv("FAKE_SLEEP", "1.5", 1)
        defer { unsetenv("FAKE_SLEEP") }
        try RunnerLauncher.launch(job)
        let log = state.appendingPathComponent("lead.jsonl")
        XCTAssertTrue(wait(5) { FileManager.default.fileExists(atPath: log.path) })
        try Inbox(stateDir: state).add("lead", text: "タスク #5（y）が終わりました。", fromTask: 5)

        var t = Transcript()
        let tail = JsonlTail(url: log)
        XCTAssertTrue(wait(20) {
            for l in tail.poll().lines { t.ingest(line: l) }
            return !PidFile.isAlive(stateDir: state, key: "lead") && t.lastExitSeq != nil
        }, "runner が終わらない")
        let notices = t.items.compactMap { item -> String? in
            if case .taskNotice(let n, _, _, let inj) = item { return "\(n ?? 0)" + (inj ? "+" : "") } else { return nil }
        }
        XCTAssertEqual(notices, ["4", "5+"])
        XCTAssertFalse(t.items.contains { if case .request = $0 { return true } else { return false } })
        let full = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(full.contains("タスク #5 から知らせが届きました"), "claude にはタスクからの知らせとして渡す")
    }

    /// 終わった後に受け箱に残った知らせ（フックが拾い損ねた分）も、runner の回し直しで from: task のまま入る
    func testRunnerLeftoverKeepsSender() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        let job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "lead2",
                                     workdir: work.path, rules: [], request: "最初の依頼", config: config, newSession: true)
        setenv("FAKE_CLAUDE_DELAY", "0.2", 1)
        unsetenv("FAKE_SLEEP")
        setenv("FAKE_NO_HOOKS", "1", 1)
        defer { unsetenv("FAKE_NO_HOOKS") }
        try RunnerLauncher.launch(job)
        XCTAssertTrue(wait(5) { PidFile.isAlive(stateDir: state, key: "lead2") })
        let inbox = Inbox(stateDir: state)
        try inbox.add("lead2", text: "タスク #7（z）が終わりました。", fromTask: 7)
        Thread.sleep(forTimeInterval: 0.01)   // 受け箱の名前はミリ秒の時刻順。同じミリ秒だと順が名前の残りで決まる
        try inbox.add("lead2", text: "利用者の追加の依頼")
        XCTAssertTrue(wait(20) { !FileManager.default.fileExists(atPath: state.appendingPathComponent("lead2.pid").path) })
        let t = J.parse([try String(contentsOf: state.appendingPathComponent("lead2.jsonl"), encoding: .utf8)])
        let kinds = t.items.compactMap { item -> String? in
            switch item {
            case .request(let text, _, let inj, _): return (inj ? "req+" : "req") + ":" + (text ?? "")
            case .taskNotice(let n, _, _, let inj): return "task\(n ?? 0)" + (inj ? "+" : "")
            default: return nil
            }
        }
        XCTAssertEqual(kinds, ["req:最初の依頼", "task7", "req+:利用者の追加の依頼"])
        XCTAssertEqual(t.turn, 2)
    }

    // MARK: 補助

    struct Env { let config: URL; let state: URL; let work: URL }

    private func makeEnv() throws -> Env {
        let tmp = J.tempDir()
        let config = tmp.appendingPathComponent("config"), state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        for d in [config, state, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try """
        {"vaultRoot": "\(work.path)", "rulesDir": "\(tmp.path)", "stateDir": "\(state.path)", "claudePath": "/usr/bin/false"}
        """.write(to: config.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try """
        [{"id": "demo", "name": "擬似", "workdir": "\(work.path)", "rules": []}]
        """.write(to: config.appendingPathComponent("tanto.json"), atomically: true, encoding: .utf8)
        return Env(config: config, state: state, work: work)
    }

    private func zaTask(_ env: Env, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [repo.appendingPathComponent("scripts/za-task").path] + args
        var e = ProcessInfo.processInfo.environment
        e["ZA_CONFIG_DIR"] = env.config.path
        e["ZA_TASK_NO_WATCH"] = "1"
        p.environment = e
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    private func wait(_ seconds: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return cond()
    }
}
