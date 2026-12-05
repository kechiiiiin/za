import SwiftUI

/// 入力欄で選んだ写真（送る形の JPEG と、欄に並べる小さな絵）
struct PickedPhoto: Identifiable {
    let id = UUID()
    let jpeg: Data
    let thumb: UIImage
}

/// 中継から読んだものと、この iPhone から送ったもの。開いている間だけ数秒ごとに読みに行く
@MainActor
final class Store: ObservableObject {
    @Published var tantos: [PhoneTanto] = []
    @Published var macSeen: String?
    @Published var serverNow: String?
    /// 最後に state を受け取った、こちらの時刻（「n秒前」を読み直しの間も進めるため）
    @Published var receivedAt = Date()
    @Published var error: String?
    @Published var convs: [String: [PhoneItem]] = [:]
    @Published var requests: [String: [PhoneRequest]] = [:]
    @Published var local: [LocalSend] = [] { didSet { saveLocal() } }
    /// いま開いている担当（その会話と依頼だけ読む）
    @Published var openTanto: String?
    @Published var drafts: [String: String] = [:]
    /// 担当ごとの、入力欄で選んだ写真（最大 ComposerPolicy.maxPhotos 枚）
    @Published var picked: [String: [PickedPhoto]] = [:]
    /// 送った写真の小さな絵（client_id ごと）。中身は sendsDir から読んで覚える
    private var photoCache: [String: [UIImage]] = [:]

    let api: PhoneAPI?
    let demo: Bool
    private var revs: [String: Int] = [:]
    private var loop: Task<Void, Never>?
    static let interval: Duration = .seconds(3)
    private static let localKey = "za.localSends"
    /// たたんだフォルダ（この iPhone だけで覚える・Mac とは別）
    @Published var collapsedFolders: Set<String> = []
    private static let foldKey = "za.collapsedFolders"

    init(api: PhoneAPI?, demo: Bool = false) {
        self.api = api
        self.demo = demo
        if !demo, let d = UserDefaults.standard.data(forKey: Self.localKey),
           let l = try? JSONDecoder().decode([LocalSend].self, from: d) { local = l }
        if api == nil && !demo { error = PhoneAPIError.notConfigured.description }
        if !demo { Self.sweepPhotos(keep: Set(local.map(\.clientID))) }
        if !demo { collapsedFolders = TantoRules.decodeFolds(UserDefaults.standard.string(forKey: Self.foldKey) ?? "") }
    }

    func toggleFolder(_ f: String) {
        if collapsedFolders.contains(f) { collapsedFolders.remove(f) } else { collapsedFolders.insert(f) }
        if !demo { UserDefaults.standard.set(TantoRules.encodeFolds(collapsedFolders), forKey: Self.foldKey) }
    }

    var link: MacLink {
        MacLink.of(macSeen: macSeen, serverNow: serverNow, elapsed: demo ? 0 : Date().timeIntervalSince(receivedAt))
    }

    func tanto(_ id: String) -> PhoneTanto? { tantos.first { $0.id == id } }

    func bubbles(_ id: String) -> [PendingBubble] {
        PendingRules.bubbles(local: local.filter { $0.tantoID == id }, server: requests[id] ?? [],
                             items: convs[id] ?? [], now: Date())
    }

    // MARK: 読み直し

