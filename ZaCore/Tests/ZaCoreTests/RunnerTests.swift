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

    private func wait(_ seconds: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return cond()
    }
}
