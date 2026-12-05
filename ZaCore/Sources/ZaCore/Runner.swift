import Foundation
import Darwin

/// runner.sh を座から切り離して起こす（新しいセッション・標準入出力は /dev/null）。
/// 座が終わっても入れ替わっても、runner と claude は走り続ける。
public enum RunnerLauncher {
    public struct Job {
        public var runner: String
        public var key: String
        public var workdir: String
        public var rules: [String]
        public var request: String
        public var config: ZaConfig
        public var newSession: Bool = false
        /// モデルの上書き（タスクの作業者は sonnet）。nil なら設定の model（既定 opus）
        public var model: String? = nil
        /// タスクの作業者からの知らせとして渡す（タスクの番号）。runner が za-request に from:task を残す
        public var fromTask: Int? = nil
        /// iPhone から中継を通って届いた依頼として渡す。runner が za-request に from:iphone を残す
        public var fromPhone = false

        public init(runner: String, key: String, workdir: String, rules: [String], request: String,
                    config: ZaConfig, newSession: Bool = false, model: String? = nil) {
            self.runner = runner; self.key = key; self.workdir = workdir; self.rules = rules
            self.request = request; self.config = config; self.newSession = newSession; self.model = model
        }

        public var arguments: [String] {
            [runner, key, ZaPaths.expand(workdir)] + rules + ["--", request]
        }

        public func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
            var env = base
            env["ZA_STATE_DIR"] = config.stateURL.path
            env["ZA_VAULT"] = config.vaultURL.path
            env["ZA_CLAUDE"] = config.claudeExpanded
            env["ZA_MODEL"] = model ?? config.model ?? "opus"
            if config.chrome == true { env["ZA_CHROME"] = "1" } else { env.removeValue(forKey: "ZA_CHROME") }
            if newSession { env["ZA_NEW"] = "1" } else { env.removeValue(forKey: "ZA_NEW") }
            if let n = fromTask {
                env["ZA_FROM"] = "task"; env["ZA_FROM_TASK"] = String(n)
            } else if fromPhone {
                env["ZA_FROM"] = "iphone"; env.removeValue(forKey: "ZA_FROM_TASK")
            } else {
                env.removeValue(forKey: "ZA_FROM"); env.removeValue(forKey: "ZA_FROM_TASK")
            }
            return env
        }
    }

    public enum LaunchError: Error { case spawn(Int32) }

    /// 起こした runner の pid を返す（runner は自分で `<キー>.pid` を置く）
    @discardableResult
    public static func launch(_ job: Job) throws -> pid_t {
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)

        let args = ["/bin/bash"] + job.arguments
        let env = job.environment().map { "\($0.key)=\($0.value)" }
        var cargs = args.map { strdup($0) } + [nil]
        var cenv = env.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, "/bin/bash", &fa, &attr, &cargs, &cenv)
        guard rc == 0 else { throw LaunchError.spawn(rc) }
        // 子が終わったら刈り取る（座が先に終われば launchd が引き取る）
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        return pid
    }
}

/// `<stateDir>/<キー>.pid` の生き死に
public enum PidFile {
    public static func url(stateDir: URL, key: String) -> URL { stateDir.appendingPathComponent("\(key).pid") }

    public static func pid(stateDir: URL, key: String) -> pid_t? {
        guard let s = try? String(contentsOf: url(stateDir: stateDir, key: key), encoding: .utf8),
              let first = s.split(whereSeparator: \.isWhitespace).first, let p = Int32(first) else { return nil }
        return p
    }

    public static func isAlive(stateDir: URL, key: String) -> Bool {
        guard let p = pid(stateDir: stateDir, key: key), p > 1 else { return false }
        return processAlive(p)
    }

    public static func processAlive(_ p: pid_t) -> Bool {
        if kill(p, 0) == 0 { return true }
        return errno == EPERM
    }
}

/// jsonl を追いかけて読む（書き足された分の、行が閉じたところまで）
public final class JsonlTail {
    public let url: URL
    private var offset: UInt64 = 0
    private var pending = Data()

    public init(url: URL) { self.url = url }

    /// 新しく閉じた行。ファイルが縮んでいたら（作り直し）最初から読み直し、reset を true で返す
    public func poll() -> (lines: [String], reset: Bool) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return ([], false) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var reset = false
        if size < offset { offset = 0; pending = Data(); reset = true }
        guard size > offset else { return ([], reset) }
        try? h.seek(toOffset: offset)
        let data = (try? h.readToEnd()) ?? Data()
        offset += UInt64(data.count)
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            let lineData = pending[pending.startIndex..<nl]
            if let s = String(data: lineData, encoding: .utf8) { lines.append(s) }
            pending.removeSubrange(pending.startIndex...nl)
        }
        return (lines, reset)
    }
}
