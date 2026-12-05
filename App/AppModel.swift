import SwiftUI
import AppKit
import UserNotifications
import ZaCore

/// 左で選んでいる相手
enum Selection: Equatable, Hashable {
    case hestia(String)   // ヘスティアの会話キー
    case tanto(String)    // 担当 id
    case task(String)     // タスクの会話キー（<担当id>-t<番号>）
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
    /// 欄に最初から入れておく文字（名前を変えるとき）
    var initial: String = ""
    let done: (String) -> Void
}

/// 確かめの小窓（担当を外す・フォルダを消す）
struct ConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let okTitle: String
    let done: () -> Void
}

@MainActor
final class AppModel: ObservableObject {
    let config: ZaConfig
    let store: ConfigStore
    let queue: RequestQueue
    let inbox: Inbox
    let threadStore: HestiaThreadStore
    let taskStore: TaskStore
    let launchStore: LaunchRequestStore
    let clock: () -> Date
    let aliveOverride: ((String) -> Bool)?
    let runnerPath: String
    /// たたんだフォルダを覚える先（make snap では nil ＝覚えない）
    let foldDefaults: UserDefaults?
    static let foldKey = "collapsedFolders"

    @Published var tantos: [Tanto] = []
    @Published var threads: [HestiaThread] = []
    /// 担当ごとのタスク（tasks/<担当id>.json）
    @Published var tasks: [String: [TaskRecord]] = [:]
    @Published var selection: Selection
    @Published var now: Date
    @Published var expandedWorkers: Set<String> = []
    @Published var expandedTools: Set<String> = []
    @Published var expandedToolGroups: Set<String> = []
    @Published var drafts: [String: String] = [:]
    @Published var attachments: [String: [URL]] = [:]
    @Published var ask: AskRequest?
    @Published var confirm: ConfirmRequest?
    /// フォルダの並び（folders.json。tanto.json にだけ出てくるフォルダは sections が後ろに足す）
    @Published var folders: [String] = []
    /// たたんでいるフォルダ（UserDefaults に覚える）
    @Published var collapsedFolders: Set<String> = []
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
    private var taskMtimes: [String: Date] = [:]
    private var lastTaskPhase: [String: TaskPhase] = [:]
    private var strandedSince: [String: Date] = [:]
    private var notifyEnabled = false
    private var pendingTurn: [String: Int] = [:]
    /// 受け箱に送ったとき（走っている最中）の、送った時点の injectedCount（これより増えたら仮の吹き出しを消す）
    private var pendingInjectedBaseline: [String: Int] = [:]
    private var lastPollAt: Date = .distantPast
    var statusFile: URL?
    var onStateChange: ((String, TantoState) -> Void)?
    /// 中継（iPhone）との行き来。relay.json があるときだけ
    private(set) var relay: RelaySync?

    init(config: ZaConfig, store: ConfigStore, clock: @escaping () -> Date = Date.init,
         aliveOverride: ((String) -> Bool)? = nil, runnerPath: String, foldDefaults: UserDefaults? = .standard) {
        self.config = config
        self.store = store
        self.queue = RequestQueue(dir: store.queueDir)
        self.inbox = Inbox(stateDir: config.stateURL)
        self.threadStore = HestiaThreadStore(url: store.threadsURL)
        self.taskStore = TaskStore(dir: store.tasksDir)
        self.launchStore = LaunchRequestStore(dir: store.launchDir)
        self.clock = clock
        self.aliveOverride = aliveOverride
        self.runnerPath = runnerPath
        self.foldDefaults = foldDefaults
        self.collapsedFolders = Set(foldDefaults?.stringArray(forKey: Self.foldKey) ?? [])
        self.now = clock()
        self.selection = .tanto("")
        reloadTantos()
        reloadTasks()
        threads = threadStore.load()
        if threads.isEmpty, let t = try? threadStore.create(now: now) { threads = [t] }
        selection = tantos.first.map { .tanto($0.id) } ?? .hestia(threads[0].key)
        if let s = store.loadRelay(), let t = HTTPRelayTransport(settings: s) {
            relay = RelaySync(transport: t, handledURL: store.relayHandledURL,
                              attachmentsDir: config.stateURL.appendingPathComponent("attachments"))
        }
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
        relayTick(n)
        guard anyRunning || n.timeIntervalSince(lastPollAt) >= 1 else { return }
        lastPollAt = n
        poll(initial: false)
    }

