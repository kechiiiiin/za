import SwiftUI
import ZaCore

/// 右のメモ帳。担当から独立していて、担当を選んでも切り替わらない。
@MainActor
final class MemoModel: ObservableObject {
    struct Saved: Codable {
        var tabs: [String]
        var current: String?
        var recent: [String]
        var width: Double
        var shown: Bool
        var treeShown: Bool
        var expanded: [String]
    }

    static let defaultWidth: CGFloat = 560
    static let minWidth: CGFloat = 300

    let vault: Vault
    let newPageFolder: String
    private let stateURL: URL?

    @Published var tabs: [String] = []
    @Published var current: String?
    @Published var text: String = ""
    @Published var saveStatus = "保存済み"
    @Published var recent: [String] = []
    @Published var expanded: Set<String> = []
    @Published var shown = true
    @Published var treeShown = true
    @Published var width: CGFloat = MemoModel.defaultWidth
    @Published var flashLines: [Int] = []
    @Published var toast: String?
    @Published var pages: [String] = []
    /// テキストを外から入れ替えた回数（エディタが本文を差し替える合図）
    @Published var loadGeneration = 0

    // ⌘O
    @Published var paletteOpen = false
    @Published var query = ""
    @Published var hits: [Vault.Hit] = []
    @Published var selectedHit = 0

    private var loadedText = ""
    private var loadedMtime: Date?
    private var saveWork: DispatchWorkItem?
    private var contentCache: [String: (Date?, String)] = [:]
    private var timer: Timer?
    var whoWrote: (String) -> String? = { _ in nil }

