import XCTest
@testable import ZaCore

final class HighlightTests: XCTestCase {
    func sub(_ s: String, _ r: NSRange) -> String { (s as NSString).substring(with: r) }

    func testFrontmatterHeadingsBoldLinksImages() {
        let s = "---\ntype: project\n---\n# かけら帳\n## 決めたこと\n- 写真は **添付** にした\n- 詳しくは [[書く欄設計]]\n![[書く欄-添付.png]]\n"
        let spans = MarkdownHighlighter.spans(s)
        func of(_ k: MarkdownSpan.Kind) -> [String] { spans.filter { $0.kind == k }.map { sub(s, $0.range) } }

        XCTAssertEqual(of(.frontmatter), ["---", "type: project", "---"])
        XCTAssertEqual(of(.heading(1)), ["# かけら帳"])
        XCTAssertEqual(of(.heading(2)), ["## 決めたこと"])
        XCTAssertEqual(of(.bold), ["添付"])
        XCTAssertEqual(of(.link), ["[[書く欄設計]]"])
        XCTAssertEqual(of(.image), ["![[書く欄-添付.png]]"])
        XCTAssertEqual(of(.marker), ["# ", "## ", "- ", "**", "**", "- "])
    }

    func testFrontmatterOnlyAtTop() {
        let s = "# 見出し\n---\nこれは区切り\n"
        XCTAssertTrue(MarkdownHighlighter.spans(s).allSatisfy { $0.kind != .frontmatter })
    }

    func testEmojiAndJapaneseOffsetsAreUTF16() {
        let s = "🔥 **炉**\n- [[リンク|別名]]"
        let spans = MarkdownHighlighter.spans(s)
        XCTAssertEqual(spans.filter { $0.kind == .bold }.map { sub(s, $0.range) }, ["炉"])
        XCTAssertEqual(spans.filter { $0.kind == .link }.map { sub(s, $0.range) }, ["[[リンク|別名]]"])
    }

    func testFenceIsLeftAlone() {
        let s = "```\n# not heading **x**\n```\n# 本当の見出し"
        let spans = MarkdownHighlighter.spans(s)
        XCTAssertEqual(spans.filter { if case .heading = $0.kind { return true } else { return false } }.map { sub(s, $0.range) },
                       ["# 本当の見出し"])
        XCTAssertTrue(spans.allSatisfy { $0.kind != .bold })
    }
}
