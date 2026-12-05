import XCTest
@testable import ZaCore

final class AttachmentsTests: XCTestCase {
    func testSplitWithNoAttachments() {
        let (body, atts) = MessageAttachments.split("ただの依頼の文字")
        XCTAssertEqual(body, "ただの依頼の文字")
        XCTAssertEqual(atts, [])
    }

    func testSplitWithTextAndOneAttachment() {
        let (body, atts) = MessageAttachments.split("ここを直して\n\n添付: /tmp/x/abc.png")
        XCTAssertEqual(body, "ここを直して")
        XCTAssertEqual(atts, ["/tmp/x/abc.png"])
    }

    func testSplitWithMultipleAttachmentsAndNoText() {
        let (body, atts) = MessageAttachments.split("添付: /a.png\n添付: /b.png")
        XCTAssertEqual(body, "")
        XCTAssertEqual(atts, ["/a.png", "/b.png"])
    }

    func testSplitKeepsTextThatMentionsAttachmentWordMidway() {
        // 本文中に「添付」の文字があっても、末尾から連続する行だけを切り分ける
        let (body, atts) = MessageAttachments.split("添付のファイルを見て\n\n添付: /c.png")
        XCTAssertEqual(body, "添付のファイルを見て")
        XCTAssertEqual(atts, ["/c.png"])
    }

    func testIsImageFile() {
        XCTAssertTrue(MessageAttachments.isImageFile(URL(fileURLWithPath: "/tmp/a.PNG")))
        XCTAssertTrue(MessageAttachments.isImageFile(URL(fileURLWithPath: "/tmp/a.heic")))
        XCTAssertFalse(MessageAttachments.isImageFile(URL(fileURLWithPath: "/tmp/a.pdf")))
        XCTAssertFalse(MessageAttachments.isImageFile(URL(fileURLWithPath: "/tmp/a")))
    }
}
