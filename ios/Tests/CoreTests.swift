import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import ZaPhone

final class RulesTests: XCTestCase {
    let now = ISO.parse("2026-12-05T07:40:00Z")!

    func testSectionsByFolderLikeMac() {
        let list = [
            PhoneTanto(id: "a", name: "甲", status: "idle", folder: "畑"),
            PhoneTanto(id: "b", name: "乙", status: "waiting", folder: "畑"),
            PhoneTanto(id: "c", name: "丙", status: "idle", tasks: 1, folder: "台所"),
            PhoneTanto(id: "d", name: "丁", status: "running"),
            PhoneTanto(id: "e", name: "戊", status: "done", folder: " "),
        ]
        let s = TantoRules.sections(list)
        XCTAssertEqual(s.map(\.folder), ["畑", "台所", nil], "フォルダは届いた順・外は最後")
        XCTAssertEqual(s.map { $0.tantos.map(\.id) }, [["a", "b"], ["c"], ["d", "e"]], "中は Mac の順・空の名前は外")
        XCTAssertEqual(TantoRules.sections([list[3]]).map(\.folder), [nil], "フォルダが無ければ外だけ")
        XCTAssertEqual(TantoRules.sections([]), [])
    }

    func testCollapsedCounts() {
        let list = [
            PhoneTanto(id: "a", name: "甲", status: "waiting", tasks: 1),
            PhoneTanto(id: "b", name: "乙", status: "idle", tasks: 2),
            PhoneTanto(id: "c", name: "丙", status: "running"),
            PhoneTanto(id: "d", name: "丁", status: "done"),
        ]
        let c = TantoRules.counts(list)
        XCTAssertEqual(c.waiting, 1, "確認待ちはタスクが動いていても確認待ちに数える")
        XCTAssertEqual(c.running, 2)
        XCTAssertEqual(TantoRules.decodeFolds(TantoRules.encodeFolds(["畑", "台所"])), ["畑", "台所"])
        XCTAssertEqual(TantoRules.decodeFolds(""), [])
    }

    func testWireFolder() throws {
        let j = #"{"tantos":[{"id":"a","name":"甲","status":"idle","preview":"","tasks":0,"folder":"畑","status_at":null},"#
            + #"{"id":"b","name":"乙","status":"idle","preview":"","tasks":0,"folder":null}],"mac_seen":null,"now":"2026-12-05T07:40:00Z"}"#
        let s = try JSONDecoder().decode(PhoneState.self, from: Data(j.utf8))
        XCTAssertEqual(s.tantos.map(\.folder), ["畑", nil])
        let old = #"{"id":"c","name":"丙","status":"idle","preview":"","tasks":0}"#
        XCTAssertNil(try JSONDecoder().decode(PhoneTanto.self, from: Data(old.utf8)).folder, "folder の無い中継でも読める")
    }

    func testBadges() {
        func b(_ s: String, _ at: String? = nil, tasks: Int = 0) -> PhoneBadge {
            TantoRules.badge(PhoneTanto(id: "x", name: "x", status: s, statusAt: at, tasks: tasks), now: now)
        }
        XCTAssertEqual(b("waiting"), PhoneBadge("確認待ち", .wait))
        XCTAssertEqual(b("running", "2026-12-05T07:37:00Z"), PhoneBadge("動いている 3分", .run))
        XCTAssertEqual(b("done", "2026-12-05T07:20:00Z"), PhoneBadge("済み 20分前", .done))
        XCTAssertEqual(b("done", "2026-12-05T04:40:00Z"), PhoneBadge("済み 3時間前", .done))
        XCTAssertEqual(b("idle", tasks: 2), PhoneBadge("タスク 2", .run))
        XCTAssertEqual(b("idle"), PhoneBadge("待機", .idle))
        XCTAssertEqual(b("interrupted"), PhoneBadge("中断", .stop))
    }

