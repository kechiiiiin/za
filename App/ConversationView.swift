import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ZaCore

/// 真ん中: 選んだ相手との会話・作業者の行・依頼の欄
struct ConversationView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var memo: MemoModel
    @State private var composerHeight: CGFloat = 40
    @State private var composerDropHover = false
    @State private var wholeDropHover = false

    var body: some View {
        let key = model.currentKey
        VStack(spacing: 0) {
            header(key)
            Rectangle().fill(Theme.faint).frame(height: 1)
            conversation(key)
            Rectangle().fill(Theme.faint).frame(height: 1)
            composer(key)
        }
        .background(Theme.bg)
        .overlay(RoundedRectangle(cornerRadius: 0).stroke(wholeDropHover ? Theme.accent : .clear, lineWidth: 3))
        .onDrop(of: ["public.file-url"], isTargeted: $wholeDropHover) { handleDrop($0) }
    }

    /// 会話の欄全体へのドロップ（依頼の欄そのものは ComposerTextView 側で受ける）
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let candidates = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !candidates.isEmpty else { return false }
        for provider in candidates {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, MessageAttachments.isImageFile(url) else { return }
                DispatchQueue.main.async { model.attachImageFiles([url]) }
            }
        }
        return true
    }

    // MARK: 見出し

    private func header(_ key: String) -> some View {
        let st = model.state(key)
        let tanto = model.currentTanto
        let title = model.isHestia ? (model.currentThread?.title ?? "ヘスティア") : (tanto?.name ?? "")
        let who = model.isHestia ? "ヘスティア" : "指示役：\(tanto?.name ?? "")担当のヘスティア"
        let page: String? = model.isHestia ? model.config.hestiaPage : tanto?.handoff
        return HStack(spacing: 10) {
            Text(title).font(Theme.font(16, .bold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                .frame(minWidth: min(CGFloat(title.count) * 17, 260), alignment: .leading)
                .layoutPriority(2)
            BadgeView(badge: Badge.of(st, now: model.now, header: true, hestia: model.isHestia))
            Text(who).font(Theme.font(11)).foregroundStyle(Theme.gray).lineLimit(1).truncationMode(.tail)
            if let page {
                TextLink(title: model.isHestia ? "\(Vault.title(page)) を開く →" : "引き継ぎを開く →", color: Theme.link) {
                    memo.open(page)
                    if !memo.shown { memo.toggleShown() }
                }
            }
            Spacer(minLength: 4)
            TextLink(title: model.isHestia ? "＋ 新しい会話" : "↻ 会話を始め直す") { model.restart() }
            SmallButton(title: memo.shown ? "メモをしまう ▸" : "◂ メモを出す") { memo.toggleShown() }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
    }

    // MARK: 会話

    private func conversation(_ key: String) -> some View {
        let t = model.transcript(key)
        let alive = model.alive(key)
        let queued = model.queued(key)
        let workers = Dictionary(uniqueKeysWithValues: WorkerRow.rows(t, now: model.now, pidAlive: alive).map { ($0.id, $0) })
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if t.items.isEmpty && queued.isEmpty {
                            Text(model.currentTanto?.rules.contains("_new.md") == true
                                 ? "まだ会話はありません。最初の会話で、何をする担当か・どこで作業するか・任せる範囲を一緒に決めます"
                                 : "まだ会話はありません。最初の依頼を書いてください")
                                .font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                                .frame(maxWidth: .infinity).padding(.top, 6)
                        }
                        ForEach(Array(t.items.enumerated()), id: \.offset) { _, item in
                            itemView(item, transcript: t, workers: workers, width: geo.size.width - 32)
                        }
                        ForEach(queued) { q in
                            let (body, atts) = MessageAttachments.split(q.text)
                            meBubble((body.isEmpty ? "" : body + "\n") + "（順番待ち）", attachments: atts, width: geo.size.width - 32)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: key) { _, _ in DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: t.items.count + queued.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: ConvItem, transcript t: Transcript, workers: [String: WorkerRow], width: CGFloat) -> some View {
        switch item {
        case .separator(let s):
            Text("── \(s) ──").font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 2)
        case .restart:
            Text("── 新しい会話（覚えは引き継ぎページから読み直す）──").font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                .frame(maxWidth: .infinity).padding(.vertical, 4)
        case .request(let text, _):
            if let text {
                let (body, atts) = MessageAttachments.split(text)
                meBubble(body, attachments: atts, width: width)
            } else {
                meBubble("（依頼の本文は記録されていません）", width: width)
            }
        case .assistant(let text, _):
            herBubble(text, width: width)
        case .worker(let id):
            if let row = workers[id] { workerView(row, worker: t.workers[id]) }
        }
    }

    private func meBubble(_ text: String, attachments: [String] = [], width: CGFloat) -> some View {
        HStack {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                if !text.isEmpty {
                    Text(text).font(Theme.font(13)).foregroundStyle(.white).textSelection(.enabled)
                }
                if !attachments.isEmpty { attachmentThumbnails(attachments) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12,
                                               bottomTrailingRadius: 3, topTrailingRadius: 12).fill(Theme.accent))
            .frame(maxWidth: max(120, width * 0.78), alignment: .trailing)
        }
    }

    /// 送った添付の縮小図（高さ 120px・角丸）。押すと NSWorkspace で開く
    private func attachmentThumbnails(_ paths: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(paths, id: \.self) { p in
                let url = URL(fileURLWithPath: p)
                if let img = NSImage(contentsOf: url) {
                    Image(nsImage: img).resizable().scaledToFit().frame(height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { NSWorkspace.shared.open(url) }
                } else {
                    Text("（画像が見つかりません）").font(Theme.font(11)).foregroundStyle(Color.white.opacity(0.85))
                }
            }
        }
    }

    private func herBubble(_ text: String, width: CGFloat) -> some View {
        HStack {
            Text(Self.styled(text)).font(Theme.font(13)).foregroundStyle(Theme.text)
                .lineSpacing(5)
                .textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 3,
                                                   bottomTrailingRadius: 12, topTrailingRadius: 12).fill(Theme.her))
                .frame(maxWidth: max(120, width * 0.82), alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    /// 太字などの行内の書式を生かし、最後の目印（【確認待ち】【済み】）に色をつける
    static func styled(_ text: String) -> AttributedString {
        var a = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for (tag, color) in [("【確認待ち】", Theme.waitText), ("【済み】", Theme.okText), ("【配布済み】", Theme.okText)] {
            var searchFrom = a.startIndex
            while let r = a[searchFrom...].range(of: tag) {
                let lineEnd = a[r.upperBound...].characters.firstIndex(of: "\n") ?? a.endIndex
                a[r.lowerBound..<lineEnd].foregroundColor = color
                a[r.lowerBound..<lineEnd].font = Theme.font(13, .bold)
                searchFrom = lineEnd
                if searchFrom >= a.endIndex { break }
            }
        }
        return a
    }

    private func workerView(_ row: WorkerRow, worker: Worker?) -> some View {
        let open = model.expandedWorkers.contains(row.id)
        return HStack(spacing: 0) {
            Rectangle().fill(Theme.accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    (Text("作業者 \(row.number)").bold() + Text("：\(row.title) ── \(ZaTime.duration(row.seconds)) "))
                        .font(Theme.font(13)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    if row.phase == .working {
                        HStack(spacing: 3) { Spinner(); Text("作業中").font(Theme.font(13)) }.fixedSize()
                    } else {
                        Text(row.statusText).font(Theme.font(13))
                            .foregroundStyle(row.phase == .finished ? Theme.text : Theme.waitText).fixedSize()
                    }
                    Spacer(minLength: 4)
                    TextLink(title: open ? "▾ 閉じる" : "▸ 中身を見る") {
                        if open { model.expandedWorkers.remove(row.id) } else { model.expandedWorkers.insert(row.id) }
                    }
                }
                if open {
                    Text(Self.workerBody(worker))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(hex: 0x555555))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white))
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
        }
        .background(Theme.worker)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 6, topTrailingRadius: 6))
    }

    static func workerBody(_ w: Worker?) -> String {
        guard let w else { return "" }
        var s = "── 頼んだこと ──\n" + w.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = w.result?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            s += "\n\n── 結果 ──\n" + r
        } else {
            s += "\n\n── 結果 ──\n（まだありません）"
        }
        return s
    }

    // MARK: 依頼の欄

    /// NSOpenPanel で画像を複数選んで添付にする
    private func pickImages() {
        let panel = NSOpenPanel()
        panel.title = "画像を添付"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        model.attachImageFiles(panel.urls)
    }

    private func composer(_ key: String) -> some View {
        let files = model.attachments[key] ?? []
        let queued = model.queued(key).count
        return VStack(alignment: .leading, spacing: 6) {
            if !files.isEmpty {
                HStack(spacing: 6) {
                    ForEach(files, id: \.self) { u in
                        HStack(spacing: 6) {
                            if let img = NSImage(contentsOf: u) {
                                Image(nsImage: img).resizable().scaledToFit().frame(height: 28).clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            Text("スクショ").font(Theme.font(11))
                            TextLink(title: "×", color: Color(hex: 0x8a4b0f)) { model.removeAttachment(u) }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.chip))
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                SmallButton(title: "📎 画像を添付") { pickImages() }
                ComposerField(text: Binding(get: { model.drafts[key] ?? "" }, set: { model.drafts[key] = $0 }),
                              height: $composerHeight,
                              placeholder: model.isHestia ? "ヘスティアに話しかける" : "\(model.currentTanto?.name ?? "")への依頼を書く",
                              focusToken: key,
                              onSend: { model.send() },
                              onPasteImage: { model.attachImage($0) },
                              onPasteImageFiles: { model.attachImageFiles($0) },
                              onDragHover: { composerDropHover = $0 })
                    .frame(height: composerHeight)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 9)
                        .stroke(composerDropHover ? Theme.accent : Color(hex: 0xcccccc), lineWidth: composerDropHover ? 2 : 1))
                Button { model.send() } label: {
                    Text("送る").font(Theme.font(13)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.accent))
                }.buttonStyle(.plain)
            }
            HStack {
                Text(queued > 0 ? "順番待ち \(queued)件" : "").font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
                Spacer()
                Text("⌘Enter で送る（変換の確定では送らない）・画像は貼り付け／ドラッグ＆ドロップ")
                    .font(Theme.font(10.5)).foregroundStyle(Theme.gray2).lineLimit(1)
            }
            if let n = model.notice {
                HStack {
                    Text(n).font(Theme.font(11)).foregroundStyle(Theme.waitText)
                    TextLink(title: "×", color: Theme.gray) { model.notice = nil }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
    }
}

/// 回る ◌（作業中）
struct Spinner: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            let a = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Text("◌").font(Theme.font(13)).rotationEffect(.degrees(a))
        }
    }
}