    init(vault: Vault, newPageFolder: String, stateURL: URL?) {
        self.vault = vault
        self.newPageFolder = newPageFolder
        self.stateURL = stateURL
        pages = vault.allPages()
        if let stateURL, let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            tabs = s.tabs.filter { pages.contains($0) }
            recent = s.recent.filter { pages.contains($0) }
            width = CGFloat(s.width)
            shown = s.shown
            treeShown = s.treeShown
            expanded = Set(s.expanded)
            if let c = s.current, pages.contains(c) { load(c) } else if let f = tabs.first { load(f) }
        }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self else { return }
                self.checkExternalChange()
                if Int(Date().timeIntervalSince1970) % 15 == 0 { self.pages = self.vault.allPages() }
            }
        }
    }

    // MARK: - 開く・閉じる

    func open(_ rel: String) {
        guard !Vault.isExcluded(rel) else { return }
        flushSave()
        if vault.read(rel) == nil {
            // 無ければ作る（⌘O の「新しいページ」・リンク先が無いとき）
            try? vault.write(rel, "# \(Vault.title(rel))\n\n")
            pages = vault.allPages()
        }
        if !tabs.contains(rel) { tabs.insert(rel, at: 0) }
        load(rel)
        persist()
    }

    private func load(_ rel: String) {
        current = rel
        let t = vault.read(rel) ?? ""
        text = t
        loadedText = t
        loadedMtime = vault.modified(rel)
        saveStatus = "保存済み"
        flashLines = []
        recent = Array(([rel] + recent.filter { $0 != rel }).prefix(5))
        loadGeneration += 1
    }

    func closeTab(_ rel: String) {
        flushSave()
        tabs.removeAll { $0 == rel }
        if current == rel {
            if let f = tabs.first { load(f) } else { current = nil; text = ""; loadGeneration += 1 }
        }
        persist()
    }

    func select(_ rel: String) { if rel != current { flushSave(); load(rel); persist() } }

    func openLink(_ raw: String) {
        if let p = Vault.resolve(link: raw, in: pages) { open(p); return }
        let name = Vault.linkTarget(raw).split(separator: "/").last.map(String.init) ?? raw
        if let p = Vault.newPagePath(name: name, folder: newPageFolder) { open(p) }
    }

    func newPage(name: String) {
        if let p = Vault.newPagePath(name: name, folder: newPageFolder) { open(p) }
    }

    // MARK: - 書く・保存

    func edited(_ newText: String) {
        guard newText != text || saveStatus != "保存済み" else { return }
        text = newText
        saveStatus = "保存中…"
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in Task { @MainActor in self?.flushSave() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
    }

    func flushSave() {
        saveWork?.cancel(); saveWork = nil
        guard let cur = current, text != loadedText else { saveStatus = "保存済み"; return }
        do {
            try vault.write(cur, text)
            loadedText = text
            loadedMtime = vault.modified(cur)
            contentCache[cur] = (loadedMtime, text)
            saveStatus = "保存済み"
        } catch {
            saveStatus = "保存できません"
        }
    }

    /// 外（担当・ヘスティア）で書き換えられたら読み直し、変わった行を光らせる
    func checkExternalChange() {
        guard let cur = current, saveWork == nil, let m = vault.modified(cur), m != loadedMtime,
              let disk = vault.read(cur) else { return }
        loadedMtime = m
        guard disk != loadedText else { return }
        let lines = ChangedLines.added(old: loadedText, new: disk)
        text = disk
        loadedText = disk
        loadGeneration += 1
        flashLines = lines
        let who = whoWrote(cur)
        toast = who.map { "\($0)担当が書き足しました" } ?? "外で書き換えられました（読み直しました）"
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.flashLines = []
            self?.toast = nil
        }
    }

    // MARK: - しまう・幅

    func toggleShown() { shown.toggle(); persist() }
    func setWidth(_ w: CGFloat, windowWidth: CGFloat) {
        width = min(max(MemoModel.minWidth, w), max(MemoModel.minWidth, windowWidth * 0.75))
    }
    func resetWidth() { width = MemoModel.defaultWidth; persist() }

    func persist() {
        guard let stateURL else { return }
        let s = Saved(tabs: tabs, current: current, recent: recent, width: Double(width), shown: shown,
                      treeShown: treeShown, expanded: Array(expanded).sorted())
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
    }

    // MARK: - ページ一覧

    struct TreeRow: Identifiable, Hashable {
        enum Kind: Hashable { case folder(count: Int, open: Bool), page }
        var id: String { (kind == .page ? "p:" : "d:") + path }
        var path: String
        var depth: Int
        var kind: Kind
    }

    var treeRows: [TreeRow] {
        var rows: [TreeRow] = []
        func walk(_ folder: String, depth: Int) {
            for sub in vault.subfolders(folder) {
                let p = folder.isEmpty ? sub : "\(folder)/\(sub)"
                let count = pages.filter { Vault.folder($0) == p }.count
                let open = expanded.contains(p)
                rows.append(TreeRow(path: p, depth: depth, kind: .folder(count: count, open: open)))
                if open { walk(p, depth: depth + 1) }
            }
            for f in pages where Vault.folder(f) == folder {
                rows.append(TreeRow(path: f, depth: depth, kind: .page))
            }
        }
        walk("", depth: 0)
        return rows
    }

    func toggleFolder(_ p: String) {
        if expanded.contains(p) { expanded.remove(p) } else { expanded.insert(p) }
        persist()
    }

    // MARK: - ⌘O

    func openPalette() {
        query = ""
        paletteOpen = true
        warmCache()
        runSearch()
    }

    func closePalette() { paletteOpen = false }

    private func warmCache() {
        for p in pages {
            let m = vault.modified(p)
            if let c = contentCache[p], c.0 == m { continue }
            if let t = vault.read(p) { contentCache[p] = (m, t) }
        }
    }

    func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            let order = recent + pages.filter { !recent.contains($0) }
            hits = order.prefix(30).map { Vault.Hit(path: $0, kind: .name, snippet: nil, snippetMatch: nil) }
        } else {
            hits = Vault.search(q, pages: pages, read: { [contentCache] p in contentCache[p]?.1 })
        }
        selectedHit = 0
    }

    /// 結果の数（＋ 新しいページを作る 行を含む）
    var paletteCount: Int { hits.count + (query.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1) }

    func pick(_ i: Int) {
        let q = query.trimmingCharacters(in: .whitespaces)
        paletteOpen = false
        if i < hits.count { open(hits[i].path) }
        else if !q.isEmpty { newPage(name: q) }
    }
}
