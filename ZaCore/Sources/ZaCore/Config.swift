import Foundation

/// `~/.config/za/config.json`。個人の在りか（vault・Team ID など）はリポジトリに書かず、すべてここから読む。
public struct ZaConfig: Codable, Equatable {
    /// vault の根（メモ帳が読み書きする Markdown の置き場）
    public var vaultRoot: String
    /// 担当の決まりの置き場（vault の `.claude/leaders`）
    public var rulesDir: String
    /// 出来事（jsonl）・会話 id・pid の置き場。既定 `~/.local/state/app-leader`
    public var stateDir: String
    /// claude の在りか
    public var claudePath: String
    /// runner.sh の在りか（省略時はアプリに同梱のもの）
    public var runnerPath: String?
    /// ヘスティアの見出しの「〇〇 を開く」で開くページ（vault からの相対）
    public var hestiaPage: String?
    /// 新しいページを作るフォルダ（vault からの相対・既定 `me`）
    public var newPageDir: String?
    /// 使うモデル（既定 opus）
    public var model: String?
    /// 起こす claude に Claude in Chrome 拡張を使わせる（既定 false）
    public var chrome: Bool?

    public init(vaultRoot: String, rulesDir: String, stateDir: String = "~/.local/state/app-leader",
                claudePath: String, runnerPath: String? = nil, hestiaPage: String? = nil,
                newPageDir: String? = nil, model: String? = nil, chrome: Bool? = nil) {
        self.vaultRoot = vaultRoot; self.rulesDir = rulesDir; self.stateDir = stateDir
        self.claudePath = claudePath; self.runnerPath = runnerPath; self.hestiaPage = hestiaPage
        self.newPageDir = newPageDir; self.model = model; self.chrome = chrome
    }

    public var vaultURL: URL { URL(fileURLWithPath: ZaPaths.expand(vaultRoot)) }
    public var rulesURL: URL { URL(fileURLWithPath: ZaPaths.expand(rulesDir)) }
    public var stateURL: URL { URL(fileURLWithPath: ZaPaths.expand(stateDir)) }
    public var claudeExpanded: String { ZaPaths.expand(claudePath) }
    public var newPageFolder: String { newPageDir ?? "me" }
}

/// 担当（`~/.config/za/tanto.json` の1項目）。ヘスティア本人はここに入れない。
public struct Tanto: Codable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var workdir: String
    public var rules: [String]
    public var handoff: String?
    /// 左の一覧のフォルダ（1段だけ・無ければフォルダの外）。並び順と空のフォルダは folders.json（Folders.swift）
    public var folder: String?

    public init(id: String, name: String, workdir: String, rules: [String], handoff: String? = nil, folder: String? = nil) {
        self.id = id; self.name = name; self.workdir = workdir; self.rules = rules; self.handoff = handoff; self.folder = folder
    }

    /// runner に渡す決まりのファイル。作りたての担当（`_new.md`）が自分の `<id>.md` を作っていたら、そちらに差し替える。
    public func effectiveRules(rulesDir: URL, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        let own = rulesDir.appendingPathComponent("\(id).md").path
        var list = rules
        if list.contains("_new.md") && fileExists(own) {
            list = list.map { $0 == "_new.md" ? "\(id).md" : $0 }
        }
        return list.map { r in
            let e = ZaPaths.expand(r)
            return e.hasPrefix("/") ? e : rulesDir.appendingPathComponent(r).path
        }
    }

    /// 名前から id を作る（英数ならそのまま小文字に・日本語なら tanto-<短い乱数>）
    public static func makeID(name: String, existing: Set<String>) -> String {
        let ascii = name.lowercased().map { c -> Character in
            (c.isASCII && (c.isLetter || c.isNumber)) ? c : "-"
        }
        var base = String(ascii).split(separator: "-").joined(separator: "-")
        if base.isEmpty || base.count < name.count / 2 {
            base = "tanto-" + UUID().uuidString.prefix(6).lowercased()
        }
        var id = base; var n = 2
        while existing.contains(id) || id == "hestia" { id = "\(base)-\(n)"; n += 1 }
        return id
    }
}

public enum ZaPaths {
    /// 設定の置き場。`ZA_CONFIG_DIR` で差し替えられる（テスト・make snap 用）
    public static func configDir(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let d = env["ZA_CONFIG_DIR"], !d.isEmpty { return URL(fileURLWithPath: expand(d)) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/za")
    }

    public static func expand(_ s: String) -> String {
        if s == "~" { return NSHomeDirectory() }
        if s.hasPrefix("~/") { return NSHomeDirectory() + String(s.dropFirst(1)) }
        return s
    }
}

public enum ConfigError: Error, CustomStringConvertible {
    case missing(String)
    case broken(String, Error)
    public var description: String {
        switch self {
        case .missing(let p): return "設定がありません: \(p)"
        case .broken(let p, let e): return "設定が読めません: \(p)（\(e)）"
        }
    }
}

public struct ConfigStore {
    public let dir: URL
    public init(dir: URL = ZaPaths.configDir()) { self.dir = dir }

    public var configURL: URL { dir.appendingPathComponent("config.json") }
    public var tantoURL: URL { dir.appendingPathComponent("tanto.json") }
    public var queueDir: URL { dir.appendingPathComponent("queue") }
    public var threadsURL: URL { dir.appendingPathComponent("hestia-threads.json") }
    public var memoStateURL: URL { dir.appendingPathComponent("memo.json") }
    /// タスクの一覧（`tasks/<担当id>.json`）
    public var tasksDir: URL { dir.appendingPathComponent("tasks") }
    /// runner の起こし依頼（`launch/<時刻>-<キー>.json`・za-task が書き、座が受け取って起こす）
    public var launchDir: URL { dir.appendingPathComponent("launch") }

    public func loadConfig() throws -> ZaConfig {
        try load(ZaConfig.self, configURL)
    }

    public func loadTanto() throws -> [Tanto] {
        guard FileManager.default.fileExists(atPath: tantoURL.path) else { return [] }
        return try load([Tanto].self, tantoURL)
    }

    /// 担当を1件足す。ほかの項目は読み直したものをそのまま書き戻す（担当自身が workdir を直していることがあるため。
    /// 座の知らない項目も落とさない）
    public func appendTanto(_ t: Tanto) throws {
        let enc = JSONEncoder()
        guard let item = try JSONSerialization.jsonObject(with: enc.encode(t)) as? [String: Any] else { return }
        try editTantoJSON { $0.append(item) }
    }

    private func load<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ConfigError.missing(url.path) }
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: url)) }
        catch { throw ConfigError.broken(url.path, error) }
    }
}

enum JSONIO {
    static func write<T: Encodable>(_ v: T, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(v).write(to: url, options: .atomic)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: d)
    }
}