    func start() {
        guard !demo, api != nil, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Store.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func refresh() async {
        guard let api else { return }
        do {
            let st = try await api.state()
            tantos = st.tantos
            macSeen = st.macSeen
            serverNow = st.now
            receivedAt = Date()
            if let id = openTanto { try await refreshConv(id) }
            error = nil
            await resendFailed()
        } catch {
            self.error = "中継に届きません（\(error)）"
        }
    }

    func refreshConv(_ id: String) async throws {
        guard let api else { return }
        let c = try await api.conv(id, rev: convs[id] == nil ? nil : revs[id])
        if c.unchanged != true {
            convs[id] = c.items ?? []
            revs[id] = c.rev
        }
        let rs = try await api.requests(id)
        requests[id] = rs
        // 中継に届いた分は手元の控えから外す
        let got = Set(rs.map(\.clientID))
        if local.contains(where: { got.contains($0.clientID) }) { local.removeAll { got.contains($0.clientID) } }
    }

    // MARK: 送る

    func send(_ id: String) {
        let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = picked[id] ?? []
        guard !text.isEmpty || !photos.isEmpty else { return }
        drafts[id] = ""
        picked[id] = []
        let l = LocalSend(clientID: UUID().uuidString.lowercased(), tantoID: id, text: text, created: Date(),
                          attachments: photos.count)
        if !photos.isEmpty {
            photoCache[l.clientID] = photos.map(\.thumb)
            // 送れなかったときに送り直せるよう、送り終わるまで端末に置いておく
            if !demo { Self.savePhotos(l.clientID, photos.map(\.jpeg)) }
        }
        local.append(l)
        guard !demo else { return }
        Task { await post(l) }
    }

    // MARK: 写真

    func addPhoto(_ id: String, jpeg: Data) {
        guard (picked[id]?.count ?? 0) < ComposerPolicy.maxPhotos,
              let thumb = Self.thumbnail(jpeg) else { return }
        picked[id, default: []].append(PickedPhoto(jpeg: jpeg, thumb: thumb))
    }

    func removePhoto(_ id: String, _ photo: PickedPhoto.ID) {
        picked[id]?.removeAll { $0.id == photo }
    }

    /// 送った依頼の写真の小さな絵（この iPhone から送った分だけ。無ければ空）
    func photos(_ clientID: String) -> [UIImage] {
        if let c = photoCache[clientID] { return c }
        let list = Self.loadPhotos(clientID).compactMap(Self.thumbnail)
        if !list.isEmpty { photoCache[clientID] = list }
        return list
    }

    func setDemoPhotos(_ clientID: String, _ images: [UIImage]) { photoCache[clientID] = images }

    /// 送る写真の置き場（Application Support/za-sends/<client_id>/<n>.jpg）。送り直しと、吹き出しの縮小図に使う
    static var sendsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("za-sends")
    }

    static func savePhotos(_ clientID: String, _ jpegs: [Data]) {
        let dir = sendsDir.appendingPathComponent(clientID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, d) in jpegs.enumerated() { try? d.write(to: dir.appendingPathComponent("\(i).jpg"), options: .atomic) }
    }

    static func loadPhotos(_ clientID: String) -> [Data] {
        let dir = sendsDir.appendingPathComponent(clientID)
        return (0..<ComposerPolicy.maxPhotos).compactMap { try? Data(contentsOf: dir.appendingPathComponent("\($0).jpg")) }
    }

    /// まだ送れていない分（keep）を残し、2日より前に送った写真を消す
    static func sweepPhotos(keep: Set<String>) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: sendsDir, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let old = Date().addingTimeInterval(-2 * 86400)
        for d in dirs where !keep.contains(d.lastPathComponent) {
            let created = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if created < old { try? fm.removeItem(at: d) }
        }
    }

    /// 欄・吹き出しに並べる小さな絵（短い辺 180px）
    static func thumbnail(_ data: Data) -> UIImage? {
        guard let img = UIImage(data: data) else { return nil }
        return thumbnail(img)
    }

    static func thumbnail(_ img: UIImage) -> UIImage? {
        let s = img.size
        guard s.width > 0, s.height > 0 else { return nil }
        let k = min(1, 180 / min(s.width, s.height))
        return img.preparingThumbnail(of: CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())) ?? img
    }

    private func post(_ l: LocalSend) async {
        guard let api else { mark(l.clientID, failed: true); return }
        do {
            let jpegs = l.attachments > 0 ? Self.loadPhotos(l.clientID) : []
            _ = try await api.send(tanto: l.tantoID, text: l.text, clientID: l.clientID, attachments: jpegs)
            mark(l.clientID, failed: false)
            if openTanto == l.tantoID { try? await refreshConv(l.tantoID) }
        } catch {
            mark(l.clientID, failed: true)
        }
    }

    /// 送れなかった分を同じ client_id で送り直す（中継が1件にまとめるので二重にならない）
    private func resendFailed() async {
        for l in local where l.failed { await post(l) }
    }

    private func mark(_ clientID: String, failed: Bool) {
        if let i = local.firstIndex(where: { $0.clientID == clientID }), local[i].failed != failed { local[i].failed = failed }
    }

    private func saveLocal() {
        guard !demo, let d = try? JSONEncoder().encode(local) else { return }
        UserDefaults.standard.set(d, forKey: Self.localKey)
    }
}
