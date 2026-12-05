import SwiftUI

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

    let api: PhoneAPI?
    let demo: Bool
    private var revs: [String: Int] = [:]
    private var loop: Task<Void, Never>?
    static let interval: Duration = .seconds(3)
    private static let localKey = "za.localSends"

    init(api: PhoneAPI?, demo: Bool = false) {
        self.api = api
        self.demo = demo
        if !demo, let d = UserDefaults.standard.data(forKey: Self.localKey),
           let l = try? JSONDecoder().decode([LocalSend].self, from: d) { local = l }
        if api == nil && !demo { error = PhoneAPIError.notConfigured.description }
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
        guard !text.isEmpty else { return }
        drafts[id] = ""
        let l = LocalSend(clientID: UUID().uuidString.lowercased(), tantoID: id, text: text, created: Date())
        local.append(l)
        guard !demo else { return }
        Task { await post(l) }
    }

    private func post(_ l: LocalSend) async {
        guard let api else { mark(l.clientID, failed: true); return }
        do {
            _ = try await api.send(tanto: l.tantoID, text: l.text, clientID: l.clientID)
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
