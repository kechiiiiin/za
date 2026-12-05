import Foundation

// 左の一覧のフォルダ（1段だけ）。フォルダ → 担当。フォルダの中にフォルダは作らない。
// 持ち方: 担当ごとのフォルダは tanto.json の各項目の `"folder": "名前"`（無ければフォルダの外）。
// フォルダの並び順と空のフォルダは `folders.json`（{"folders": ["名前", …]}）。folders.json に無いが
// tanto.json に出てくるフォルダは、tanto.json に出てくる順で後ろに足す（folders.json が無くても読める）。

/// 一覧の1区切り（フォルダ1つ、またはフォルダの外）
public struct TantoSection: Equatable {
    /// nil ＝ フォルダの外
    public var folder: String?
    public var tantos: [Tanto]
    public init(folder: String?, tantos: [Tanto]) { self.folder = folder; self.tantos = tantos }
}

public enum FolderRules {
    /// フォルダの名前の長さの上限
    public static let maxName = 40

    /// 前後の空白を落とし、空なら nil（フォルダ無し）
    public static func normalize(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// フォルダの並び: folders.json の順 → tanto.json にだけ出てくるものを出てくる順に（重複なし）
    public static func order(tantos: [Tanto], folders: [String]) -> [String] {
        var out: [String] = []
        for f in folders.compactMap(normalize) + tantos.compactMap({ normalize($0.folder) }) where !out.contains(f) {
            out.append(f)
        }
        return out
    }

    /// フォルダごとに並べる。フォルダは order の順（空のフォルダも出す）・中は tanto.json の順。
    /// フォルダの外の担当は最後に（居るときだけ）
    public static func sections(_ tantos: [Tanto], folders: [String]) -> [TantoSection] {
        var out = order(tantos: tantos, folders: folders).map { f in
            TantoSection(folder: f, tantos: tantos.filter { normalize($0.folder) == f })
        }
        let outside = tantos.filter { normalize($0.folder) == nil }
        if !outside.isEmpty { out.append(TantoSection(folder: nil, tantos: outside)) }
        return out
    }

    /// たたんだフォルダの見出しに出す数（確認待ち・動いている）
    public struct Counts: Equatable {
        public var waiting: Int
        public var running: Int
        public init(waiting: Int, running: Int) { self.waiting = waiting; self.running = running }
        public var isEmpty: Bool { waiting == 0 && running == 0 }
    }

    /// groups は中の担当それぞれの群（TaskRules.group: 0 確認待ち・1 動いている・2 そのほか）
    public static func counts(_ groups: [Int]) -> Counts {
        Counts(waiting: groups.filter { $0 == 0 }.count, running: groups.filter { $0 == 1 }.count)
    }

    /// 名前を確かめる。使えなければ理由を返す
    public static func problem(_ name: String, existing: [String], except: String? = nil) -> String? {
        guard let n = normalize(name) else { return "フォルダの名前が空です" }
        if n.count > maxName { return "フォルダの名前が長すぎます（\(maxName)文字まで）" }
        if existing.contains(where: { $0 == n && $0 != except }) { return "「\(n)」というフォルダはもうあります" }
        return nil
    }
}

public enum TantoEditError: Error, Equatable, CustomStringConvertible {
    case running(String)
    case notFound(String)
    case badFolder(String)
    case broken(String)

    public var description: String {
        switch self {
        case .running(let name): return "「\(name)」は走っているので外せません。止まってから外してください"
        case .notFound(let id): return "担当が見つかりません: \(id)"
        case .badFolder(let why): return why
        case .broken(let why): return "tanto.json が読めません: \(why)"
        }
    }
}

/// tanto.json と folders.json を書き換える。tanto.json は JSON のまま読み書きして、
/// 知らない項目（handoff・今後足す項目）を落とさない
extension ConfigStore {
    public var foldersURL: URL { dir.appendingPathComponent("folders.json") }

    private struct FoldersFile: Codable { var folders: [String] }

    /// folders.json の並び（無い・壊れていれば空）
    public func loadFolders() -> [String] {
        JSONIO.read(FoldersFile.self, from: foldersURL)?.folders.compactMap(FolderRules.normalize) ?? []
    }

    public func saveFolders(_ list: [String]) throws {
        var seen: [String] = []
        for f in list.compactMap(FolderRules.normalize) where !seen.contains(f) { seen.append(f) }
        try JSONIO.write(FoldersFile(folders: seen), to: foldersURL)
    }

    /// いまのフォルダの並び（folders.json ＋ tanto.json にだけ出てくるもの）
    public func folderOrder() throws -> [String] {
        FolderRules.order(tantos: try loadTanto(), folders: loadFolders())
    }

    /// tanto.json を項目のまま書き換える（無ければ空の配列から）
    func editTantoJSON(_ body: (inout [[String: Any]]) throws -> Void) throws {
        var list: [[String: Any]] = []
        if FileManager.default.fileExists(atPath: tantoURL.path) {
            let d = try Data(contentsOf: tantoURL)
            guard let a = try JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
                throw TantoEditError.broken("配列ではありません")
            }
            list = a
        }
        try body(&list)
        let out = try JSONSerialization.data(withJSONObject: list,
                                             options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try out.write(to: tantoURL, options: .atomic)
    }

