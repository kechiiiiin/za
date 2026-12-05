import SwiftUI
import AppKit
import UserNotifications
import ZaCore

/// 左で選んでいる相手
enum Selection: Equatable, Hashable {
    case hestia(String)   // ヘスティアの会話キー
    case tanto(String)    // 担当 id
}

/// 1つの会話キーの jsonl を追いかける
final class Feed {
    let key: String
    let tail: JsonlTail
    var transcript: Transcript
    var alive = false
    /// 座が runner を起こした時刻（pid ファイルが現れるまでの間も「走っている」と見なす）
    var launchedAt: Date?
    var lastState: TantoState?

    init(key: String, url: URL) {
        self.key = key
        tail = JsonlTail(url: url)
        transcript = Transcript()
    }

    func poll() -> Bool {
        let r = tail.poll()
        if r.reset { transcript = Transcript() }
        for l in r.lines { transcript.ingest(line: l) }
        return !r.lines.isEmpty || r.reset
    }
}

/// 名前を聞く小窓（＋担当を足す・新しいページ）
struct AskRequest: Identifiable {
    let id = UUID()
    let label: String
    let okTitle: String
    let done: (String) -> Void
}

@MainActor
final class AppModel: ObservableObject {
    let config: ZaConfig
    let store: ConfigStore
    let queue: RequestQueue
    let inbox: Inbox
    let threadStore: HestiaThreadStore
    let clock: () -> Date
    let aliveOverride: ((String) -> Bool)?
    let runnerPath: String

    @Published var tantos: [Tanto] = []
    @Published var threads: [HestiaThread] = []
    @Published var selection: Selection
    @Published var now: Date
    @Published var expandedWorkers: Set<String> = []
    @Published var expandedTools: Set<String> = []
    @Published var expandedToolGroups: Set<String> = []
    @Published var drafts: [String: String] = [:]
    @Published var attachments: [String: [URL]] = [:]
    @Published var ask: AskRequest?
    @Published var notice: String?
    /// 送った直後、runner が za-request を書くまでの仮の吹き出し（現れたら消える。二重に出さない）
    @Published var pendingRequest: [String: String] = [:]
    /// pendingRequest が「走っている最中に受け箱へ送った」ものなら true（「次の区切りで渡します」を出す）
    @Published var pendingViaInbox: [String: Bool] = [:]
    /// 何か読み直したら増やす（画面を描き直す合図）
    @Published var revision = 0

    private var feeds: [String: Feed] = [:]
    private var timer: Timer?
    private var tantoMtime: Date?
    private var notifyEnabled = false
    private var pendingTurn: [String: Int] = [:]
    /// 受け箱に送ったとき（走っている最中）の、送った時点の injectedCount（これより増えたら仮の吹き出しを消す）
    private var pendingInjectedBaseline: [String: Int] = [:]
    private var lastPollAt: Date = .distantPast
    var statusFile: URL?
    var onStateChange: ((String, TantoState) -> Void)?

    init(config: ZaConfig, store: ConfigStore, clock: @escaping () -> Date = Date.init,
         aliveOverride: ((String) -> Bool)? = nil, runnerPath: String) {
        self.config = config
        self.store = store
        self.queue = RequestQueue(dir: store.queueDir)
        self.inbox = Inbox(stateDir: config.stateURL)
        self.threadStore = HestiaThreadStore(url: store.threadsURL)
        self.clock = clock
        self.aliveOverride = aliveOverride
        self.runnerPath = runnerPath
        self.now = clock()
        self.selection = .tanto("")
        reloadTantos()
        threads = threadStore.load()
        if threads.isEmpty, let t = try? threadStore.create(now: now) { threads = [t] }
        selection = tantos.first.map { .tanto($0.id) } ?? .hestia(threads[0].key)
        poll(initial: true)
    }

    // MARK: - 定期の読み直し

