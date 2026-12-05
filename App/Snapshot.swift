import AppKit
import SwiftUI
import ZaCore

/// make snap: 擬似の vault と jsonl（Fixtures/）で主要画面を描き、PNG に書いて終わる。
/// 窓は画面の外に置き、NSView の cacheDisplay で描く（スクリーン録画の許可に頼らない）。
@MainActor
final class SnapRunner {
    let output: URL
    let fixtures: URL
    var model: AppModel!
    var memo: MemoModel!
    var window: NSWindow!

    /// 擬似データの「いま」（JST 2026-12-05 11:12）
    static let fixedNow = ZaTime.parse("2026-12-05T02:12:00Z")!

    init(output: URL, fixtures: URL) {
        self.output = output
        self.fixtures = fixtures
    }

    struct Scene {
        let name: String
        let apply: (SnapRunner) -> Void
    }

    let scenes: [Scene] = [
        Scene(name: "overall") { s in
            s.model.selection = .tanto("kakera-cho")
            s.memo.shown = true
            s.memo.select("hestia/projects/かけら帳・引き継ぎ.md")
        },
        Scene(name: "hestia") { s in
            s.model.selection = .hestia(s.model.threads.first?.key ?? "")
        },
        Scene(name: "workers-parallel") { s in
            s.model.selection = .tanto("podcast")
            if let w = s.model.transcript("podcast").orderedWorkers.first { s.model.expandedWorkers = [w.id] }
        },
        Scene(name: "waiting") { s in
            s.model.expandedWorkers = []
            s.model.selection = .tanto("gento")
        },
        Scene(name: "memo-hidden") { s in
            s.model.selection = .tanto("kakera-cho")
            s.memo.shown = false
        },
        Scene(name: "palette") { s in
            s.memo.shown = true
            s.memo.openPalette()
            s.memo.query = "余白"
            s.memo.runSearch()
        },
        Scene(name: "running") { s in
            s.memo.closePalette()
            s.model.expandedWorkers = []
            s.model.expandedToolGroups = []
            s.model.selection = .tanto("techou")
        },
        Scene(name: "tools-open") { s in
            // 道具のまとまりを開いた画面: 走っている最中（済んだ tu6・走っている tu7 が1行ずつ並ぶ）
            s.model.selection = .tanto("techou")
            s.model.expandedToolGroups = ["g-tu6"]
        },
        Scene(name: "inbox-pending") { s in
            // 走っている最中に次の依頼を送った直後（受け箱に置いた）の、仮の吹き出し
            s.model.selection = .tanto("techou")
            s.model.drafts["techou"] = ""
            s.model.pendingRequest["techou"] = "重複を消したら、件数もログに残しておいて"
            s.model.pendingViaInbox["techou"] = true
        },
        Scene(name: "tasks-sidebar") { s in
            // 担当の下にタスク（#3 動いている・#2 済んで10分）。かけら帳は指示役が待機でもバッジ「タスク 1」で「動いている」に入る
            s.model.pendingRequest["techou"] = nil
            s.model.pendingViaInbox["techou"] = nil
            s.memo.shown = true
            s.model.selection = .tanto("kakera-cho")
        },
        Scene(name: "task-notice") { s in
            // 指示役の会話: タスク #2 の報告は利用者の吹き出しではなく、中央寄せの「タスク #2 からの知らせ」で出る
            s.memo.shown = false
            s.model.selection = .tanto("kakera-cho")
        },
        Scene(name: "task-open") { s in
            // タスクを開いた画面: 指示役：… の吹き出し・直接の依頼・作業者の道具の行・入力欄の文言
            s.model.selection = .task("kakera-cho-t3")
        },
        Scene(name: "task-stop-confirm") { s in
            // 作業中のタスクの見出しの「■ 止める」を押した後の確かめ
            s.model.selection = .task("kakera-cho-t3")
            s.model.confirmStopTask("kakera-cho-t3")
        },
        Scene(name: "task-stopped") { s in
            // 止めたタスク: バッジ「止めた」・会話の末尾に「── あなたが止めました ──」・見出しに「止める」は出ない
            s.model.confirm = nil
            s.model.selection = .task("kakera-cho-t4")
        },
        Scene(name: "working") { s in
            // 指示役は返事を締めた（result の後）が、runner は生きていて作業者が DaVinci を動かしている:
            // 左の一覧は「動いている」・会話の末尾に「作業者が動いています · 最後の動き 1分前 · DaVinci を操作」
            s.model.selection = .tanto("radio")
        },
        Scene(name: "folders") { s in
            // フォルダ2つ（アプリはたたんで、見出しに確認待ち 1・動いている 2）とフォルダの外の担当（スライド）
            s.model.collapsedFolders = ["アプリ"]
            s.model.selection = .tanto("radio")
        },
        Scene(name: "remove-confirm") { s in
            // 右クリック →「担当を外す…」の確かめ
            s.model.confirmRemoveTanto("slide")
        },
        Scene(name: "flash") { s in
            s.model.confirm = nil
            s.model.collapsedFolders = []
            s.memo.closePalette()
            s.memo.flashLines = [8]
            s.memo.toast = "かけら帳担当が書き足しました"
            s.memo.loadGeneration += 1
        },
        Scene(name: "drag") { s in
            // ドラッグ中の見た目（担当「スライド」を持ち上げて、フォルダ「アプリ」の見出しの上）。
            // 実際のドラッグは撮れないので、落とし先の状態だけ入れて描く
            s.model.collapsedFolders = []
            s.model.dragging = .tanto("slide")
            s.model.dropTarget = .folder("アプリ")
            s.model.selection = .tanto("radio")
        },
        Scene(name: "drag-line") { s in
            // 担当の間に落とすときの線
            s.model.collapsedFolders = []
            s.model.dragging = .tanto("slide")
            s.model.dropTarget = .beforeTanto("radio")
            s.model.selection = .tanto("radio")
        },
    ]