    func testMacLink() {
        XCTAssertEqual(MacLink.of(macSeen: "2026-12-05T07:39:52Z", serverNow: "2026-12-05T07:40:00Z", elapsed: 0), .connected(seconds: 8))
        XCTAssertEqual(MacLink.of(macSeen: "2026-12-05T07:39:52Z", serverNow: "2026-12-05T07:40:00Z", elapsed: 3), .connected(seconds: 11),
                       "前に読んだ後に過ぎた秒も足す")
        XCTAssertEqual(MacLink.of(macSeen: "2026-12-05T07:39:00Z", serverNow: "2026-12-05T07:40:00Z", elapsed: 0), .closed)
        XCTAssertEqual(MacLink.of(macSeen: nil, serverNow: "2026-12-05T07:40:00Z", elapsed: 0), .closed, "一度も来ていない")
        XCTAssertEqual(MacLink.of(macSeen: nil, serverNow: nil, elapsed: 0), .unknown)
        XCTAssertEqual(MacLink.closed.text, "● Mac の座が閉じています。送った依頼は座を開いたときに届きます")
        XCTAssertEqual(MacLink.connected(seconds: 8).text, "● Mac とつながっています（8秒前）")
    }

    func testPendingBubbles() {
        let server = [
            PhoneRequest(id: "1", clientID: "c1", tantoID: "k", text: "灰色でいい、出して", createdAt: "2026-12-05T07:30:00Z",
                         pickedAt: "2026-12-05T07:30:03Z", deliveredAt: "2026-12-05T07:30:03Z"),
            PhoneRequest(id: "2", clientID: "c2", tantoID: "k", text: "あとで余白も", createdAt: "2026-12-05T07:35:00Z",
                         deliveredAt: "2026-12-05T07:35:02Z"),
            PhoneRequest(id: "3", clientID: "c3", tantoID: "k", text: "まだ届かない", createdAt: "2026-12-05T07:39:00Z"),
            PhoneRequest(id: "4", clientID: "c4", tantoID: "k", text: "昔の", createdAt: "2026-12-04T07:00:00Z",
                         deliveredAt: "2026-12-04T07:00:02Z"),
        ]
        let items = [PhoneItem(k: "me", text: "灰色でいい、出して", phone: true), PhoneItem(k: "me", text: "あとで余白も")]
        let local = [LocalSend(clientID: "c3", tantoID: "k", text: "まだ届かない", created: now),
                     LocalSend(clientID: "c5", tantoID: "k", text: "電波が無い", created: now, failed: true)]
        let b = PendingRules.bubbles(local: local, server: server, items: items, now: now)
        XCTAssertEqual(b.map(\.id), ["c2", "c3", "c5"],
                       "会話に iPhone からとして出たもの・古い届いたものは出さない。Mac から送った同じ本文とは混ぜない")
        XCTAssertEqual(b.map(\.caption), ["Mac に届きました", "送信中", "送れていません。つながったら送り直します"])
    }

    func testMarkerAndCaptions() {
        let m = ConvRules.marker("PNG で確かめましたわ。\n【確認待ち】灰色と白、どちらにしますか\n")
        XCTAssertEqual(m.body, "PNG で確かめましたわ。")
        XCTAssertEqual(m.marker, "【確認待ち】灰色と白、どちらにしますか")
        XCTAssertEqual(m.kind, .wait)
        XCTAssertNil(ConvRules.marker("ただの文").marker)
        XCTAssertEqual(ConvRules.marker("出しました。\n【済み】20261204.0912").kind, .done)
        XCTAssertEqual(ConvRules.caption(PhoneItem(k: "me", phone: true)), "Mac に届きました")
        XCTAssertNil(ConvRules.caption(PhoneItem(k: "me")))
        XCTAssertEqual(ConvRules.toolsText(PhoneItem(k: "tools", count: 3, failed: 1)), "▸ 道具 3件 · ✗ 1件")
        XCTAssertEqual(ConvRules.noticeTitle(PhoneItem(k: "notice", number: 3)), "⚑ タスク #3 からの知らせ")
    }

    func testWorkingLineAtTheEnd() {
        let w = PhoneItem(k: "working", text: "DaVinci を操作", at: "2026-12-05T07:38:50Z", running: true)
        XCTAssertEqual(ConvRules.working([PhoneItem(k: "her", text: "a"), w]), w)
        XCTAssertNil(ConvRules.working([w, PhoneItem(k: "her", text: "a")]), "末尾にあるときだけ")
        XCTAssertNil(ConvRules.working([PhoneItem(k: "her", text: "a")]), "Mac の runner が消えたら working は来ない")
        XCTAssertEqual(ConvRules.workingText(w, now: now).text, "作業者が動いています · 最後の動き 1分前 · DaVinci を操作")
        XCTAssertFalse(ConvRules.workingText(w, now: now).stale)
        let old = PhoneItem(k: "working", at: "2026-12-05T07:28:00Z")
        XCTAssertEqual(ConvRules.workingText(old, now: now).text, "動いています · 最後の動き 12分前（止まっているかも）")
        XCTAssertTrue(ConvRules.workingText(old, now: now).stale)
    }

