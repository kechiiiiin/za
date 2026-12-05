import XCTest
@testable import ZaCore

/// 中継（iPhone）との行き来。本物の中継・本物の ~/.config/za には触らない（擬似の中継と一時ディレクトリだけ）
final class RelayTests: XCTestCase {
    var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: relay.json

    func testRelaySettingsOnlyWhenPresentAndUsable() throws {
        let store = ConfigStore(dir: J.tempDir())
        XCTAssertNil(store.loadRelay(), "relay.json が無ければ中継と行き来しない")
        try #"{"url": "http://example.test", "macToken": "x"}"#.write(to: store.relayURL, atomically: true, encoding: .utf8)
        XCTAssertNil(store.loadRelay(), "https でなければ使わない")
        try #"{"url": "https://example.test", "macToken": "  "}"#.write(to: store.relayURL, atomically: true, encoding: .utf8)
        XCTAssertNil(store.loadRelay(), "合言葉が空なら使わない")
        try #"{"url": "https://example.test", "#.write(to: store.relayURL, atomically: true, encoding: .utf8)
        XCTAssertNil(store.loadRelay(), "壊れていれば使わない")
        try #"{"url": "https://example.test", "macToken": "t", "phoneToken": "p"}"#.write(to: store.relayURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.loadRelay(), RelaySettings(url: "https://example.test", macToken: "t"))
    }

    // MARK: 写すもの

    func testMirrorItemsFoldToolsAndDropWorkers() {
        let t = J.parse([
            J.req("2026-12-05T02:00:00Z", "写真の読み込み中が真っ白で不安。何か出して\n\n添付: /tmp/a.png"),
            J.text("2026-12-05T02:00:05Z", "引き継ぎを読みましたわ。"),
            J.toolUse("2026-12-05T02:00:06Z", id: "tu1", name: "Read", input: ["file_path": "/x/a.md"]),
            J.toolResult("2026-12-05T02:00:07Z", "tu1", "ok"),
            J.toolUse("2026-12-05T02:00:08Z", id: "tu2", name: "Bash", input: ["command": "make"]),
            J.toolResult("2026-12-05T02:00:09Z", "tu2", "ng", isError: true),
            J.agents("2026-12-05T02:00:10Z", [("w1", "直す")]),
            J.toolResult("2026-12-05T02:00:20Z", "w1", "済み"),
            J.json(["type": "za-inject", "key": "k", "at": "2026-12-05T02:00:21Z", "text": "タスク #3 終わり", "from": "task", "task": 3]),
            J.text("2026-12-05T02:00:30Z", "PNG で確かめましたわ。\n【確認待ち】灰色と白、どちらにしますか"),
            J.result("PNG で確かめましたわ。\n【確認待ち】灰色と白、どちらにしますか"),
            J.json(["type": "za-request", "key": "k", "at": "2026-12-05T02:05:00Z", "text": "灰色でいい、出して", "from": "iphone"]),
        ])
        let items = RelayMirror.items(t, now: J.t("2026-12-05T02:06:00Z"), pidAlive: true)
        XCTAssertEqual(items.map(\.k), ["sep", "me", "her", "tools", "notice", "her", "me"], "作業者の行は出さない")
        XCTAssertEqual(items[1].text, "写真の読み込み中が真っ白で不安。何か出して")
        XCTAssertEqual(items[1].attachments, 1, "添付はパスを出さず件数だけ")
        XCTAssertNil(items[1].phone)
        XCTAssertEqual(items[3].count, 2)
        XCTAssertEqual(items[3].failed, 1)
        XCTAssertNil(items[3].running)
        XCTAssertEqual(items[4].number, 3)
        XCTAssertEqual(items[4].injected, true)
        XCTAssertTrue(items[5].text!.hasSuffix("【確認待ち】灰色と白、どちらにしますか"), "返事は全文")
        XCTAssertEqual(items[6].phone, true, "iPhone から届いた依頼には印")
        XCTAssertEqual(RelayMirror.preview(t), "【確認待ち】灰色と白、どちらにしますか")

        let tanto = Tanto(id: "kakera-cho", name: "かけら帳", workdir: "/w", rules: [])
        let st = StateRules.state(of: t, pidAlive: true, now: J.t("2026-12-05T02:06:00Z"))
        let row = RelayMirror.tanto(tanto, state: st, runningTasks: 2, transcript: t)
        XCTAssertEqual(row, RelayTanto(id: "kakera-cho", name: "かけら帳", status: "running", statusAt: "2026-12-05T02:05:00Z",
                                       preview: "【確認待ち】灰色と白、どちらにしますか", tasks: 2))
    }

