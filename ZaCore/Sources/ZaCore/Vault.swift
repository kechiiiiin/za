import Foundation

/// メモ帳が扱う Markdown の置き場。除外フォルダは一覧・検索・⌘O に出さず、中も読まない。
public struct Vault {
    /// 名前がこれに当たるフォルダは、どの深さでも降りない（`_memo/` には秘密が置いてある）
    public static let excludedNames: Set<String> = ["_memo", ".git", ".obsidian", ".raw", ".claude", ".trash"]

    public let root: URL
    public init(root: URL) { self.root = root.standardizedFileURL }

    /// vault からの相対パスが除外に当たるか（`..` で外へ出るものも当たる）
    public static func isExcluded(_ rel: String) -> Bool {
        let parts = rel.split(separator: "/").map(String.init)
        if parts.isEmpty { return true }
        for p in parts {
            if p == ".." || p == "." { return true }
            if excludedNames.contains(p) { return true }
            if p.hasPrefix(".") { return true }
        }
        return false
    }

    /// すべての .md（相対パス・並びは名前順）。除外フォルダには降りない
    public func allPages() -> [String] {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        while let u = en.nextObject() as? URL {
            let name = u.lastPathComponent
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if Vault.excludedNames.contains(name) || name.hasPrefix(".") { en.skipDescendants() }
                continue
            }
            guard name.hasSuffix(".md") else { continue }
            let path = u.standardizedFileURL.path
            guard path.hasPrefix(base) else { continue }
            let rel = String(path.dropFirst(base.count))
            if !Vault.isExcluded(rel) { out.append(rel) }
        }
        return out.sorted()
    }

    public func url(_ rel: String) -> URL? {
        guard !Vault.isExcluded(rel) else { return nil }
        return root.appendingPathComponent(rel)
    }

    public func read(_ rel: String) -> String? {
        guard let u = url(rel) else { return nil }
        return try? String(contentsOf: u, encoding: .utf8)
    }

    public func write(_ rel: String, _ text: String) throws {
        guard let u = url(rel) else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
    }

    public func modified(_ rel: String) -> Date? {
        guard let u = url(rel) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }

    /// 直下のフォルダ（除外を除く）
    public func subfolders(_ rel: String) -> [String] {
        let dir = rel.isEmpty ? root : root.appendingPathComponent(rel)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { n in
            let child = rel.isEmpty ? n : "\(rel)/\(n)"
            var isDir: ObjCBool = false
            return !Vault.isExcluded(child)
                && FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path, isDirectory: &isDir)
                && isDir.boolValue
        }.sorted()
    }

    // MARK: - 名前とリンク

    /// ページの名前（拡張子なしのファイル名）
    public static func title(_ rel: String) -> String {
        let last = rel.split(separator: "/").last.map(String.init) ?? rel
        return last.hasSuffix(".md") ? String(last.dropLast(3)) : last
    }

    public static func folder(_ rel: String) -> String {
        guard let i = rel.lastIndex(of: "/") else { return "" }
        return String(rel[..<i])
    }

    /// `[[名前|別名]]`・`[[名前#見出し]]`・`[[フォルダ/名前]]` の中身から、名前（とフォルダ）を取り出す
    public static func linkTarget(_ raw: String) -> String {
        var s = raw
        if let i = s.firstIndex(of: "|") { s = String(s[..<i]) }
        if let i = s.firstIndex(of: "#") { s = String(s[..<i]) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix(".md") { s = String(s.dropLast(3)) }
        return s
    }

    /// リンクの中身からページを探す。フォルダつきならその終わりが合うもの、無ければ名前が合うもの（浅い方を先に）
    public static func resolve(link raw: String, in pages: [String]) -> String? {
        let target = linkTarget(raw)
        guard !target.isEmpty else { return nil }
        if target.contains("/") {
            if let p = pages.first(where: { $0 == target + ".md" || $0.hasSuffix("/" + target + ".md") }) { return p }
        }
        let name = target.split(separator: "/").last.map(String.init) ?? target
        let hits = pages.filter { title($0) == name }
        return hits.min { a, b in
            let da = a.split(separator: "/").count, db = b.split(separator: "/").count
            return da != db ? da < db : a < b
        }
    }

    /// 文字の位置（UTF-16）が `[[...]]` の中なら、その中身を返す
    public static func link(at location: Int, in text: String) -> String? {
        let ns = text as NSString
        guard location >= 0, location <= ns.length else { return nil }
        let re = try! NSRegularExpression(pattern: "!?\\[\\[([^\\]\\n]+)\\]\\]")
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if location >= m.range.location && location < m.range.location + m.range.length {
                return ns.substring(with: m.range(at: 1))
            }
        }
        return nil
    }

    // MARK: - 検索

    public struct Hit: Equatable {
        public enum Kind: Equatable { case name, body }
        public var path: String
        public var kind: Kind
        /// 本文の当たりの前後（改行は空白）
        public var snippet: String?
        /// snippet の中の当たりの位置（UTF-16）
        public var snippetMatch: NSRange?

        public init(path: String, kind: Kind, snippet: String? = nil, snippetMatch: NSRange? = nil) {
            self.path = path; self.kind = kind; self.snippet = snippet; self.snippetMatch = snippetMatch
        }
    }

    /// 名前の当たり → 本文の当たり（名前で当たったページは本文に重ねて出さない）
    public static func search(_ query: String, pages: [String], read: (String) -> String?,
                              nameLimit: Int = 30, bodyLimit: Int = 30) -> [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Hit] = []
        let named = pages.filter { q.isEmpty || title($0).range(of: q, options: [.caseInsensitive]) != nil }
        let rankedNames = named.sorted { a, b in
            let ea = title(a).caseInsensitiveCompare(q) == .orderedSame, eb = title(b).caseInsensitiveCompare(q) == .orderedSame
            if ea != eb { return ea }
            return title(a).count != title(b).count ? title(a).count < title(b).count : a < b
        }
        out += rankedNames.prefix(nameLimit).map { Hit(path: $0, kind: .name, snippet: nil, snippetMatch: nil) }
        guard !q.isEmpty else { return out }
        let nameSet = Set(named)
        var body: [Hit] = []
        for p in pages where !nameSet.contains(p) && !isExcluded(p) {
            guard body.count < bodyLimit, let text = read(p) else { continue }
            if let s = snippet(text, query: q) {
                body.append(Hit(path: p, kind: .body, snippet: s.text, snippetMatch: s.match))
            }
        }
        return out + body
    }

    /// 当たりの前 14 字・後 18 字を抜き出す（改行は空白に）
    public static func snippet(_ text: String, query: String, before: Int = 14, after: Int = 18) -> (text: String, match: NSRange)? {
        guard let r = text.range(of: query, options: [.caseInsensitive]) else { return nil }
        let start = text.index(r.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        let pre = String(text[start..<r.lowerBound]).replacingOccurrences(of: "\n", with: " ")
        let hit = String(text[r]).replacingOccurrences(of: "\n", with: " ")
        let post = String(text[r.upperBound..<end]).replacingOccurrences(of: "\n", with: " ")
        let s = pre + hit + post
        return (s, NSRange(location: (pre as NSString).length, length: (hit as NSString).length))
    }

    /// 新しいページの相対パス（名前に / や除外が入らないように）
    public static func newPagePath(name: String, folder: String) -> String? {
        let clean = name.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
        guard !clean.isEmpty, !clean.hasPrefix(".") else { return nil }
        let rel = folder.isEmpty ? "\(clean).md" : "\(folder)/\(clean).md"
        return isExcluded(rel) ? nil : rel
    }
}

/// 外で書き換えられたときに光らせる行（新しい本文の中で、前の本文に無かった行の番号）
public enum ChangedLines {
    public static func added(old: String, new: String) -> [Int] {
        var pool: [String: Int] = [:]
        for l in old.components(separatedBy: "\n") { pool[l, default: 0] += 1 }
        var out: [Int] = []
        for (i, l) in new.components(separatedBy: "\n").enumerated() {
            if let n = pool[l], n > 0 { pool[l] = n - 1 }
            else if !l.trimmingCharacters(in: .whitespaces).isEmpty { out.append(i) }
        }
        return out
    }
}
