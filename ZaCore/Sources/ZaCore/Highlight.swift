import Foundation

/// メモ帳の色づけ。記号は消さずに薄く残す（範囲は UTF-16 の NSRange で、NSTextStorage にそのまま当てる）
public struct MarkdownSpan: Equatable {
    public enum Kind: Equatable {
        case frontmatter
        case heading(Int)
        /// 薄く残す記号（# ・** ・- ）
        case marker
        case bold
        case link
        case image
    }
    public var kind: Kind
    public var range: NSRange
    public init(_ kind: Kind, _ range: NSRange) { self.kind = kind; self.range = range }
}

public enum MarkdownHighlighter {
    private static let image = try! NSRegularExpression(pattern: "!\\[\\[[^\\]\\n]+\\]\\]")
    private static let link = try! NSRegularExpression(pattern: "(?<!!)\\[\\[[^\\]\\n]+\\]\\]")
    private static let bold = try! NSRegularExpression(pattern: "\\*\\*([^*\\n]+)\\*\\*")
    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6} )")
    private static let list = try! NSRegularExpression(pattern: "^(\\s*(?:[-*+]|\\d+\\.) )")

    public static func spans(_ text: String) -> [MarkdownSpan] {
        let ns = text as NSString
        var out: [MarkdownSpan] = []
        var lineStart = 0
        var lineNo = 0
        var inFrontmatter = false
        var inFence = false
        while lineStart <= ns.length {
            let lr = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            var content = lr
            // 改行を除いた行の範囲
            let raw = ns.substring(with: lr)
            let trimmedNL = raw.hasSuffix("\r\n") ? 2 : (raw.hasSuffix("\n") ? 1 : 0)
            content.length -= trimmedNL
            let line = ns.substring(with: content)

            if lineNo == 0 && line == "---" {
                inFrontmatter = true
                out.append(MarkdownSpan(.frontmatter, content))
            } else if inFrontmatter {
                out.append(MarkdownSpan(.frontmatter, content))
                if line == "---" { inFrontmatter = false }
            } else if line.hasPrefix("```") {
                inFence.toggle()
                out.append(MarkdownSpan(.marker, content))
            } else if inFence {
                // コードの中は色づけしない
            } else if let m = heading.firstMatch(in: line, range: NSRange(location: 0, length: content.length)) {
                let level = m.range(at: 1).length - 1
                out.append(MarkdownSpan(.heading(level), content))
                out.append(MarkdownSpan(.marker, NSRange(location: content.location, length: m.range(at: 1).length)))
                inline(line, offset: content.location, into: &out)
            } else {
                if let m = list.firstMatch(in: line, range: NSRange(location: 0, length: content.length)) {
                    out.append(MarkdownSpan(.marker, NSRange(location: content.location + m.range(at: 1).location,
                                                             length: m.range(at: 1).length)))
                }
                inline(line, offset: content.location, into: &out)
            }

            lineNo += 1
            if lr.length == 0 || NSMaxRange(lr) >= ns.length { break }
            lineStart = NSMaxRange(lr)
        }
        return out
    }

    private static func inline(_ line: String, offset: Int, into out: inout [MarkdownSpan]) {
        let r = NSRange(location: 0, length: (line as NSString).length)
        func shift(_ x: NSRange) -> NSRange { NSRange(location: x.location + offset, length: x.length) }
        for m in image.matches(in: line, range: r) { out.append(MarkdownSpan(.image, shift(m.range))) }
        for m in link.matches(in: line, range: r) { out.append(MarkdownSpan(.link, shift(m.range))) }
        for m in bold.matches(in: line, range: r) {
            let whole = m.range, inner = m.range(at: 1)
            out.append(MarkdownSpan(.marker, shift(NSRange(location: whole.location, length: 2))))
            out.append(MarkdownSpan(.bold, shift(inner)))
            out.append(MarkdownSpan(.marker, shift(NSRange(location: NSMaxRange(inner), length: 2))))
        }
    }
}