    func testMirrorRunningToolAndLimit() {
        var lines = [J.req("2026-12-05T02:00:00Z", "やって")]
        for i in 0..<10 { lines.append(J.text("2026-12-05T02:00:0\(i)Z", "文 \(i)")) }
        lines.append(J.toolUse("2026-12-05T02:00:20Z", id: "tu9", name: "Bash", input: ["command": "make"]))
        let items = RelayMirror.items(J.parse(lines), now: J.t("2026-12-05T02:01:00Z"), pidAlive: true, limit: 4)
        XCTAssertEqual(items.count, 4, "直近の分だけ")
        XCTAssertEqual(items.last?.k, "tools")
        XCTAssertEqual(items.last?.running, true, "走っている道具は running")
    }

    // MARK: 行き来（擬似の中継）

    /// 依頼を受け取る → 同じ会話の経路（LaunchDispatch: 走っていれば受け箱・止まっていれば起こす）に渡す → delivered
    @MainActor
    func testReceiveRequestDeliverThroughSamePathAndMarkDelivered() async throws {
        let tmp = J.tempDir()
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: tmp.appendingPathComponent("state").path,
                              claudePath: "/usr/bin/false")
        let inbox = Inbox(stateDir: config.stateURL)
        let relay = FakeRelay()
        relay.requests = [RelayRequest(id: "r1", tantoID: "busy", text: "走っている担当へ"),
                          RelayRequest(id: "r2", tantoID: "idle", text: "止まっている担当へ"),
                          RelayRequest(id: "r3", tantoID: "ghost", text: "知らない担当")]
        let handled = tmp.appendingPathComponent("relay-handled.json")
        let sync = RelaySync(transport: relay, handledURL: handled)
        var launched: [RunnerLauncher.Job] = []
        let deliver: (RelayRequest) -> Bool = { r in
            guard r.tantoID != "ghost" else { return false }
            let req = LaunchRequest(key: r.tantoID, workdir: "/w", rules: [], request: r.text, from: "iphone")
            let out = LaunchDispatch.handle(req, config: config, runner: "/r/runner.sh", inbox: inbox,
                                            busy: { $0 == "busy" }, launch: { launched.append($0) })
            return out == .launched || out == .inbox
        }
        let ok = await sync.run(now: J.t("2026-12-05T02:00:00Z"), snapshot: { RelaySync.Snapshot(tantos: [], convs: [:]) },
                                deliver: deliver)
        XCTAssertTrue(ok)

