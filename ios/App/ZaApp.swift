import SwiftUI

/// 座（iPhone）。Mac の座の担当に依頼を出す。つなぎ先と合言葉は archive のときに Secrets.xcconfig から Info.plist へ入る。
///
/// 起動の引数（make snap）: -zaDemo list|folders|conv|working|photos  擬似データで一覧／フォルダをたたんだ一覧／会話／作業中の会話／写真つきの依頼を開く（中継へはつながない）
@main
struct ZaApp: App {
    @StateObject private var store: Store
    @State private var path: [String]
    @Environment(\.scenePhase) private var phase

    init() {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-zaDemo"), i + 1 < args.count {
            let scene = args[i + 1]
            _store = StateObject(wrappedValue: Demo.store(photos: scene == "photos", folded: scene == "folders"))
            _path = State(initialValue: scene == "conv" || scene == "photos" ? [Demo.openID] : scene == "working" ? [Demo.workingID] : [])
        } else {
            let info = Bundle.main.infoDictionary ?? [:]
            let api = PhoneAPI(url: info["ZaRelayURL"] as? String ?? "", token: info["ZaPhoneToken"] as? String ?? "")
            _store = StateObject(wrappedValue: Store(api: api))
            _path = State(initialValue: [])
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                ListScreen(store: store)
                    .navigationDestination(for: String.self) { ConversationScreen(store: store, id: $0) }
            }
            .tint(Theme.accent)
            .onChange(of: phase, initial: true) { _, p in
                // 開いている間だけ読みに行く
                if p == .active { store.start() } else { store.stop() }
            }
        }
    }
}