    func start(notifications: Bool) {
        notifyEnabled = notifications
        if notifications {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// 走っている間は 0.3秒ごとに読み直す（文が流れるのを追いかける）。走っていなければ 1秒のまま
    private func tick() {
        let n = clock()
        let anyRunning = allKeys.contains { feeds[$0]?.alive == true || feeds[$0]?.lastState?.isRunning == true }
        guard anyRunning || n.timeIntervalSince(lastPollAt) >= 1 else { return }
        lastPollAt = n
        poll(initial: false)
    }

    var allKeys: [String] { tantos.map(\.id) + threads.map(\.key) }

    func feed(_ key: String) -> Feed {
        if let f = feeds[key] { return f }
        let f = Feed(key: key, url: config.stateURL.appendingPathComponent("\(key).jsonl"))
        feeds[key] = f
        return f
    }

    func poll(initial: Bool) {
        now = clock()
        if !initial, Int(now.timeIntervalSince1970) % 5 == 0 { reloadTantos() }
        var changed = false
        for key in allKeys {
            let f = feed(key)
            if f.poll() { changed = true }
            f.alive = isAlive(key)
            if let pt = pendingTurn[key], f.transcript.turn > pt {
                pendingRequest[key] = nil
                pendingViaInbox[key] = nil
                pendingTurn[key] = nil
            }
            if let base = pendingInjectedBaseline[key], f.transcript.injectedCount > base {
                pendingRequest[key] = nil
                pendingViaInbox[key] = nil
                pendingInjectedBaseline[key] = nil
            }
            let s = state(key)
            if let prev = f.lastState, prev != s { stateChanged(key, from: prev, to: s) }
            f.lastState = s
            if !initial { dispatchQueueIfReady(key, state: s) }
        }
        if changed { revision += 1 }
        writeStatusFile()
    }

    private func isAlive(_ key: String) -> Bool {
        if let aliveOverride { return aliveOverride(key) }
        if PidFile.isAlive(stateDir: config.stateURL, key: key) { return true }
        if let l = feeds[key]?.launchedAt, now.timeIntervalSince(l) < 8 { return true }
        return false
    }

    func reloadTantos() {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: store.tantoURL.path))?[.modificationDate] as? Date
        guard mtime != tantoMtime || tantos.isEmpty else { return }
        tantoMtime = mtime
        if let list = try? store.loadTanto() { tantos = list }
    }

    // MARK: - 状態

    func state(_ key: String) -> TantoState {
        let f = feed(key)
        return StateRules.state(of: f.transcript, pidAlive: f.alive, now: now)
    }

    func transcript(_ key: String) -> Transcript { feed(key).transcript }
    func alive(_ key: String) -> Bool { feed(key).alive }

    var hestiaState: TantoState {
        let states = threads.map { state($0.key) }
        if let r = states.first(where: { $0.isRunning }) { return r }
        if let w = states.first(where: { $0.isWaiting }) { return w }
        return .idle
    }

    var usageToday: Double { Usage.today(allKeys.map { transcript($0) }, now: now) }

    var currentKey: String {
        switch selection {
        case .hestia(let k): return k
        case .tanto(let id): return id
        }
    }

    var isHestia: Bool { if case .hestia = selection { return true } else { return false } }
    var currentTanto: Tanto? { if case .tanto(let id) = selection { return tantos.first { $0.id == id } } else { return nil } }
    var currentThread: HestiaThread? { if case .hestia(let k) = selection { return threads.first { $0.key == k } } else { return nil } }

    var sortedTantos: [(Tanto, TantoState)] {
        tantos.map { ($0, state($0.id)) }
            .enumerated()
            .sorted { a, b in
                let ga = StateRules.group(a.element.1), gb = StateRules.group(b.element.1)
                return ga != gb ? ga < gb : a.offset < b.offset
            }.map(\.element)
    }

    // MARK: - 依頼

    func send() {
        let key = currentKey
        let text = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments[key] ?? []
        guard !text.isEmpty || !files.isEmpty else { return }
        var body = text
        if !files.isEmpty {
            body += (body.isEmpty ? "" : "\n\n") + files.map { "添付: \($0.path)" }.joined(separator: "\n")
        }
        drafts[key] = ""
        attachments[key] = []
        if isHestia {
            threads = (try? threadStore.touch(key, message: text.isEmpty ? "スクショ" : text, now: now)) ?? threads
        }
        if busy(key) {
            do {
                try inbox.add(key, text: body, at: now)
                pendingRequest[key] = body
                pendingViaInbox[key] = true
                pendingInjectedBaseline[key] = feed(key).transcript.injectedCount
            } catch { notice = "受け箱に書けません: \(error)" }
            revision += 1
            return
        }
        pendingRequest[key] = body
        pendingViaInbox[key] = false
        pendingTurn[key] = feed(key).transcript.turn
        launch(key, body)
    }

    func queued(_ key: String) -> [QueuedRequest] { queue.items(key) }
    /// 受け箱に残っている（まだフックに拾われていない）件数
    func inboxCount(_ key: String) -> Int { inbox.pendingCount(key) }

    func cancelQueued(_ key: String, _ id: String) {
        try? queue.remove(key, id: id)
        revision += 1
    }

    /// 走っている（または起こしたばかりで pid がまだ見えない）
    func busy(_ key: String) -> Bool { state(key).isRunning || feed(key).alive }

    private func dispatchQueueIfReady(_ key: String, state s: TantoState) {
        guard StateRules.canDispatchQueue(s), !feed(key).alive, !queue.items(key).isEmpty,
              let next = try? queue.popFirst(key) else { return }
        launch(key, next.text)
    }

