import XCTest
@testable import ZaCore

final class VaultTests: XCTestCase {
    var root: URL!
    var vault: Vault!

    override func setUpWithError() throws {
        root = J.tempDir()
        func put(_ rel: String, _ s: String) throws {
            let u = root.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: u, atomically: true, encoding: .utf8)
        }
        try put("hestia/いま.md", "# いま\n\n- 歯医者の予約\n")
        try put("hestia/projects/かけら帳・引き継ぎ.md", "# かけら帳・引き継ぎ\n\n写真の下の余白は 8pt にした。\n")
        try put("hestia/projects/書く欄設計.md", "# 書く欄設計\n")
        try put("archive/書く欄設計.md", "# 古い書く欄設計\n")
        try put("me/思いつき.md", "# 思いつき\n\n- 余白をそろえる\n")
        try put("_memo/tokens.md", "SECRET 余白 歯医者")
        try put("hestia/_memo/nested.md", "SECRET")
        try put(".git/x.md", "SECRET")
        try put(".obsidian/y.md", "SECRET")
        try put(".raw/z.md", "SECRET")
        try put(".claude/leaders/common.md", "SECRET")
        try put(".trash/old.md", "SECRET")
        vault = Vault(root: root)
    }

    func testExcludedFoldersNeverListed() {
        let pages = vault.allPages()
        XCTAssertEqual(pages, ["archive/書く欄設計.md", "hestia/projects/かけら帳・引き継ぎ.md",
                               "hestia/projects/書く欄設計.md", "hestia/いま.md", "me/思いつき.md"])
        XCTAssertFalse(vault.subfolders("").contains("_memo"))
        XCTAssertEqual(vault.subfolders(""), ["archive", "hestia", "me"])
        XCTAssertEqual(vault.subfolders("hestia"), ["projects"])
    }

    func testExcludedPathsCannotBeReadOrWritten() {
        XCTAssertNil(vault.read("_memo/tokens.md"))
        XCTAssertNil(vault.read("hestia/../_memo/tokens.md"))
        XCTAssertNil(vault.read(".claude/leaders/common.md"))
        XCTAssertThrowsError(try vault.write("_memo/new.md", "x"))
        XCTAssertTrue(Vault.isExcluded(".trash/old.md"))
        XCTAssertFalse(Vault.isExcluded("me/思いつき.md"))
        XCTAssertNil(Vault.newPagePath(name: "../_memo/x", folder: "me").flatMap { Vault.isExcluded($0) ? $0 : nil })
        XCTAssertEqual(Vault.newPagePath(name: "年末の大掃除", folder: "me"), "me/年末の大掃除.md")
    }

    func testResolveLinks() {
        let pages = vault.allPages()
        XCTAssertEqual(Vault.resolve(link: "かけら帳・引き継ぎ|引き継ぎ", in: pages), "hestia/projects/かけら帳・引き継ぎ.md")
        XCTAssertEqual(Vault.resolve(link: "かけら帳・引き継ぎ#決めたこと", in: pages), "hestia/projects/かけら帳・引き継ぎ.md")
        XCTAssertEqual(Vault.resolve(link: "いま#一手待ち|いま", in: pages), "hestia/いま.md")
        XCTAssertEqual(Vault.resolve(link: "書く欄設計", in: pages), "archive/書く欄設計.md", "同じ深さなら名前順")
        XCTAssertEqual(Vault.resolve(link: "projects/書く欄設計", in: pages), "hestia/projects/書く欄設計.md")
        XCTAssertNil(Vault.resolve(link: "無いページ", in: pages))
        XCTAssertNil(Vault.resolve(link: "tokens", in: pages), "除外の中のページは探さない")
    }

    func testLinkAtCursor() {
        let s = "詳しくは [[書く欄設計|設計]] を見る ![[画像.png]]"
        let ns = s as NSString
        XCTAssertEqual(Vault.link(at: ns.range(of: "書く欄").location, in: s), "書く欄設計|設計")
        XCTAssertNil(Vault.link(at: 0, in: s))
        XCTAssertEqual(Vault.link(at: ns.range(of: "画像").location, in: s), "画像.png")
    }

    func testSearchNamesThenBodyWithSnippet() {
        let pages = vault.allPages()
        let hits = Vault.search("余白", pages: pages, read: vault.read)
        XCTAssertEqual(hits.map(\.path), ["hestia/projects/かけら帳・引き継ぎ.md", "me/思いつき.md"])
        XCTAssertTrue(hits.allSatisfy { $0.kind == .body })
        let first = hits[0]
        XCTAssertEqual(first.snippet, "ら帳・引き継ぎ  写真の下の余白は 8pt にした。 ")
        XCTAssertEqual((first.snippet! as NSString).substring(with: first.snippetMatch!), "余白")

        let named = Vault.search("書く欄", pages: pages, read: vault.read)
        XCTAssertEqual(named.filter { $0.kind == .name }.count, 2)
        XCTAssertFalse(Vault.search("SECRET", pages: pages, read: vault.read).contains { $0.kind == .body },
                       "除外フォルダの本文は検索に出ない")
    }

    func testSnippetWindow() {
        let text = String(repeating: "あ", count: 30) + "当たり" + String(repeating: "い", count: 30)
        let s = Vault.snippet(text, query: "当たり")!
        XCTAssertEqual(s.text, String(repeating: "あ", count: 14) + "当たり" + String(repeating: "い", count: 18))
        XCTAssertEqual(s.match, NSRange(location: 14, length: 3))
    }

    func testChangedLines() {
        XCTAssertEqual(ChangedLines.added(old: "# a\n- x\n", new: "# a\n- x\n- y（12/5）\n"), [2])
        XCTAssertEqual(ChangedLines.added(old: "a\nb", new: "a\nb"), [])
    }
}