        // 走っている担当: 受け箱へ（送り手 iphone の印つき）
        let files = inbox.pendingFiles("busy")
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(Inbox.fromPhone(files[0].lastPathComponent))
        XCTAssertNil(Inbox.fromTask(files[0].lastPathComponent))
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), "走っている担当へ")
        // 止まっている担当: 同じ会話の続きで起こす（新しい会話は作らない）・runner に from=iphone
        XCTAssertEqual(launched.count, 1)
        XCTAssertEqual(launched[0].key, "idle")
        XCTAssertFalse(launched[0].newSession)
        XCTAssertEqual(launched[0].environment(base: [:])["ZA_FROM"], "iphone")
        XCTAssertNil(launched[0].environment(base: [:])["ZA_NEW"])
        // 渡せた分だけ delivered。知らない担当は返さない（中継が後でもう一度出す）
        XCTAssertEqual(relay.delivered, ["r1", "r2"])
        XCTAssertEqual(JSONIO.read([String].self, from: handled), ["r1", "r2"])

        // 中継が同じ依頼をもう一度出しても（delivered が届かなかったとき）二度は渡さず、delivered だけ返す
        relay.requests = [RelayRequest(id: "r2", tantoID: "idle", text: "止まっている担当へ")]
        let sync2 = RelaySync(transport: relay, handledURL: handled)   // 座を開き直しても覚えている
        await sync2.run(now: J.t("2026-12-05T02:03:00Z"), snapshot: { RelaySync.Snapshot(tantos: [], convs: [:]) }, deliver: deliver)
        XCTAssertEqual(launched.count, 1)
        XCTAssertEqual(relay.delivered, ["r1", "r2", "r2"])
    }

    /// 写真つきの依頼: 写真を取ってきて Mac で貼った画像と同じ置き場に保存し、本文に `添付: <パス>` を積んで渡す。
    /// 写真を取れなければ渡さず delivered も返さない（次の回にやり直す）
    @MainActor
    func testPhotoAttachmentsAreSavedAndAppendedBeforeDelivering() async throws {
        let tmp = J.tempDir()
        let dir = tmp.appendingPathComponent("state/attachments")
        let relay = FakeRelay()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9])
        relay.blobs = ["a1": jpeg, "a2": png]
        relay.requests = [RelayRequest(id: "r1", tantoID: "k", text: "この画面を見て", attachments: ["a1", "a2"]),
                          RelayRequest(id: "r2", tantoID: "k", text: "", attachments: ["a1"]),
                          RelayRequest(id: "r3", tantoID: "k", text: "写真が取れない", attachments: ["gone"])]
        let sync = RelaySync(transport: relay, handledURL: tmp.appendingPathComponent("relay-handled.json"), attachmentsDir: dir)
        var got: [RelayRequest] = []
        let ok = await sync.run(now: J.t("2026-12-05T02:00:00Z"), snapshot: { .init(tantos: [], convs: [:]) },
                                deliver: { got.append($0); return true })
        XCTAssertTrue(ok, "写真を取れない依頼があっても、ほかは進める")
        XCTAssertEqual(got.map(\.id), ["r1", "r2"])
        XCTAssertEqual(relay.delivered, ["r1", "r2"], "写真を取れなかった r3 は delivered にしない")

        let (body, paths) = MessageAttachments.split(got[0].text)
        XCTAssertEqual(body, "この画面を見て")
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(got[0].text.hasPrefix("この画面を見て\n\n添付: \(dir.path)/"), "AppModel.send() と同じ形")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths[0])), jpeg)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths[1])), png)
        XCTAssertTrue(paths[0].hasSuffix(".jpg"))
        XCTAssertTrue(paths[1].hasSuffix(".png"))
        let name = URL(fileURLWithPath: paths[0]).deletingPathExtension().lastPathComponent
        XCTAssertNotNil(UUID(uuidString: name), "名付けは Mac で貼った画像と同じ uuid")
        XCTAssertEqual(name, name.lowercased())
        // 写真だけの依頼は本文が `添付:` の行だけ
        XCTAssertTrue(got[1].text.hasPrefix("添付: \(dir.path)/"))
        XCTAssertEqual(MessageAttachments.split(got[1].text).body, "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 3, "取れなかった分は残さない")

        // 中継が r3 を出し直し、写真が取れるようになったら渡す
        relay.blobs["gone"] = jpeg
        relay.requests = [RelayRequest(id: "r3", tantoID: "k", text: "写真が取れない", attachments: ["gone"])]
        await sync.run(now: J.t("2026-12-05T02:02:30Z"), snapshot: { .init(tantos: [], convs: [:]) },
                       deliver: { got.append($0); return true })
        XCTAssertEqual(got.map(\.id), ["r1", "r2", "r3"])
        XCTAssertEqual(relay.delivered, ["r1", "r2", "r3"])

        // 会話に渡せなかったら保存した写真も消す（次の回に取り直す）
        relay.requests = [RelayRequest(id: "r4", tantoID: "k", text: "x", attachments: ["a1"])]
        await sync.run(now: J.t("2026-12-05T02:05:00Z"), snapshot: { .init(tantos: [], convs: [:]) }, deliver: { _ in false })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 4)
        XCTAssertEqual(relay.delivered.last, "r3")
    }

    func testComposeAndExtension() {
        XCTAssertEqual(MessageAttachments.compose("  直して \n", paths: ["/a.jpg", "/b.png"]), "直して\n\n添付: /a.jpg\n添付: /b.png")
        XCTAssertEqual(MessageAttachments.compose("", paths: ["/a.jpg"]), "添付: /a.jpg")
        XCTAssertEqual(MessageAttachments.compose("そのまま", paths: []), "そのまま")
        XCTAssertEqual(MessageAttachments.fileExtension(for: Data([0xFF, 0xD8, 0xFF])), "jpg")
        XCTAssertEqual(MessageAttachments.fileExtension(for: Data([0x89, 0x50, 0x4E, 0x47])), "png")
        XCTAssertEqual(MessageAttachments.fileExtension(for: Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))), "heic")
    }

    /// 状態と会話は変わったときだけ写す（担当ごと）
    @MainActor
    func testMirrorStateAndConvOnlyWhenChanged() async throws {
        let relay = FakeRelay()
        let sync = RelaySync(transport: relay, handledURL: nil)
        let a = RelayTanto(id: "a", name: "甲", status: "idle", statusAt: nil, preview: "", tasks: 0)
        let b = RelayTanto(id: "b", name: "乙", status: "running", statusAt: "2026-12-05T02:00:00Z", preview: "やっています", tasks: 0)
        var snap = RelaySync.Snapshot(tantos: [a, b], convs: ["a": [RelayItem(k: "me", text: "x")], "b": []])
        let t0 = J.t("2026-12-05T02:00:00Z")
        await sync.run(now: t0, snapshot: { snap }, deliver: { _ in true })
        XCTAssertEqual(relay.puts.map(\.path), ["/mac/state", "/mac/conv/a", "/mac/conv/b"])
        XCTAssertEqual(relay.state.map(\.id), ["a", "b"])
        XCTAssertEqual(relay.convs["a"], [RelayItem(k: "me", text: "x")])

        relay.puts = []
        await sync.run(now: t0.addingTimeInterval(3), snapshot: { snap }, deliver: { _ in true })
        XCTAssertEqual(relay.puts.map(\.path), [], "変わっていなければ写さない")

        snap.convs["b"] = [RelayItem(k: "her", text: "済みましたわ")]
        await sync.run(now: t0.addingTimeInterval(6), snapshot: { snap }, deliver: { _ in true })
        XCTAssertEqual(relay.puts.map(\.path), ["/mac/conv/b"], "表示中でなくても会話が変わった担当だけ写す")

        relay.puts = []
        snap.tantos[0].status = "waiting"
        await sync.run(now: t0.addingTimeInterval(9), snapshot: { snap }, deliver: { _ in true })
        XCTAssertEqual(relay.puts.map(\.path), ["/mac/state"])
        XCTAssertEqual(relay.state.first?.status, "waiting")

        relay.puts = []
        await sync.run(now: t0.addingTimeInterval(RelaySync.fullResend + 1), snapshot: { snap }, deliver: { _ in true })
        XCTAssertEqual(relay.puts.count, 3, "しばらくごとに全部写し直す")
    }

    /// 通信に失敗しても例外を外に出さず、間隔を空けてやり直す
    @MainActor
    func testFailureBacksOff() async {
        let relay = FakeRelay()
        relay.failWith = 503
        let sync = RelaySync(transport: relay, handledURL: nil)
        let t0 = J.t("2026-12-05T02:00:00Z")
        let ok = await sync.run(now: t0, snapshot: { RelaySync.Snapshot(tantos: [], convs: [:]) }, deliver: { _ in true })
        XCTAssertFalse(ok)
        XCTAssertEqual(sync.failures, 1)
        XCTAssertFalse(sync.isDue(t0.addingTimeInterval(3)))
        XCTAssertTrue(sync.isDue(t0.addingTimeInterval(6)))
        for i in 2...10 { await sync.run(now: t0.addingTimeInterval(Double(i) * 100), snapshot: { .init(tantos: [], convs: [:]) }, deliver: { _ in true }) }
        XCTAssertFalse(sync.isDue(t0.addingTimeInterval(1000 + 59)))
        XCTAssertTrue(sync.isDue(t0.addingTimeInterval(1000 + RelaySync.maxBackoff)), "最長でも1分ごと")
        relay.failWith = nil
        await sync.run(now: t0.addingTimeInterval(2000), snapshot: { .init(tantos: [], convs: [:]) }, deliver: { _ in true })
        XCTAssertEqual(sync.failures, 0)
        XCTAssertFalse((sync.lastError ?? "").contains("secret"))
    }

    // MARK: 本物の送受信（URLProtocol で受け止める・外へは出ない）

    func testHTTPTransportSendsBearerAndKeepsTokenOutOfErrors() async throws {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        StubProtocol.status = 401
        StubProtocol.seen = []
        let t = try XCTUnwrap(HTTPRelayTransport(settings: RelaySettings(url: "https://relay.example.test", macToken: "secret-mac"),
                                                 session: URLSession(configuration: c)))
        let (st, _) = try await t.send("POST", "/mac/requests/abc/delivered", body: Data("{}".utf8))
        XCTAssertEqual(st, 401)
        let r = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(r.url?.absoluteString, "https://relay.example.test/mac/requests/abc/delivered")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer secret-mac")
        XCTAssertFalse("\(RelayError.status(st))".contains("secret-mac"))
    }

    // MARK: runner が送り手 iphone を残す（擬似の claude）

    func testRunnerKeepsPhoneSenderThroughRequestAndInbox() throws {
        let tmp = J.tempDir()
        let state = tmp.appendingPathComponent("state")
        let work = tmp.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let config = ZaConfig(vaultRoot: tmp.path, rulesDir: tmp.path, stateDir: state.path,
                              claudePath: repo.appendingPathComponent("scripts/fake-claude.sh").path)
        var job = RunnerLauncher.Job(runner: repo.appendingPathComponent("scripts/runner.sh").path, key: "ph",
                                     workdir: work.path, rules: [], request: "iPhone からの依頼", config: config, newSession: true)
        job.fromPhone = true
        unsetenv("FAKE_NO_HOOKS")
        setenv("FAKE_CLAUDE_DELAY", "0.3", 1)
        setenv("FAKE_SLEEP", "1.5", 1)
        defer { unsetenv("FAKE_SLEEP") }
        try RunnerLauncher.launch(job)
        let log = state.appendingPathComponent("ph.jsonl")
        XCTAssertTrue(wait(5) { FileManager.default.fileExists(atPath: log.path) })
        try Inbox(stateDir: state).add("ph", text: "iPhone から途中で", fromPhone: true)
        Thread.sleep(forTimeInterval: 0.01)   // 受け箱の名前はミリ秒の時刻順。同じミリ秒だと順が名前の残りで決まる
        try Inbox(stateDir: state).add("ph", text: "Mac から途中で")

        var t = Transcript()
        let tail = JsonlTail(url: log)
        XCTAssertTrue(wait(20) {
            for l in tail.poll().lines { t.ingest(line: l) }
            return !PidFile.isAlive(stateDir: state, key: "ph") && t.lastExitSeq != nil
        }, "runner が終わらない")
        let kinds = t.items.compactMap { item -> String? in
            if case .request(let text, _, let inj, let phone) = item {
                return (phone ? "phone" : "mac") + (inj ? "+" : "") + ":" + (text ?? "")
            }
            return nil
        }
        XCTAssertEqual(kinds, ["phone:iPhone からの依頼", "phone+:iPhone から途中で", "mac+:Mac から途中で"])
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

/// 擬似の中継（relay/src/index.ts の口と同じ形で返す）
final class FakeRelay: RelayTransport {
    var requests: [RelayRequest] = []
    var delivered: [String] = []
    var state: [RelayTanto] = []
    var convs: [String: [RelayItem]] = [:]
    var puts: [(path: String, body: Data)] = []
    var failWith: Int?
    /// GET /mac/attachments/:id の中身（無い id は 404）
    var blobs: [String: Data] = [:]

    func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, data: Data) {
        if let failWith { return (failWith, Data()) }
        switch (method, path) {
        case ("GET", "/mac/requests"):
            struct L: Encodable { var requests: [RelayRequest] }
            let out = try JSONEncoder().encode(L(requests: requests))
            requests = []
            return (200, out)
        case ("PUT", "/mac/state"):
            struct S: Decodable { var tantos: [RelayTanto] }
            state = try JSONDecoder().decode(S.self, from: body ?? Data()).tantos
            puts.append((path, body ?? Data()))
            return (200, Data(#"{"ok":true}"#.utf8))
        default:
            if method == "PUT", path.hasPrefix("/mac/conv/") {
                struct C: Decodable { var items: [RelayItem] }
                convs[String(path.dropFirst("/mac/conv/".count))] = try JSONDecoder().decode(C.self, from: body ?? Data()).items
                puts.append((path, body ?? Data()))
                return (200, Data(#"{"ok":true}"#.utf8))
            }
            if method == "GET", path.hasPrefix("/mac/attachments/") {
                guard let d = blobs[String(path.dropFirst("/mac/attachments/".count))] else { return (404, Data()) }
                return (200, d)
            }
            if method == "POST", path.hasPrefix("/mac/requests/"), path.hasSuffix("/delivered") {
                delivered.append(String(path.dropFirst("/mac/requests/".count).dropLast("/delivered".count)))
                return (200, Data(#"{"ok":true}"#.utf8))
            }
            return (404, Data())
        }
    }
}

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubProtocol.seen.append(request)
        let r = HTTPURLResponse(url: request.url!, statusCode: StubProtocol.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