    func testComposerDoesNotSendWhileComposingJapanese() {
        XCTAssertFalse(ComposerPolicy.canSend(text: "はいいろ", hasMarkedText: true))
        XCTAssertFalse(ComposerPolicy.canSend(text: "  \n", hasMarkedText: false))
        XCTAssertTrue(ComposerPolicy.canSend(text: "灰色", hasMarkedText: false))
        XCTAssertTrue(ComposerPolicy.canSend(text: "", hasMarkedText: false, photos: 1), "写真だけでも送れる")
        XCTAssertFalse(ComposerPolicy.canSend(text: "", hasMarkedText: true, photos: 1), "変換中は写真があっても送らない")
    }

    func testPhotoCountsInBubblesAndCaptions() {
        // 中継の依頼（枚数つき）と手元の控え（枚数つき）。写真だけの依頼は本文が空
        let server = [PhoneRequest(id: "1", clientID: "c1", tantoID: "k", text: "", createdAt: "2026-12-05T07:39:00Z", attachments: 2)]
        let local = [LocalSend(clientID: "c2", tantoID: "k", text: "これ見て", created: now, attachments: 1)]
        let b = PendingRules.bubbles(local: local, server: server, items: [], now: now)
        XCTAssertEqual(b.map(\.attachments), [2, 1])
        // Mac から写った会話: 件数で来る（パスは来ない）
        XCTAssertEqual(ConvRules.caption(PhoneItem(k: "me", phone: true, attachments: 2)), "写真 2枚 · Mac に届きました")
        // 万一 `添付:` の行が本文に残って届いても、生のパスは見せず枚数に数える
        let raw = PhoneItem(k: "me", text: "ここ直して\n\n添付: /x/a.jpg\n添付: /x/b.jpg")
        XCTAssertEqual(ConvRules.meText(raw).body, "ここ直して")
        XCTAssertEqual(ConvRules.meText(raw).photos, 2)
        XCTAssertEqual(ConvRules.caption(raw), "写真 2枚")
        // 写真だけの依頼が会話に iPhone からとして出たら、送った吹き出しは引っ込める
        let shown = [PhoneItem(k: "me", text: "", phone: true, attachments: 2)]
        XCTAssertEqual(PendingRules.bubbles(local: [], server: server, items: shown, now: now).count, 0)
    }

    func testLocalSendReadsOldSavedCopiesWithoutAttachments() throws {
        let old = #"[{"clientID":"c","tantoID":"k","text":"t","created":0,"failed":true}]"#
        let l = try JSONDecoder().decode([LocalSend].self, from: Data(old.utf8))
        XCTAssertEqual(l.first?.attachments, 0)
        XCTAssertEqual(l.first?.failed, true)
    }
}

final class PhotoPrepTests: XCTestCase {
    /// 塗った画像を作って指定の形式で書き出す（orientation は EXIF の向き）
    func image(_ w: Int, _ h: Int, type: UTType, orientation: Int? = nil) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for i in 0..<8 {
            ctx.setFillColor(CGColor(red: CGFloat(i) / 8, green: 0.5, blue: 1 - CGFloat(i) / 8, alpha: 1))
            ctx.fill(CGRect(x: w * i / 8, y: 0, width: w / 8 + 1, height: h))
        }
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dst, img, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return out as Data
    }

    func testShrinksLongSideTo1600AndMakesJPEG() throws {
        let src = try image(4032, 3024, type: .png)
        let jpg = try XCTUnwrap(PhotoPrep.jpeg(from: src))
        XCTAssertEqual(Array(jpg.prefix(2)), [0xFF, 0xD8], "JPEG になる")
        let size = try XCTUnwrap(PhotoPrep.pixelSize(jpg))
        XCTAssertEqual(size.width, 1600)
        XCTAssertEqual(size.height, 1200)
        XCTAssertLessThanOrEqual(jpg.count, PhotoPrep.maxBytes)
    }

    func testHEICBecomesJPEGAndSmallImagesAreNotEnlarged() throws {
        let heic = try image(800, 600, type: .heic)
        let jpg = try XCTUnwrap(PhotoPrep.jpeg(from: heic))
        XCTAssertEqual(Array(jpg.prefix(2)), [0xFF, 0xD8])
        let size = try XCTUnwrap(PhotoPrep.pixelSize(jpg))
        XCTAssertEqual(size.width, 800, "小さい写真は大きくしない")
        XCTAssertEqual(size.height, 600)
    }

    func testOrientationIsBakedIn() throws {
        // 横長に撮って「右に90度回して見る」印（6）がついた写真は、縦長の JPEG になる
        let src = try image(2000, 1000, type: .jpeg, orientation: 6)
        let size = try XCTUnwrap(PhotoPrep.pixelSize(try XCTUnwrap(PhotoPrep.jpeg(from: src))))
        XCTAssertEqual(size.width, 800)
        XCTAssertEqual(size.height, 1600)
    }

    func testUnreadableDataIsNil() {
        XCTAssertNil(PhotoPrep.jpeg(from: Data("not an image".utf8)))
    }
}