    func run() {
        let fm = FileManager.default
        try? fm.createDirectory(at: output, withIntermediateDirectories: true)
        let tmp = fm.temporaryDirectory.appendingPathComponent("za-snap-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let configDir = tmp.appendingPathComponent("config")
        try? fm.copyItem(at: fixtures.appendingPathComponent("config"), to: configDir)

        // state/*.jsonl はコミットするため実在のパス（手元の在りか）を書けない。
        // {{FIXTURES_STATE}} という印を、ここで実際の Fixtures/state の在りかに置き換えてから使う
        let srcState = fixtures.appendingPathComponent("state")
        let stateDir = tmp.appendingPathComponent("state")
        try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: srcState.path)) ?? [] {
            let src = srcState.appendingPathComponent(name)
            let dst = stateDir.appendingPathComponent(name)
            if name.hasSuffix(".jsonl"), let content = try? String(contentsOf: src, encoding: .utf8) {
                let replaced = content.replacingOccurrences(of: "{{FIXTURES_STATE}}", with: srcState.path)
                try? replaced.write(to: dst, atomically: true, encoding: .utf8)
            } else {
                try? fm.copyItem(at: src, to: dst)
            }
        }

        let config = ZaConfig(vaultRoot: fixtures.appendingPathComponent("vault").path,
                              rulesDir: fixtures.appendingPathComponent("rules").path,
                              stateDir: stateDir.path,
                              claudePath: "/usr/bin/false", hestiaPage: "hestia/いま.md")
        let aliveText = (try? String(contentsOf: fixtures.appendingPathComponent("state/alive.txt"), encoding: .utf8)) ?? ""
        let alive = Set(aliveText.split(whereSeparator: \.isNewline).map(String.init))
        let now = SnapRunner.fixedNow
        model = AppModel(config: config, store: ConfigStore(dir: configDir), clock: { now },
                         aliveOverride: { alive.contains($0) }, runnerPath: "/usr/bin/false", foldDefaults: nil)
        memo = MemoModel(vault: Vault(root: config.vaultURL), newPageFolder: "me", stateURL: nil)
        for p in ["me/思いつき.md", "hestia/いま.md", "hestia/projects/かけら帳・引き継ぎ.md"] { memo.open(p) }
        memo.expanded = ["me", "hestia"]

        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1440, height: 900),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: RootView(model: model, memo: memo))
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        step(0)
    }

    private func step(_ i: Int) {
        guard i < scenes.count else {
            print("snap: \(scenes.count) 枚 → \(output.path)")
            NSApp.terminate(nil)
            return
        }
        scenes[i].apply(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            self.capture(self.scenes[i].name)
            self.step(i + 1)
        }
    }

    private func capture(_ name: String) {
        guard let v = window.contentView else { return }
        v.layoutSubtreeIfNeeded()
        v.displayIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        let url = output.appendingPathComponent("\(name).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("snap: \(url.path)")
    }
}
