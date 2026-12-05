import AppKit
import SwiftUI
import ZaCore

/// 座（za）。仕事ごとの「担当」とヘスティアに依頼し、vault のメモを読み書きする作業の拠点。
///
/// 起動の引数・環境変数（ふだんは何も要らない）:
///   -zaSnap <出力先> -zaFixtures <Fixtures の在りか>  主要画面を PNG に書いて終わる（make snap）
///   ZA_CONFIG_DIR     設定の置き場（既定 ~/.config/za）
///   ZA_HEADLESS=1     窓を出さない（make e2e）
///   ZA_STATUS_FILE    状態を1秒ごとに JSON で書く（make e2e）
///   ZA_DEBUG_SEND     "<キー>\t<依頼>" を起動直後に送る（make e2e・キーは担当／タスク／ヘスティアの会話）
///   ZA_DEBUG_SEND2    もう1件（同じ形・ZA_DEBUG_SEND の後に送る）
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    var model: AppModel?
    var memo: MemoModel?
    var snap: SnapRunner?

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        if let i = args.firstIndex(of: "-zaSnap"), i + 1 < args.count,
           let j = args.firstIndex(of: "-zaFixtures"), j + 1 < args.count {
            NSApp.setActivationPolicy(.accessory)
            snap = SnapRunner(output: URL(fileURLWithPath: args[i + 1]), fixtures: URL(fileURLWithPath: args[j + 1]))
            snap?.run()
            return
        }
        let headless = env["ZA_HEADLESS"] == "1"
        NSApp.setActivationPolicy(headless ? .accessory : .regular)
        buildMenu()

        let store = ConfigStore()
        let config: ZaConfig
        do { config = try store.loadConfig() } catch {
            showSetupError("\(error)\n\n~/.config/za/config.json に vaultRoot・rulesDir・stateDir・claudePath を書いてください（README を参照）。")
            return
        }
        let runner = config.runnerPath.map(ZaPaths.expand)
            ?? Bundle.main.path(forResource: "runner", ofType: "sh") ?? "runner.sh"
        let m = AppModel(config: config, store: store, runnerPath: runner)
        let memo = MemoModel(vault: Vault(root: config.vaultURL), newPageFolder: config.newPageFolder,
                             stateURL: headless ? nil : store.memoStateURL)
        memo.whoWrote = { [weak m] page in
            guard let m else { return nil }
            return m.tantos.first { $0.handoff == page && m.state($0.id) != .idle }?.name
        }
        if memo.current == nil, let p = config.hestiaPage { memo.open(p) }
        if let s = env["ZA_STATUS_FILE"] { m.statusFile = URL(fileURLWithPath: s) }
        self.model = m
        self.memo = memo
        m.start(notifications: !headless)
        memo.start()

        for name in ["ZA_DEBUG_SEND", "ZA_DEBUG_SEND2"] {
            guard let d = env[name], let tab = d.firstIndex(of: "\t") else { continue }
            let key = String(d[..<tab]), text = String(d[d.index(after: tab)...])
            m.selection = m.tantos.contains { $0.id == key } ? .tanto(key)
                : m.taskRecord(key) != nil ? .task(key) : .hestia(key)
            m.drafts[key] = text
            m.send()
        }
        if headless { return }

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "座"
        w.minSize = NSSize(width: 900, height: 560)
        w.contentView = NSHostingView(rootView: RootView(model: m, memo: memo))
        w.collectionBehavior = [.fullScreenPrimary]
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("za.main")
        if w.frame.width < 1000 { w.setFrame(NSScreen.main?.visibleFrame ?? w.frame, display: true) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        memo?.flushSave()
        memo?.persist()
    }

    private func showSetupError(_ text: String) {
        let a = NSAlert()
        a.messageText = "座の設定が読めません"
        a.informativeText = text
        a.runModal()
        NSApp.terminate(nil)
    }

    // MARK: - メニュー

    @objc func openPalette() { memo?.openPalette() }
    @objc func toggleMemo() { memo?.toggleShown() }
    @objc func newThread() { model?.newThread() }
    @objc func newPage() {
        guard let memo else { return }
        model?.ask = AskRequest(label: "新しいページの名前（\(memo.newPageFolder)/ に作ります）", okTitle: "作る") { memo.newPage(name: $0) }
    }
    @objc func addTanto() { model?.askNewTanto() }
    @objc func biggerText() { ZaFont.shared.bigger() }
    @objc func smallerText() { ZaFont.shared.smaller() }
    @objc func resetText() { ZaFont.shared.reset() }

    private func buildMenu() {
        let main = NSMenu()
        func item(_ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        let appMenu = NSMenu()
        appMenu.addItem(item("座について", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item("座を隠す", #selector(NSApplication.hide(_:)), "h"))
        appMenu.addItem(item("座を終了", #selector(NSApplication.terminate(_:)), "q"))
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)

        let file = NSMenu(title: "ファイル")
        file.addItem(item("ページを開く・検索", #selector(openPalette), "o", target: self))
        file.addItem(item("新しいページ", #selector(newPage), "n", target: self))
        file.addItem(item("ヘスティアと新しい会話", #selector(newThread), "n", [.command, .shift], target: self))
        file.addItem(item("担当を足す", #selector(addTanto), "", target: self))
        file.addItem(.separator())
        file.addItem(item("窓を閉じる", #selector(NSWindow.performClose(_:)), "w"))
        let fileItem = NSMenuItem(); fileItem.submenu = file; main.addItem(fileItem)

        let edit = NSMenu(title: "編集")
        edit.addItem(item("取り消す", Selector(("undo:")), "z"))
        edit.addItem(item("やり直す", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("切り取り", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("コピー", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("ペースト", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("すべてを選択", #selector(NSText.selectAll(_:)), "a"))
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)

        let view = NSMenu(title: "表示")
        view.addItem(item("メモをしまう／出す", #selector(toggleMemo), "\\", target: self))
        view.addItem(item("フルスクリーン", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        view.addItem(.separator())
        view.addItem(item("文字を大きく", #selector(biggerText), "+", target: self))
        view.addItem(item("文字を小さく", #selector(smallerText), "-", target: self))
        view.addItem(item("文字を標準に戻す", #selector(resetText), "0", target: self))
        let viewItem = NSMenuItem(); viewItem.submenu = view; main.addItem(viewItem)

        NSApp.mainMenu = main
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