    func launch(_ key: String, _ body: String) {
        let workdir: String
        let rules: [String]
        if let t = tantos.first(where: { $0.id == key }) {
            workdir = t.workdir
            rules = t.effectiveRules(rulesDir: config.rulesURL)
        } else {
            workdir = config.vaultRoot   // ヘスティア本人: vault の AGENTS.md がそのまま効く
            rules = []
        }
        let job = RunnerLauncher.Job(runner: runnerPath, key: key, workdir: workdir, rules: rules,
                                     request: body, config: config)
        do {
            try FileManager.default.createDirectory(at: config.stateURL, withIntermediateDirectories: true)
            try RunnerLauncher.launch(job)
            feed(key).launchedAt = now
            feed(key).alive = true
            revision += 1
        } catch {
            notice = "runner を起こせませんでした: \(error)"
        }
    }

    /// 会話を始め直す（次の依頼から新しい会話。覚えは引き継ぎページから読み直す）
    func restart() {
        if isHestia { newThread(); return }
        let key = currentKey
        guard !busy(key) else { notice = "走っている間は始め直せません"; return }
        let dir = config.stateURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("\(key).new").path, contents: Data())
        let line = "{\"type\":\"za-restart\",\"at\":\"\(ZaTime.format(now))\"}\n"
        let url = dir.appendingPathComponent("\(key).jsonl")
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
        poll(initial: false)
    }

    func newThread() {
        if let t = try? threadStore.create(now: now) {
            threads = threadStore.load()
            selection = .hestia(t.key)
        }
    }

    func askNewTanto() {
        ask = AskRequest(label: "新しい担当の名前（例：確定申告、家計）", okTitle: "作る") { [weak self] name in
            self?.addTanto(name: name)
        }
    }

    func addTanto(name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let id = Tanto.makeID(name: n, existing: Set(tantos.map(\.id)))
        let t = Tanto(id: id, name: n, workdir: config.vaultRoot, rules: ["common.md", "_new.md"], handoff: nil)
        do {
            try store.appendTanto(t)
            tantoMtime = nil
            reloadTantos()
            selection = .tanto(id)
        } catch { notice = "tanto.json に足せませんでした: \(error)" }
    }

    // MARK: - 添付

    /// クリップボードの画像データ（png/tiff）を添付にする
    func attachImage(_ data: Data) {
        guard let image = NSImage(data: data) else { notice = "画像を読み込めませんでした"; return }
        saveAttachment(image)
    }

    /// Finder でコピー／ドロップした画像ファイルを（複数）添付にする
    func attachImageFiles(_ urls: [URL]) {
        for url in urls {
            guard let image = NSImage(contentsOf: url) else { notice = "画像を読み込めませんでした: \(url.lastPathComponent)"; continue }
            saveAttachment(image)
        }
    }

    /// 長辺が maxSide を超える画像は縮め、attachments/ に png で保存する（元ファイルは直接参照しない）
    private func saveAttachment(_ image: NSImage, maxSide: CGFloat = 3000) {
        let dir = config.stateURL.appendingPathComponent("attachments")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UUID().uuidString.lowercased()).png")
        guard let png = Self.pngData(for: image, maxSide: maxSide) else { notice = "画像を保存できませんでした"; return }
        do {
            try png.write(to: url)
            attachments[currentKey, default: []].append(url)
        } catch { notice = "画像を保存できませんでした: \(error)" }
    }

    private static func pngData(for image: NSImage, maxSide: CGFloat) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        guard w > 0, h > 0 else { return rep.representation(using: .png, properties: [:]) }
        let scale = max(w, h) > maxSide ? maxSide / max(w, h) : 1
        guard scale < 1 else { return rep.representation(using: .png, properties: [:]) }
        let newSize = NSSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        guard let cg = rep.cgImage else { return rep.representation(using: .png, properties: [:]) }
        let resized = NSImage(size: newSize)
        resized.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: cg, size: .zero).draw(in: NSRect(origin: .zero, size: newSize))
        resized.unlockFocus()
        guard let tiff2 = resized.tiffRepresentation, let rep2 = NSBitmapImageRep(data: tiff2) else {
            return rep.representation(using: .png, properties: [:])
        }
        return rep2.representation(using: .png, properties: [:])
    }

    func removeAttachment(_ url: URL) {
        attachments[currentKey]?.removeAll { $0 == url }
    }

    // MARK: - 知らせ

    private func stateChanged(_ key: String, from: TantoState, to: TantoState) {
        onStateChange?(key, to)
        guard notifyEnabled, from.isRunning, !NSApp.isActive else { return }
        let name = tantos.first { $0.id == key }?.name ?? "ヘスティア"
        let body: String
        switch to {
        case .waiting(let w): body = "確認待ち: \(w)"
        case .done(let w, _): body = "済み: \(w)"
        default: return
        }
        let c = UNMutableNotificationContent()
        c.title = name
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    private func writeStatusFile() {
        guard let statusFile else { return }
        var o: [String: String] = [:]
        for k in allKeys { o[k] = state(k).code }
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) {
            try? d.write(to: statusFile, options: .atomic)
        }
    }
}