    /// 新しいフォルダ（空のまま folders.json に残る）
    public func createFolder(_ name: String) throws {
        let existing = try folderOrder()
        if let why = FolderRules.problem(name, existing: existing) { throw TantoEditError.badFolder(why) }
        try saveFolders(existing + [FolderRules.normalize(name)!])
    }

    /// 担当をフォルダへ移す（nil でフォルダから出す）。新しい名前なら folders.json の最後に足す
    public func setFolder(tantoID: String, folder: String?) throws {
        let f = FolderRules.normalize(folder)
        if let f, f.count > FolderRules.maxName { throw TantoEditError.badFolder("フォルダの名前が長すぎます（\(FolderRules.maxName)文字まで）") }
        let order = try folderOrder()
        try editTantoJSON { list in
            guard let i = list.firstIndex(where: { $0["id"] as? String == tantoID }) else { throw TantoEditError.notFound(tantoID) }
            if let f { list[i]["folder"] = f } else { list[i].removeValue(forKey: "folder") }
        }
        // 空になったフォルダも残す（いまの並びをそのまま folders.json に書く）
        try saveFolders(order + (f.map { [$0] } ?? []))
    }

    /// 担当を置き直す（ドラッグでの移動・並べ替え）。folder へ入れ（nil でフォルダの外）、
    /// before の担当の手前へ。before が nil なら、その folder の最後へ。tanto.json の並びがそのまま一覧の順になる
    public func placeTanto(id: String, folder: String?, before: String?) throws {
        let f = FolderRules.normalize(folder)
        if let f, f.count > FolderRules.maxName { throw TantoEditError.badFolder("フォルダの名前が長すぎます（\(FolderRules.maxName)文字まで）") }
        let order = try folderOrder()
        try editTantoJSON { list in
            guard let i = list.firstIndex(where: { $0["id"] as? String == id }) else { throw TantoEditError.notFound(id) }
            var item = list.remove(at: i)
            if let f { item["folder"] = f } else { item.removeValue(forKey: "folder") }
            var at: Int
            if before == id { at = i }
            else if let before, let j = list.firstIndex(where: { $0["id"] as? String == before }) { at = j }
            else if let last = list.lastIndex(where: { FolderRules.normalize($0["folder"] as? String) == f }) { at = last + 1 }
            else { at = list.count }
            at = min(max(at, 0), list.count)
            list.insert(item, at: at)
        }
        try saveFolders(order + (f.map { [$0] } ?? []))
    }

    /// フォルダを並べ替える（folders.json の順）。before の手前へ。nil なら最後へ
    public func placeFolder(_ name: String, before: String?) throws {
        var order = try folderOrder()
        guard let n = FolderRules.normalize(name), order.contains(n) else { throw TantoEditError.badFolder("フォルダが見つかりません: \(name)") }
        order.removeAll { $0 == n }
        if let b = FolderRules.normalize(before), let j = order.firstIndex(of: b) { order.insert(n, at: j) } else { order.append(n) }
        try saveFolders(order)
    }

    /// フォルダの名前を変える（中の担当の folder も書き換える・並びの位置はそのまま）
    public func renameFolder(_ old: String, to new: String) throws {
        let order = try folderOrder()
        guard let o = FolderRules.normalize(old), order.contains(o) else { throw TantoEditError.badFolder("フォルダが見つかりません: \(old)") }
        if let why = FolderRules.problem(new, existing: order, except: o) { throw TantoEditError.badFolder(why) }
        let n = FolderRules.normalize(new)!
        try editTantoJSON { list in
            for i in list.indices where FolderRules.normalize(list[i]["folder"] as? String) == o { list[i]["folder"] = n }
        }
        try saveFolders(order.map { $0 == o ? n : $0 })
    }

    /// フォルダを消す。中の担当はフォルダの外へ出す（担当は消さない）
    public func deleteFolder(_ name: String) throws {
        let order = try folderOrder()
        guard let o = FolderRules.normalize(name) else { return }
        try editTantoJSON { list in
            for i in list.indices where FolderRules.normalize(list[i]["folder"] as? String) == o { list[i].removeValue(forKey: "folder") }
        }
        try saveFolders(order.filter { $0 != o })
    }

    /// 担当を一覧から外す（tanto.json から消すだけ。jsonl・pid・タスク・引き継ぎページは消さない）。
    /// busy: 走っている（pid が生きている・動いているタスクがある）なら外さない
    public func removeTanto(id: String, busy: Bool) throws {
        let list = try loadTanto()
        guard let t = list.first(where: { $0.id == id }) else { throw TantoEditError.notFound(id) }
        if busy { throw TantoEditError.running(t.name) }
        let order = FolderRules.order(tantos: list, folders: loadFolders())
        try editTantoJSON { list in list.removeAll { $0["id"] as? String == id } }
        // 最後の1人が抜けたフォルダも並びに残す
        try saveFolders(order)
    }
}