final class APITests: XCTestCase {
    final class Stub: PhoneTransport {
        var seen: [URLRequest] = []
        var reply: (Data, Int) = (Data(), 200)
        func send(_ request: URLRequest) async throws -> (Data, Int) { seen.append(request); return reply }
    }

    func testNotConfiguredWithoutTokenOrHTTPS() {
        XCTAssertNil(PhoneAPI(url: "https://relay.example.test", token: ""))
        XCTAssertNil(PhoneAPI(url: "http://relay.example.test", token: "t"))
        XCTAssertNotNil(PhoneAPI(url: "https://relay.example.test", token: "t"))
    }

    func testRequestsCarryBearerAndDecode() async throws {
        let s = Stub()
        let api = try XCTUnwrap(PhoneAPI(url: "https://relay.example.test", token: "phone-secret", transport: s))
        s.reply = (Data(#"{"tantos":[{"id":"za","name":"座","status":"running","status_at":"2026-12-05T07:37:00Z","preview":"p","tasks":1,"updated_at":"x"}],"mac_seen":null,"now":"2026-12-05T07:40:00Z"}"#.utf8), 200)
        let st = try await api.state()
        XCTAssertEqual(st.tantos, [PhoneTanto(id: "za", name: "座", status: "running", statusAt: "2026-12-05T07:37:00Z", preview: "p", tasks: 1)])
        XCTAssertNil(st.macSeen)
        XCTAssertEqual(s.seen[0].value(forHTTPHeaderField: "Authorization"), "Bearer phone-secret")
        XCTAssertEqual(s.seen[0].url?.absoluteString, "https://relay.example.test/phone/state")

        s.reply = (Data(#"{"unchanged":true,"rev":4}"#.utf8), 200)
        let c = try await api.conv("za", rev: 4)
        XCTAssertEqual(c.unchanged, true)
        XCTAssertEqual(s.seen[1].url?.absoluteString, "https://relay.example.test/phone/conv/za?rev=4")

        s.reply = (Data(#"{"id":"r1","created_at":"x"}"#.utf8), 201)
        let id = try await api.send(tanto: "za", text: "文字を大きく", clientID: "c-1")
        XCTAssertEqual(id, "r1")
        let body = try JSONSerialization.jsonObject(with: s.seen[2].httpBody!) as! [String: String]
        XCTAssertEqual(body, ["tanto_id": "za", "text": "文字を大きく", "client_id": "c-1"])
        XCTAssertEqual(s.seen[2].httpMethod, "POST")

        s.reply = (Data(#"{"id":"r2","created_at":"x"}"#.utf8), 201)
        _ = try await api.send(tanto: "za", text: "", clientID: "c-2", attachments: [Data([0xFF, 0xD8, 1]), Data([0xFF, 0xD8, 2])])
        let b2 = try XCTUnwrap(JSONSerialization.jsonObject(with: s.seen[3].httpBody!) as? [String: Any])
        XCTAssertEqual(b2["text"] as? String, "")
        let atts = try XCTUnwrap(b2["attachments"] as? [[String: String]])
        XCTAssertEqual(atts, [["mime": "image/jpeg", "data": Data([0xFF, 0xD8, 1]).base64EncodedString()],
                              ["mime": "image/jpeg", "data": Data([0xFF, 0xD8, 2]).base64EncodedString()]])
        s.seen.remove(at: 3)

        s.reply = (Data(), 401)
        do { _ = try await api.requests("za"); XCTFail() } catch {
            XCTAssertEqual(error as? PhoneAPIError, .status(401))
            XCTAssertFalse("\(error)".contains("phone-secret"))
        }
        XCTAssertEqual(s.seen[3].url?.absoluteString, "https://relay.example.test/phone/requests?tanto=za")
    }
}
