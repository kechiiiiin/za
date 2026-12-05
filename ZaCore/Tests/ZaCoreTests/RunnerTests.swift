import XCTest
@testable import ZaCore

/// 擬似の claude（scripts/fake-claude.sh）で runner.sh を切り離して起こし、
/// 起こした側（＝座）が居なくなっても走り続け、追いかけて読む側が入れ替わっても result で状態が変わることを確かめる。
/// 本物の claude は起こさない。
final class RunnerTests: XCTestCase {
    var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    func testDetachedRunnerSurvivesAndTailerResumes() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let rule = tmp.appendingPathComponent("common.md")
        try "# 決まり".write(to: rule, atomically: true, encoding: .utf8)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "demo",
                                     workdir: work.path, rules: [rule.path], request: "擬似の依頼です", config: config)
        setenv("FAKE_CLAUDE_DELAY", "1", 1)   // 擬似の claude を早回し（runner の環境に引き継がれる）
        job.newSession = true
        try RunnerLauncher.launch(job)

        let log = state.appendingPathComponent("demo.jsonl")
        // 1人目の読み手: 走っているのを見る
        var pid: pid_t?
        XCTAssertTrue(wait(5) {
            pid = PidFile.pid(stateDir: state, key: "demo")
            return PidFile.isAlive(stateDir: state, key: "demo") && FileManager.default.fileExists(atPath: log.path)
        })
        var t1 = Transcript()
        let tail1 = JsonlTail(url: log)
        XCTAssertTrue(wait(5) {
            for l in tail1.poll().lines { t1.ingest(line: l) }
            return t1.turn == 1
        })
        XCTAssertTrue(StateRules.state(of: t1, pidAlive: PidFile.isAlive(stateDir: state, key: "demo")).isRunning)
        // 読み手が居なくなる（座を終了したつもり）。runner はまだ居る
        XCTAssertNotNil(pid)

        // 2人目の読み手が最初から読み直し、result で状態が変わるのを待つ
        var t2 = Transcript()
        let tail2 = JsonlTail(url: log)
        XCTAssertTrue(wait(15) {
            for l in tail2.poll().lines { t2.ingest(line: l) }
            return StateRules.state(of: t2, pidAlive: PidFile.isAlive(stateDir: state, key: "demo")) == .done("擬似 0.0.1", at: t2.lastResultAt)
                && t2.lastExitSeq != nil
        })
        XCTAssertNotNil(t2.lastExitSeq)
        XCTAssertTrue(wait(3) { !FileManager.default.fileExists(atPath: state.appendingPathComponent("demo.pid").path) },
                      "runner は終わるときに pid ファイルを消す")
        XCTAssertEqual(t2.items.first(where: { if case .request = $0 { return true } else { return false } }),
                       .request(text: "擬似の依頼です", at: t2.lastRequestAt))
        XCTAssertEqual(WorkerRow.rows(t2, now: Date(), pidAlive: false).map(\.phase), [.finished])
        // 会話 id が控えられ、次は --resume になる
        let sid = try String(contentsOf: state.appendingPathComponent("demo.sid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(t2.sessionID, sid)
    }

    /// 走っている最中に受け箱（<キー>.inbox/）へ2件目を置くと、フックが拾って jsonl に za-inject を足し、
    /// 最後まで（result）走って za-exit は1回だけになる（順番待ちで止めない・走り続ける）
    func testInboxItemDuringRunBecomesZaInjectAndRunFinishesOnce() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "inbox1",
                                     workdir: work.path, rules: [], request: "最初の依頼", config: config)
        unsetenv("FAKE_NO_HOOKS")
        setenv("FAKE_CLAUDE_DELAY", "0.3", 1)
        setenv("FAKE_SLEEP", "1.5", 1)   // PostToolUse を呼ぶ前に少し待つ（受け箱に置く時間を作る）
        defer { unsetenv("FAKE_SLEEP") }
        job.newSession = true
        try RunnerLauncher.launch(job)

        let log = state.appendingPathComponent("inbox1.jsonl")
        XCTAssertTrue(wait(5) { FileManager.default.fileExists(atPath: log.path) })

        // 走っている間に受け箱へ2件目を置く（AppModel.send() が busy なときに書くのと同じ形）
        let inbox = Inbox(stateDir: state)
        try inbox.add("inbox1", text: "途中で届いた依頼です")

        var t = Transcript()
        let tail = JsonlTail(url: log)
        XCTAssertTrue(wait(15) {
            for l in tail.poll().lines { t.ingest(line: l) }
            return t.injectedCount == 1
        }, "za-inject が現れない")
        XCTAssertTrue(t.items.contains { if case .request(let text, _, let injected, _) = $0 { return injected && text?.contains("途中で届いた依頼です") == true } else { return false } })

        XCTAssertTrue(wait(15) {
            for l in tail.poll().lines { t.ingest(line: l) }
            return StateRules.state(of: t, pidAlive: PidFile.isAlive(stateDir: state, key: "inbox1")).code == "done"
        }, "最後まで走って done にならない")
        XCTAssertEqual(t.turn, 1, "受け箱からの差し込みは新しい依頼として数えない")
        XCTAssertTrue(wait(3) { !FileManager.default.fileExists(atPath: state.appendingPathComponent("inbox1.pid").path) })

        let full = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(full.components(separatedBy: "\"type\":\"za-exit\"").count - 1, 1, "za-exit は1回だけ")
    }

    /// stdin を閉じた後・claude が終わる前に受け箱へ届いた分（世話役もフックも拾えない）は、runner が
    /// まとめて新しい依頼にして --resume でもう一度回す（pid ファイルはその間ずっと持つ）
    func testLeftoverInboxAfterExitIsResumedByRunner() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let eof = tmp.appendingPathComponent("eof")
        let argsFile = tmp.appendingPathComponent("args.txt")
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "inbox2",
                                     workdir: work.path, rules: [], request: "最初の依頼", config: config)
        setenv("FAKE_CLAUDE_DELAY", "0.2", 1)
        unsetenv("FAKE_SLEEP")
        setenv("FAKE_EOF_FILE", eof.path, 1)
        setenv("FAKE_LINGER", "1.5", 1)
        setenv("FAKE_CLAUDE_ARGS_FILE", argsFile.path, 1)
        defer { unsetenv("FAKE_EOF_FILE"); unsetenv("FAKE_LINGER"); unsetenv("FAKE_CLAUDE_ARGS_FILE") }
        job.newSession = true
        try RunnerLauncher.launch(job)

        // stdin が閉じられた（偽 claude が印を置いた）ら、終わる前に受け箱へ置く
        XCTAssertTrue(wait(20) { FileManager.default.fileExists(atPath: eof.path) }, "stdin が閉じられない")
        try FileManager.default.removeItem(at: eof)
        try Inbox(stateDir: state).add("inbox2", text: "拾い損ねた依頼")

        let log = state.appendingPathComponent("inbox2.jsonl")
        XCTAssertTrue(wait(25) {
            !FileManager.default.fileExists(atPath: state.appendingPathComponent("inbox2.pid").path)
        }, "runner が終わらない")
        let full = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(full.components(separatedBy: "\"type\": \"za-request\"").count - 1, 2,
                      "拾い損ねた分は inbox-hook.sh --drain が新しい za-request として足す")
        XCTAssertEqual(full.components(separatedBy: "\"type\":\"za-exit\"").count - 1, 1, "za-exit は最後に1回だけ")
        XCTAssertEqual(full.components(separatedBy: "\"type\":\"result\"").count - 1, 2, "2回目も回る")
        XCTAssertTrue(full.contains("拾い損ねた依頼"))
        let args = try String(contentsOf: argsFile, encoding: .utf8)
        XCTAssertTrue(args.contains("--resume"), "2回目は --resume で起こす")
    }

    /// 指示役が裏の作業（run_in_background）を起こしてターンを終えた後、裏の作業が走っている間に受け箱へ置いた依頼は、
    /// 裏の作業の終わりを待たずに claude へ渡る（runner の世話役が stdin へ user 行として書く）。
    /// 裏の作業が終わり、手が空いて受け箱も空になってから stdin を閉じ、runner が終わって za-exit が書かれる
    func testInboxReachesLeadWhileBackgroundTaskRuns() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude-bg.py").path)
        let job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "bg1",
                                     workdir: work.path, rules: [], request: "裏で作業して", config: config, newSession: true)
        setenv("FAKE_BG_SECONDS", "6", 1)
        defer { unsetenv("FAKE_BG_SECONDS") }
        let started = Date()
        try RunnerLauncher.launch(job)

        let log = state.appendingPathComponent("bg1.jsonl")
        func objects() -> [[String: Any]] {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
            }
        }
        // 最初のターンが終わる（裏の作業は走っている）のを待ってから、受け箱に置く
        XCTAssertTrue(wait(5) { objects().contains { $0["type"] as? String == "result" } }, "最初の result が出ない")
        try Inbox(stateDir: state).add("bg1", text: "裏の作業中に届いた依頼", fromPhone: true)

        XCTAssertTrue(wait(20) { !FileManager.default.fileExists(atPath: state.appendingPathComponent("bg1.pid").path) },
                      "runner が終わらない")
        let objs = objects()
        let reqIdx = objs.firstIndex {
            $0["type"] as? String == "za-request" && $0["text"] as? String == "裏の作業中に届いた依頼"
        }
        let gotIdx = objs.firstIndex {
            $0["type"] as? String == "result" && $0["result"] as? String == "受け取り: 裏の作業中に届いた依頼"
        }
        let noticeIdx = objs.firstIndex { $0["subtype"] as? String == "task_notification" }
        let doneIdx = objs.firstIndex { $0["type"] as? String == "result" && $0["result"] as? String == "裏の作業が終わりました" }
        let r = try XCTUnwrap(reqIdx, "受け箱の依頼が za-request として書かれない")
        let g = try XCTUnwrap(gotIdx, "受け箱の依頼が claude に渡らない")
        let n = try XCTUnwrap(noticeIdx, "裏の作業の終わりの知らせが無い")
        let d = try XCTUnwrap(doneIdx, "裏の作業の後のターンが無い")
        XCTAssertLessThan(r, g)
        XCTAssertLessThan(g, n, "受け箱の依頼は裏の作業が終わる前に claude へ渡る")
        XCTAssertLessThan(n, d)
        XCTAssertEqual(objs[r]["from"] as? String, "iphone", "受け箱のファイル名の送り手が残る")
        XCTAssertEqual(objs.filter { $0["type"] as? String == "za-exit" }.count, 1, "za-exit は1回だけ")
        let last = try XCTUnwrap(objs.last)
        XCTAssertEqual(last["type"] as? String, "za-exit")
        XCTAssertEqual(last["code"] as? Int, 0)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 6, "裏の作業が終わるまで stdin を閉じない")
        XCTAssertEqual(objs.filter { $0["type"] as? String == "za-request" }.count, 2)
    }

    /// 座の「止める」: runner の pid に SIGTERM を送ると、claude（擬似）とその子をグループごと止め、
    /// jsonl に za-stopped → za-exit を書き、受け箱の残りで --resume し直さずに終わって pid ファイルを消す。
    /// タスクなら za-task finished で「依頼主が途中で止めました」と最後の作業者の文を指示役へ渡す（止まっている指示役 → 起こし依頼）
    func testSigtermStopsTaskAndNotifiesLeader() throws {
        let tmp = J.tempDir()
        let configDir = tmp.appendingPathComponent("config")
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        for d in [configDir, state, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try """
        {"vaultRoot": "\(work.path)", "rulesDir": "\(tmp.path)", "stateDir": "\(state.path)", "claudePath": "/usr/bin/false"}
        """.write(to: configDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try """
        [{"id": "demo", "name": "擬似", "workdir": "\(work.path)", "rules": []}]
        """.write(to: configDir.appendingPathComponent("tanto.json"), atomically: true, encoding: .utf8)
        let store = TaskStore(dir: configDir.appendingPathComponent("tasks"))
        let task = try store.create(tanto: "demo", title: "長い作業")
        XCTAssertEqual(task.key, "demo-t1")

        let pids = tmp.appendingPathComponent("pids.txt")
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: task.key,
                                     workdir: work.path, rules: [], request: "長い作業をして", config: config)
        job.newSession = true
        job.model = "sonnet"
        setenv("ZA_CONFIG_DIR", configDir.path, 1)
        setenv("FAKE_CLAUDE_DELAY", "4", 1)     // 1歩が長い（止める前に終わらない）
        setenv("FAKE_PID_FILE", pids.path, 1)
        unsetenv("FAKE_SLEEP")
        defer { unsetenv("ZA_CONFIG_DIR"); unsetenv("FAKE_PID_FILE"); unsetenv("FAKE_CLAUDE_DELAY") }
        try RunnerLauncher.launch(job)

        let log = state.appendingPathComponent("demo-t1.jsonl")
        // 最初の文（「引き継ぎを読みましたわ…」）が出て、偽 claude が子を起こすまで待つ
        XCTAssertTrue(wait(15) {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains("引き継ぎを読みましたわ")
                && FileManager.default.fileExists(atPath: pids.path)
        }, "擬似の claude が動き出さない")
        let pidText = try String(contentsOf: pids, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        XCTAssertEqual(pidText.count, 2)
        let runnerPid = try XCTUnwrap(PidFile.pid(stateDir: state, key: "demo-t1"))
        // 受け箱にも1件置いておく（止めた後に --resume で回し直さないことを見る）
        try Inbox(stateDir: state).add("demo-t1", text: "止める直前に送った依頼")

        let stopAt = Date()
        XCTAssertEqual(kill(runnerPid, SIGTERM), 0)

        XCTAssertTrue(wait(12) { !FileManager.default.fileExists(atPath: state.appendingPathComponent("demo-t1.pid").path) },
                      "止めた後 runner が pid ファイルを消して終わらない")
        XCTAssertLessThan(Date().timeIntervalSince(stopAt), 9, "すぐ止まる（擬似の claude の残りの歩みを待たない）")
        for p in pidText {
            XCTAssertTrue(wait(3) { kill(p, 0) != 0 }, "claude（擬似）とその子 \(p) が残っている")
        }

        let objs = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let types = objs.compactMap { $0["type"] as? String }
        XCTAssertEqual(Array(types.suffix(2)), ["za-stopped", "za-exit"])
        let stopped = try XCTUnwrap(objs.first { $0["type"] as? String == "za-stopped" })
        XCTAssertEqual(stopped["key"] as? String, "demo-t1")
        XCTAssertEqual(stopped["by"] as? String, "user")
        XCTAssertNotNil((stopped["at"] as? String).flatMap(ZaTime.parse))
        XCTAssertEqual(objs.last?["code"] as? Int, 143)
        XCTAssertFalse(types.contains("result"), "最後まで走らない")
        XCTAssertEqual(types.filter { $0 == "za-request" }.count, 1, "受け箱の残りで回し直さない")
        XCTAssertTrue(Inbox(stateDir: state).pendingFiles("demo-t1").isEmpty, "受け箱の残りは除ける（座が起こし直さない）")

        let t = Transcript.parse((try? String(contentsOf: log, encoding: .utf8)) ?? "")
        XCTAssertEqual(TaskRules.phase(of: t, pidAlive: false, created: task.created).code, "stopped")
        XCTAssertTrue(t.items.contains { if case .stopped = $0 { return true } else { return false } })

        // 指示役（demo）は走っていない → 座への起こし依頼（from: task）に「止めました」と最後の作業者の文
        let launches = LaunchRequestStore(dir: configDir.appendingPathComponent("launch"))
        XCTAssertTrue(wait(5) { !launches.pending().isEmpty }, "指示役への知らせが無い")
        let r = try XCTUnwrap(launches.pending().first?.request)
        XCTAssertEqual(r.key, "demo")
        XCTAssertEqual(r.from, "task")
        XCTAssertEqual(r.task, 1)
        XCTAssertTrue(r.request.hasPrefix("タスク #1（長い作業）は依頼主が途中で止めました。"), r.request)
        XCTAssertTrue(r.request.contains("引き継ぎを読みましたわ"), "最後の作業者の文を添える: \(r.request)")
    }

    /// config.chrome が true のときだけ claude に渡る引数に --chrome が入る
    func testChromeFlagReachesClaudeOnlyWhenConfigured() throws {
        try assertChromeArg(chrome: true, expectPresent: true)
        try assertChromeArg(chrome: nil, expectPresent: false)
        try assertChromeArg(chrome: false, expectPresent: false)
    }

    private func assertChromeArg(chrome: Bool?, expectPresent: Bool) throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let argsFile = tmp.appendingPathComponent("args.txt")
        var config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        config.chrome = chrome
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "chrome1",
                                     workdir: work.path, rules: [], request: "擬似の依頼", config: config)
        job.newSession = true
        setenv("FAKE_CLAUDE_DELAY", "0.1", 1)
        setenv("FAKE_CLAUDE_ARGS_FILE", argsFile.path, 1)
        defer { unsetenv("FAKE_CLAUDE_ARGS_FILE") }
        try RunnerLauncher.launch(job)

        XCTAssertTrue(wait(5) { FileManager.default.fileExists(atPath: argsFile.path) }, "fake-claude が引数を書き出さない")
        let args = try String(contentsOf: argsFile, encoding: .utf8)
        XCTAssertEqual(args.contains("--chrome"), expectPresent, "chrome=\(String(describing: chrome))")
        XCTAssertTrue(wait(10) { !PidFile.isAlive(stateDir: state, key: "chrome1") })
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