    // MARK: - 中継（iPhone）

    /// 数秒ごとに中継と行き来する（背景で・失敗したら間隔を空けてやり直す。座の画面は待たせない）
    private func relayTick(_ n: Date) {
        guard let relay, relay.isDue(n) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await relay.run(now: n, snapshot: { self.relaySnapshot() }, deliver: { self.deliverFromPhone($0) })
        }
    }

    /// 中継に写すもの: 担当だけ（ヘスティア本人の会話・タスクの会話は写さない）
    func relaySnapshot() -> RelaySync.Snapshot {
        var convs: [String: [RelayItem]] = [:]
        // フォルダの並び順に並べて送る（iPhone は出てくる順にフォルダをまとめる）
        let list = sections.flatMap(\.tantos).map { t -> RelayTanto in
            let tr = transcript(t.id)
            convs[t.id] = RelayMirror.items(tr, now: now, pidAlive: alive(t.id))
            return RelayMirror.tanto(t, state: state(t.id), runningTasks: runningTaskCount(t.id), transcript: tr)
        }
        return RelaySync.Snapshot(tantos: list, convs: convs)
    }

    /// iPhone からの依頼を、入力欄から送ったのと同じ経路で渡す（走っていれば受け箱・止まっていれば同じ会話で起こす）
    func deliverFromPhone(_ r: RelayRequest) -> Bool {
        guard let t = tantos.first(where: { $0.id == r.tantoID }) else { return false }
        let req = LaunchRequest(key: t.id, workdir: t.workdir, rules: t.effectiveRules(rulesDir: config.rulesURL),
                                request: r.text, from: "iphone", created: now)
        switch LaunchDispatch.handle(req, config: config, runner: runnerPath, inbox: inbox,
                                     busy: { [unowned self] in self.busy($0) }, now: now) {
        case .launched:
            feed(t.id).launchedAt = now
            feed(t.id).alive = true
            revision += 1
            return true
        case .inbox:
            revision += 1
            return true
        case .failed(let why):
            notice = why
            return false
        }
    }

    var allKeys: [String] { tantos.map(\.id) + threads.map(\.key) + taskKeys }

    /// 追いかけるタスクのキー（2日以内に作ったもの・走っているもの・選んでいるもの）
    var taskKeys: [String] {
        tasks.values.flatMap { $0 }.filter { r in
            now.timeIntervalSince(r.created) < 2 * 86400 || feeds[r.key]?.alive == true || selection == .task(r.key)
        }.map(\.key)
    }

    func feed(_ key: String) -> Feed {
        if let f = feeds[key] { return f }
        let f = Feed(key: key, url: config.stateURL.appendingPathComponent("\(key).jsonl"))
        feeds[key] = f
        return f
    }

    func poll(initial: Bool) {
        now = clock()
        if !initial, Int(now.timeIntervalSince1970) % 5 == 0 { reloadTantos() }
        if !initial { reloadTasks() }
        if !initial { rescueStrandedInbox(); takeLaunchRequests() }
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
            if let r = taskRecord(key) {
                let p = taskPhase(r)
                if let prev = lastTaskPhase[key], prev.isWorking, !p.isWorking { taskEnded(r, p) }
                lastTaskPhase[key] = p
                f.lastState = state(key)
                continue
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
        let f = store.loadFolders()
        if f != folders { folders = f }
        guard mtime != tantoMtime || tantos.isEmpty else { return }
        tantoMtime = mtime
        if let list = try? store.loadTanto() { tantos = list }
    }

    /// tasks/*.json を読み直す（変わったファイルだけ）
    func reloadTasks() {
        let fm = FileManager.default
        var changed = false
        var next = tasks
        let ids = Set(tantos.map(\.id))
        for id in ids {
            let url = taskStore.url(id)
            let m = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            if m == nil { if next[id] != nil { next[id] = nil; changed = true }; continue }
            guard m != taskMtimes[id] || next[id] == nil else { continue }
            taskMtimes[id] = m
            next[id] = taskStore.load(id)
            changed = true
        }
        for id in next.keys where !ids.contains(id) { next[id] = nil; changed = true }
        if changed { tasks = next }
    }

    // MARK: - 起こし依頼（za-task が書く・runner を起こすのはいつも座）

    /// `launch/*.json` を古い順に受け取る。走っている最中のキーなら受け箱へ（送り手の区別つき）、
    /// そうでなければ利用者の依頼と同じ経路で runner を切り離して起こし、ファイルを消す
    func takeLaunchRequests() {
        let list = launchStore.pending()
        guard !list.isEmpty else { return }
        reloadTasks()   // 作ったばかりのタスクを先に知っておく（busy の判断・左の一覧）
        for (url, req) in list {
            guard let req else { launchStore.setAside(url); notice = "起こし依頼が読めません: \(url.lastPathComponent)"; continue }
            // 走っているかは pid を読み直して決める（前の読み直しの値は1秒古いことがある）
            let outcome = LaunchDispatch.handle(req, config: config, runner: runnerPath, inbox: inbox,
                                                busy: { [unowned self] in self.isAlive($0) }, now: now)
            switch outcome {
            case .launched:
                launchStore.remove(url)
                feed(req.key).launchedAt = now
                feed(req.key).alive = true
                revision += 1
            case .inbox:
                launchStore.remove(url)
                revision += 1
            case .failed(let why):
                launchStore.setAside(url)
                notice = why
            }
        }
    }

    /// 受け箱に置いたのに runner が拾わないまま止まった分（終わり際の行き違い）を、起こし依頼に戻す。
    /// 2秒続けて「走っていないのに残っている」ときだけ（起こしたばかりで pid がまだ無いのと区別する）
    private func rescueStrandedInbox() {
        for key in allKeys {
            let files = inbox.pendingFiles(key)
            guard !files.isEmpty, !isAlive(key) else { strandedSince[key] = nil; continue }
            guard let since = strandedSince[key] else { strandedSince[key] = now; continue }
            guard now.timeIntervalSince(since) >= 2 else { continue }
            strandedSince[key] = nil
            for f in files {
                let phone = Inbox.fromPhone(f.lastPathComponent)
                guard let (text, fromTask) = inbox.take(f) else { continue }
                if fromTask == nil, pendingRequest[key] != nil {
                    // 仮の吹き出しは、起こし直した依頼（za-request）が現れたら消す
                    pendingInjectedBaseline[key] = nil
                    pendingTurn[key] = feed(key).transcript.turn
                }
                var req = launchRequest(key, text, fromTask: fromTask)
                if phone && fromTask == nil { req.from = "iphone" }
                _ = try? launchStore.write(req, at: now)
            }
        }
    }

    /// 座の中から runner を起こすときと同じ中身の起こし依頼（受け箱の取り戻し用）
    private func launchRequest(_ key: String, _ body: String, fromTask: Int?) -> LaunchRequest {
        let p = launchParams(key)
        return LaunchRequest(key: key, workdir: p.workdir, rules: p.rules, request: body, model: p.model,
                             newSession: p.newSession, from: fromTask == nil ? nil : "task", task: fromTask, created: now)
    }

    // MARK: - タスク

    func taskRecord(_ key: String) -> TaskRecord? {
        for list in tasks.values { if let r = list.first(where: { $0.key == key }) { return r } }
        return nil
    }

    func taskPhase(_ r: TaskRecord) -> TaskPhase {
        let f = feed(r.key)
        return TaskRules.phase(of: f.transcript, pidAlive: f.alive, created: r.created, now: now)
    }

    /// 左の一覧に出すタスク（動いている＋済んで30分以内）
    func visibleTasks(_ tanto: String) -> [(TaskRecord, TaskPhase)] {
        (tasks[tanto] ?? []).filter { taskKeys.contains($0.key) }
            .map { ($0, taskPhase($0)) }
            .filter { TaskRules.isVisible($0.1, now: now) || selection == .task($0.0.key) }
    }

    func runningTaskCount(_ tanto: String) -> Int {
        (tasks[tanto] ?? []).filter { taskKeys.contains($0.key) && taskPhase($0).isWorking }.count
    }

    var currentTask: TaskRecord? { if case .task(let k) = selection { return taskRecord(k) } else { return nil } }

    private func taskEnded(_ r: TaskRecord, _ p: TaskPhase) {
        guard notifyEnabled, !NSApp.isActive else { return }
        let name = tantos.first { $0.id == r.parent }?.name ?? r.parent
        let c = UNMutableNotificationContent()
        c.title = "\(name)のタスク #\(r.number)"
        c.body = (p.code == "done" ? "済み: " : "中断: ") + r.title
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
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
        case .task(let k): return k
        }
    }

    var isHestia: Bool { if case .hestia = selection { return true } else { return false } }
    var currentTanto: Tanto? { if case .tanto(let id) = selection { return tantos.first { $0.id == id } } else { return nil } }
    var isTask: Bool { if case .task = selection { return true } else { return false } }
    var currentThread: HestiaThread? { if case .hestia(let k) = selection { return threads.first { $0.key == k } } else { return nil } }

    // MARK: - フォルダ（1段）

    /// 左の一覧: フォルダごと（folders.json の順・空のフォルダも）→ フォルダの外。中は tanto.json の順
    var sections: [TantoSection] { FolderRules.sections(tantos, folders: folders) }
    /// 名前のついたフォルダ（並び順）
    var folderNames: [String] { FolderRules.order(tantos: tantos, folders: folders) }

    /// 担当の群（0 確認待ち・1 動いている・2 そのほか）。バッジとたたんだ見出しの数に使う
    func group(_ t: Tanto) -> Int { TaskRules.group(state(t.id), runningTasks: runningTaskCount(t.id)) }

    /// たたんだフォルダの見出しに出す数
    func counts(_ s: TantoSection) -> FolderRules.Counts { FolderRules.counts(s.tantos.map { group($0) }) }

    func isCollapsed(_ folder: String) -> Bool { collapsedFolders.contains(folder) }

    func toggleFolder(_ folder: String) {
        if collapsedFolders.contains(folder) { collapsedFolders.remove(folder) } else { collapsedFolders.insert(folder) }
        saveFolds()
    }

    private func saveFolds() {
        foldDefaults?.set(collapsedFolders.sorted(), forKey: Self.foldKey)
    }

    /// tanto.json・folders.json を書き換えた後に読み直す
    private func reloadAfterEdit() {
        tantoMtime = nil
        reloadTantos()
        revision += 1
    }

    private func edit(_ what: String, _ body: () throws -> Void) {
        do { try body() } catch let e as TantoEditError { notice = e.description } catch { notice = "\(what): \(error)" }
        reloadAfterEdit()
    }

    /// 新しいフォルダ…（moving を渡すと、作ったフォルダへその担当を移す）
    func askNewFolder(moving tantoID: String? = nil) {
        ask = AskRequest(label: "新しいフォルダの名前（例：アプリ、ポッドキャスト）", okTitle: "作る") { [weak self] name in
            guard let self else { return }
            if let why = FolderRules.problem(name, existing: self.folderNames) { self.notice = why; return }
            self.edit("フォルダを作れませんでした") {
                if let tantoID { try self.store.setFolder(tantoID: tantoID, folder: name) }
                else { try self.store.createFolder(name) }
            }
        }
    }

    /// フォルダへ移す（nil でフォルダから出す）
    func moveTanto(_ id: String, to folder: String?) {
        edit("フォルダへ移せませんでした") { try store.setFolder(tantoID: id, folder: folder) }
    }

    // MARK: ドラッグでの並べ替え（左の一覧）

    /// 持ち上げているもの（担当 or フォルダ）。ヘスティアのスレッド・タスクの行は対象外
    enum SidebarDrag: Equatable { case tanto(String), folder(String) }
    /// 落とす先（線・ハイライトで示す）: 担当の手前／フォルダの見出し／「フォルダの外」の見出し
    enum SidebarDrop: Equatable { case beforeTanto(String), folder(String), outside }

    @Published var dragging: SidebarDrag?
    @Published var dropTarget: SidebarDrop?

    /// 持ち上げているものを、その先へ落とせるか
    func canDrop(_ target: SidebarDrop) -> Bool {
        switch (dragging, target) {
        case (.tanto, _): return true
        case (.folder, .folder), (.folder, .outside): return true
        default: return false
        }
    }

    /// 落とす。担当: 見出しへ＝そのフォルダの最後・「フォルダの外」へ＝外の最後・担当の手前へ＝そこへ並べ替え
    /// フォルダ: 別のフォルダの見出しへ＝その手前・「フォルダの外」へ＝最後
    func drop(on target: SidebarDrop) {
        defer { dragging = nil; dropTarget = nil }
        guard canDrop(target), let drag = dragging else { return }
        switch (drag, target) {
        case (.tanto(let id), .folder(let f)):
            edit("移せませんでした") { try store.placeTanto(id: id, folder: f, before: nil) }
        case (.tanto(let id), .outside):
            edit("移せませんでした") { try store.placeTanto(id: id, folder: nil, before: nil) }
        case (.tanto(let id), .beforeTanto(let other)):
            let f = tantos.first { $0.id == other }.flatMap { FolderRules.normalize($0.folder) }
            edit("並べ替えられませんでした") { try store.placeTanto(id: id, folder: f, before: other) }
        case (.folder(let name), .folder(let f)):
            if name != f { edit("並べ替えられませんでした") { try store.placeFolder(name, before: f) } }
        case (.folder(let name), .outside):
            edit("並べ替えられませんでした") { try store.placeFolder(name, before: nil) }
        default: break
        }
    }

    func askRenameFolder(_ old: String) {
        ask = AskRequest(label: "フォルダ「\(old)」の新しい名前", okTitle: "変える", initial: old) { [weak self] name in
            guard let self, FolderRules.normalize(name) != old else { return }
            self.edit("名前を変えられませんでした") { try self.store.renameFolder(old, to: name) }
            if let n = FolderRules.normalize(name), self.collapsedFolders.remove(old) != nil {
                self.collapsedFolders.insert(n); self.saveFolds()
            }
        }
    }

    func confirmDeleteFolder(_ name: String) {
        let n = tantos.filter { FolderRules.normalize($0.folder) == name }.count
        confirm = ConfirmRequest(
            title: "フォルダ「\(name)」を消します",
            message: n == 0 ? "空のフォルダです。" : "中の担当（\(n)）はフォルダの外へ出ます。担当は消えません。",
            okTitle: "消す") { [weak self] in
                guard let self else { return }
                self.edit("フォルダを消せませんでした") { try self.store.deleteFolder(name) }
                if self.collapsedFolders.remove(name) != nil { self.saveFolds() }
            }
    }

    // MARK: - 担当を外す

    /// 走っている（runner の pid が生きている・起こしたばかり・動いているタスクがある）担当は外さない
    func isBusyForRemoval(_ id: String) -> Bool {
        isAlive(id) || state(id).isRunning || runningTaskCount(id) > 0
    }

    func confirmRemoveTanto(_ id: String) {
        guard let t = tantos.first(where: { $0.id == id }) else { return }
        if isBusyForRemoval(id) { notice = TantoEditError.running(t.name).description; return }
        confirm = ConfirmRequest(
            title: "担当を外す",
            message: "「\(t.name)」を一覧から外します。会話の記録と引き継ぎページは残ります。",
            okTitle: "外す") { [weak self] in self?.removeTanto(id) }
    }

    /// tanto.json から外すだけ（jsonl・pid・タスク・引き継ぎページは消さない）
    func removeTanto(_ id: String) {
        let busy = isBusyForRemoval(id)   // 確かめている間に走り出したかもしれないので、もう一度見る
        var removed = false
        edit("担当を外せませんでした") { try store.removeTanto(id: id, busy: busy); removed = true }
        guard removed else { return }
        let gone: Bool = {
            switch selection {
            case .tanto(let k): return k == id
            case .task(let k): return taskRecord(k)?.parent == id
            case .hestia: return false
            }
        }()
        if gone { selection = tantos.first.map { .tanto($0.id) } ?? .hestia(threads.first?.key ?? "") }
        reloadTasks()
    }

    // MARK: - タスクを止める

    /// 止められるか（作業中のタスクだけ）
    func canStopTask(_ key: String) -> Bool {
        guard let r = taskRecord(key) else { return false }
        return taskPhase(r).isWorking
    }

    /// 見出しの「止める」・左の一覧の右クリック「止める」の確かめ
    func confirmStopTask(_ key: String) {
        guard let r = taskRecord(key), canStopTask(key) else { return }
        confirm = ConfirmRequest(
            title: "タスクを止める",
            message: "タスク #\(r.number)（\(r.title)）を止めますか。作業は途中で終わります",
            okTitle: "止める") { [weak self] in self?.stopTask(key) }
    }

    /// runner の pid に SIGTERM を送る。runner が claude をグループごと止め、jsonl に za-stopped を書き、
    /// 指示役へ知らせる（za-task finished）。受け箱の残りは runner が除ける
    func stopTask(_ key: String) {
        guard taskRecord(key) != nil else { return }
        guard let pid = PidFile.pid(stateDir: config.stateURL, key: key), pid > 1,
              PidFile.processAlive(pid) else {
            notice = "作業者がまだ起きていないか、もう終わっています。少し待ってからもう一度どうぞ"
            return
        }
        if kill(pid, SIGTERM) != 0 {
            notice = "止められませんでした（\(String(cString: strerror(errno)))）"
            return
        }
        pendingRequest[key] = nil
        pendingViaInbox[key] = nil
        pendingTurn[key] = nil
        pendingInjectedBaseline[key] = nil
        revision += 1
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
    func busy(_ key: String) -> Bool {
        if let r = taskRecord(key) { return feed(key).alive || (taskPhase(r).isWorking && feed(key).transcript.lastRequestSeq != nil) }
        return state(key).isRunning || feed(key).alive
    }

    private func dispatchQueueIfReady(_ key: String, state s: TantoState) {
        guard StateRules.canDispatchQueue(s), !feed(key).alive, !queue.items(key).isEmpty,
              let next = try? queue.popFirst(key) else { return }
        launch(key, next.text)
    }

    /// 会話キーごとの起こし方（workdir・決まり・モデル・新しい会話か）
    private func launchParams(_ key: String) -> (workdir: String, rules: [String], model: String?, newSession: Bool) {
        if let r = taskRecord(key) {
            // タスクの作業者に直接: 担当と同じ workdir・作業者の決まり・sonnet。会話は続き（--resume）
            let wr = URL(fileURLWithPath: runnerPath).deletingLastPathComponent().appendingPathComponent("worker-rules.md").path
            return (tantos.first { $0.id == r.parent }?.workdir ?? config.vaultRoot,
                    FileManager.default.fileExists(atPath: wr) ? [wr] : [], "sonnet",
                    !FileManager.default.fileExists(atPath: config.stateURL.appendingPathComponent("\(key).sid").path))
        } else if let t = tantos.first(where: { $0.id == key }) {
            return (t.workdir, t.effectiveRules(rulesDir: config.rulesURL), nil, false)
        }
        return (config.vaultRoot, [], nil, false)   // ヘスティア本人: vault の AGENTS.md がそのまま効く
    }

    func launch(_ key: String, _ body: String) {
        let p = launchParams(key)
        let job = RunnerLauncher.Job(runner: runnerPath, key: key, workdir: p.workdir, rules: p.rules,
                                     request: body, config: config, newSession: p.newSession, model: p.model)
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
        for k in allKeys { o[k] = taskRecord(k).map { taskPhase($0).code } ?? state(k).code }
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) {
            try? d.write(to: statusFile, options: .atomic)
        }
    }
}
