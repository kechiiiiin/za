import Foundation

/// 「runner を起こしてほしい」依頼（`~/.config/za/launch/<時刻>-<キー>.json`）。
///
/// 指示役（claude）の Bash は Claude Code の sandbox の中にあり、そこから起こした runner → claude も
/// sandbox を引き継いで API に繋がらない。そのため za-task（new／finished）は runner を直接起こさず、
/// この依頼ファイルを書くだけにする。座（sandbox の外）が見張って受け取り、利用者の依頼と同じ経路
/// （RunnerLauncher）で切り離して起こす。座が閉じている間は溜まり、開いたときに起こす。
public struct LaunchRequest: Codable, Equatable {
    /// 会話キー（担当 id・`<担当>-t<番号>`）
    public var key: String
    public var workdir: String
    /// 決まりのファイル（絶対パス）
    public var rules: [String]
    /// 依頼の本文
    public var request: String
    /// 使うモデル（nil なら設定の model）
    public var model: String?
    /// 会話を新しく始める（タスクの作り始め）
    public var newSession: Bool
    /// 送り手。"task" ならタスクの作業者からの知らせ（会話では利用者の吹き出しと分けて出す）・
    /// "iphone" なら iPhone から中継を通って届いた依頼（会話に「iPhone から」の印）
    public var from: String?
    /// from が "task" のときのタスクの番号
    public var task: Int?
    public var created: Date?

    public init(key: String, workdir: String, rules: [String], request: String, model: String? = nil,
                newSession: Bool = false, from: String? = nil, task: Int? = nil, created: Date? = nil) {
        self.key = key; self.workdir = workdir; self.rules = rules; self.request = request; self.model = model
        self.newSession = newSession; self.from = from; self.task = task; self.created = created
    }

    public var isFromTask: Bool { from == "task" }
    public var isFromPhone: Bool { from == "iphone" }
}

/// 起こし依頼の置き場。書くのはふだん scripts/za-task（python）で、同じ形をここでも書ける（テスト用）
public struct LaunchRequestStore {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }

    /// 原子的に書く（`.` で始まる一時名で書いて rename）。名前は時刻順に並ぶ
    @discardableResult
    public func write(_ r: LaunchRequest, at: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeKey = r.key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        let name = "\(Inbox.stamp(at))-\(String(safeKey))-\(UUID().uuidString.prefix(8).lowercased()).json"
        let final = dir.appendingPathComponent(name)
        let tmp = dir.appendingPathComponent(".\(name).tmp")
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(r).write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: final)
        return final
    }

    /// 溜まっている依頼（古い順）。読めないファイルは broken として返す（座が脇へ寄せる）
    public func pending() -> [(url: URL, request: LaunchRequest?)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted().map { n in
            let u = dir.appendingPathComponent(n)
            return (u, (try? Data(contentsOf: u)).flatMap { try? dec.decode(LaunchRequest.self, from: $0) })
        }
    }

    public func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// 起こせなかった・読めなかった依頼を `failed/` へ寄せる（同じものを何度も試さない）
    public func setAside(_ url: URL) {
        let failed = dir.appendingPathComponent("failed")
        try? FileManager.default.createDirectory(at: failed, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: url, to: failed.appendingPathComponent(url.lastPathComponent))
    }
}

/// 起こし依頼を受け取ったときの扱い（座の見張りが1件ずつ呼ぶ）。
/// 走っている最中のキーなら受け箱へ（送り手の区別を残す）、そうでなければ runner を切り離して起こす。
public enum LaunchDispatch {
    public enum Outcome: Equatable { case launched, inbox, failed(String) }

    public static func handle(_ r: LaunchRequest, config: ZaConfig, runner: String, inbox: Inbox,
                              busy: (String) -> Bool,
                              launch: (RunnerLauncher.Job) throws -> Void = { try RunnerLauncher.launch($0) },
                              now: Date = Date()) -> Outcome {
        if busy(r.key) {
            do {
                try inbox.add(r.key, text: r.request, at: now, fromTask: r.isFromTask ? (r.task ?? 0) : nil,
                              fromPhone: r.isFromPhone)
                return .inbox
            } catch { return .failed("受け箱に書けません: \(error)") }
        }
        var job = RunnerLauncher.Job(runner: runner, key: r.key, workdir: r.workdir, rules: r.rules,
                                     request: r.request, config: config, newSession: r.newSession, model: r.model)
        if r.isFromTask { job.fromTask = r.task ?? 0 }
        job.fromPhone = r.isFromPhone
        do {
            try FileManager.default.createDirectory(at: config.stateURL, withIntermediateDirectories: true)
            try launch(job)
            return .launched
        } catch { return .failed("runner を起こせませんでした: \(error)") }
    }
}
