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

    @ViewBuilder
    private func header(_ key: String) -> some View {
        if let r = model.currentTask { taskHeader(r) } else { leaderHeader(key) }
    }

    /// タスクを開いたとき: 「#n 何をするか」・作業中 n分／済み・作業者（〇〇のタスク）・← 指示役の会話へ
    private func taskHeader(_ r: TaskRecord) -> some View {
        let title = "#\(r.number) \(r.title)"
        let parentName = model.tantos.first { $0.id == r.parent }?.name ?? r.parent
        return HStack(spacing: 10) {
            Text(title).font(Theme.font(16, .bold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
            BadgeView(badge: TaskRules.badge(model.taskPhase(r), now: model.now, header: true))
            Text("作業者（\(parentName)のタスク）").font(Theme.font(11)).foregroundStyle(Theme.gray).lineLimit(1).fixedSize()
            TextLink(title: "← 指示役の会話へ", size: 11) { model.selection = .tanto(r.parent) }
            Spacer(minLength: 4)
            if model.canStopTask(r.key) {
                SmallButton(title: "■ 止める") { model.confirmStopTask(r.key) }
                    .help("作業者をいま止めます（確かめてから）")
            }
            SmallButton(title: memo.shown ? "メモをしまう ▸" : "◂ メモを出す") { memo.toggleShown() }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
    }

    private func leaderHeader(_ key: String) -> some View {
        let st = model.state(key)
        let tanto = model.currentTanto
        let title = model.isHestia ? (model.currentThread?.title ?? "ヘスティア") : (tanto?.name ?? "")
        let who = model.isHestia ? "ヘスティア" : "指示役：\(tanto?.name ?? "")担当のヘスティア"
        let page: String? = model.isHestia ? model.config.hestiaPage : tanto?.handoff
        return HStack(spacing: 10) {
            Text(title).font(Theme.font(16, .bold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                .frame(minWidth: min(CGFloat(title.count) * 17 * ZaFont.shared.scale, 260 * ZaFont.shared.scale), alignment: .leading)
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
        let st = model.state(key)
        let workers = Dictionary(uniqueKeysWithValues: WorkerRow.rows(t, now: model.now, pidAlive: alive).map { ($0.id, $0) })
        let toolRows = Dictionary(uniqueKeysWithValues: ToolRow.rows(t, now: model.now, pidAlive: alive).map { ($0.id, $0) })
        let task = model.currentTask
        // 指示役の会話には作業者の行を出さない（タスクの方で見る）。タスクは最初の依頼を「指示役：…」に分ける
        let split = task != nil ? TaskConversation.split(t.items) : (lead: nil, rest: t.items)
        let shown = model.currentTanto != nil ? LeaderConversation.items(split.rest) : split.rest
        let rows = Self.displayRows(shown, transcript: t)
        let pending = model.pendingRequest[key]
        let working = task.map { model.taskPhase($0).isWorking } ?? st.isRunning
        let toolRunning = toolRows.values.contains { $0.phase == .working }
        // 作業中の行: runner が生きていて、指示役が返事を締めた後（裏の作業者を待っている）か、作業者の中が動いている。
        // 出すときは「考えています」を出さない（重ねない）
        let workingLine = task == nil ? WorkingLine.of(t, pidAlive: alive, midTurn: model.currentTanto != nil) : nil
        let showWorking = workingLine != nil && !t.isStreaming && !toolRunning
        let showThinking = working && !t.isStreaming && !toolRunning && workingLine == nil
            && (model.currentTanto != nil || !workers.values.contains { $0.phase == .working })
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let lead = split.lead {
                            Text("── 指示役から頼まれたこと ──").font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                                .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 2)
                            leadBubble(lead, width: geo.size.width - 32)
                        }
                        if t.items.isEmpty && queued.isEmpty && pending == nil {
                            Text(task != nil ? "作業者が動き出すのを待っています"
                                 : model.currentTanto?.rules.contains("_new.md") == true
                                 ? "まだ会話はありません。最初の会話で、何をする担当か・どこで作業するか・任せる範囲を一緒に決めます"
                                 : "まだ会話はありません。最初の依頼を書いてください")
                                .font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                                .frame(maxWidth: .infinity).padding(.top, 6)
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            rowView(row, transcript: t, workers: workers, tools: toolRows, width: geo.size.width - 32)
                        }
                        if let pending {
                            let (body, atts) = MessageAttachments.split(pending)
                            VStack(alignment: .trailing, spacing: 2) {
                                meBubble(body, attachments: atts, width: geo.size.width - 32)
                                if model.pendingViaInbox[key] == true {
                                    Text("次の区切りで渡します").font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
                                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4)
                                }
                            }
                        }
                        ForEach(queued) { q in
                            let (body, atts) = MessageAttachments.split(q.text)
                            meBubble((body.isEmpty ? "" : body + "\n") + "（順番待ち）", attachments: atts, width: geo.size.width - 32)
                        }
                        if showThinking { thinkingRow(t) }
                        if showWorking, let workingLine { workingRow(workingLine) }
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

    /// 「考えています… 0:12」。経過は直前の出来事（文・道具・作業者）から、なければ依頼から
    private func thinkingRow(_ t: Transcript) -> some View {
        let since = Self.lastEventTime(t) ?? model.now
        let seconds = max(0, model.now.timeIntervalSince(since))
        return HStack(spacing: 5) {
            Spinner(size: 13, color: Theme.accent)
            Text("考えています… \(Self.clock(seconds))")
                .font(Theme.font(11)).foregroundStyle(Color(hex: 0xbbbbbb))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 「作業者が動いています · 最後の動き 1分前 · DaVinci を操作」。長く動きが無ければ控えめな色で「止まっているかも」
    private func workingRow(_ w: WorkingLine) -> some View {
        let stale = w.isStale(now: model.now)
        return HStack(spacing: 5) {
            if stale {
                Text("…").font(Theme.font(11)).foregroundStyle(Theme.gray2).frame(width: 13)
            } else {
                Spinner(size: 13, color: Theme.accent)
            }
            Text(w.text(now: model.now))
                .font(Theme.font(11)).foregroundStyle(stale ? Theme.gray2 : Theme.gray)
                .lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// items の中で最後に起きたこと（文・道具・作業者）の時刻。無ければ依頼の時刻
    static func lastEventTime(_ t: Transcript) -> Date? {
        var at = t.lastRequestAt
        for item in t.items {
            switch item {
            case .assistant(_, let d): if let d { at = d }
            case .worker(let id):
                if let w = t.workers[id] { at = w.end ?? w.start ?? at }
            case .tool(let id):
                if let c = t.tools[id] { at = c.end ?? c.start ?? at }
            default: break
            }
        }
        return at
    }

    // MARK: 道具の行のたたみ

    /// 会話の並びを、道具の行はたたみも考えた表示の単位に直す。連続する道具はいつも1件でもたたむ
    enum DisplayRow { case item(ConvItem); case toolFold([String], key: String) }

    static func displayRows(_ items: [ConvItem], transcript t: Transcript) -> [DisplayRow] {
        var rows: [DisplayRow] = []
        var i = 0
        while i < items.count {
            guard case .tool(let firstID) = items[i] else { rows.append(.item(items[i])); i += 1; continue }
            var ids: [String] = []
            var j = i
            while j < items.count, case .tool(let id) = items[j] { ids.append(id); j += 1 }
            rows.append(.toolFold(ids, key: "g-\(firstID)"))
            i = j
        }
        return rows
    }

    @ViewBuilder
    private func rowView(_ row: DisplayRow, transcript t: Transcript, workers: [String: WorkerRow],
                         tools: [String: ToolRow], width: CGFloat) -> some View {
        switch row {
        case .item(let item):
            itemView(item, transcript: t, workers: workers, width: width)
        case .toolFold(let ids, let key):
            toolFoldView(ids, key: key, tools: tools, transcript: t)
        }
    }

    /// 連続する道具のまとまり。済み「▸ 道具 N件」（失敗があれば「· ✗ N件」を赤で）／
    /// 走っている「▸ 道具 N件 · いま: 動詞 要約」＋回る印。押すと開き、1行ずつ全部並ぶ
    private func toolFoldView(_ ids: [String], key: String, tools: [String: ToolRow], transcript t: Transcript) -> some View {
        let open = model.expandedToolGroups.contains(key)
        let group = ToolGroup.make(ids.compactMap { tools[$0] })
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if open { model.expandedToolGroups.remove(key) } else { model.expandedToolGroups.insert(key) }
            } label: {
                HStack(spacing: 4) {
                    Text(open ? "▾" : "▸").font(Theme.font(11)).foregroundStyle(Color(hex: 0x999999))
                    Text("道具 \(group.count)件").font(Theme.font(11)).foregroundStyle(Color(hex: 0x999999))
                    if group.isRunning {
                        Text("· いま: \(group.currentVerb) \(group.currentSummary)")
                            .font(Theme.font(11)).foregroundStyle(Color(hex: 0x999999))
                            .lineLimit(1).truncationMode(.middle)
                        Spinner(size: 11, color: Theme.accent)
                    } else if group.failedCount > 0 {
                        Text("· ✗ \(group.failedCount)件").font(Theme.font(11)).foregroundStyle(Theme.waitText)
                    }
                }
            }.buttonStyle(.plain)
            if open {
                ForEach(ids, id: \.self) { id in
                    if let r = tools[id] { toolRowView(r, call: t.tools[id]) }
                }
            }
        }
    }

    /// 道具1行: 小さな印＋日本語の動詞＋要約。押すと tool_result の頭を見せる
    private func toolRowView(_ row: ToolRow, call: ToolCall?) -> some View {
        let open = model.expandedTools.contains(row.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(row.icon).font(Theme.font(11))
                Text(row.verb).font(Theme.font(11)).foregroundStyle(Color(hex: 0x999999))
                Text(row.summary).font(Theme.font(11)).foregroundStyle(Color(hex: 0x999999))
                    .lineLimit(1).truncationMode(.middle)
                switch row.phase {
                case .working: Spinner(size: 13, color: Theme.accent)
                case .finished: Text("✓").font(Theme.font(11)).foregroundStyle(Color(hex: 0xaaaaaa))
                case .failed: Text("✗").font(Theme.font(11)).foregroundStyle(Theme.waitText)
                case .interrupted: Text("中断").font(Theme.font(10.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                }
                Spacer(minLength: 2)
                if call?.result != nil || row.phase == .failed {
                    TextLink(title: open ? "▾" : "▸", color: Color(hex: 0x999999), size: 11) {
                        if open { model.expandedTools.remove(row.id) } else { model.expandedTools.insert(row.id) }
                    }
                }
            }
            if open {
                Text(Self.toolDetail(call))
                    .font(Theme.mono(10.5)).foregroundStyle(Color(hex: 0x666666))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white))
            }
        }
    }

    /// tool_result の頭 20行ほど。長ければ「…」
    static func toolDetail(_ c: ToolCall?) -> String {
        guard let c, let r = c.result?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else { return "（まだありません）" }
        let lines = r.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 20 else { return r }
        return lines.prefix(20).joined(separator: "\n") + "\n…"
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
        case .request(let text, _, let injected, let phone):
            VStack(alignment: .trailing, spacing: 2) {
                if let text {
                    let (body, atts) = MessageAttachments.split(text)
                    meBubble(body, attachments: atts, width: width)
                } else {
                    meBubble("（依頼の本文は記録されていません）", width: width)
                }
                if injected || phone {
                    Text([phone ? "iPhone から" : nil, injected ? "作業の途中で渡しました" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4)
                }
            }
        case .stopped:
            Text("── あなたが止めました ──").font(Theme.font(10.5, .semibold)).foregroundStyle(Theme.badgeColors(.stop).fg)
                .frame(maxWidth: .infinity).padding(.vertical, 4)
        case .taskNotice(let number, let text, _, let injected):
            taskNoticeView(number: number, text: text, injected: injected, width: width)
        case .assistant(let text, _):
            herBubble(text, width: width)
        case .worker(let id):
            if let row = workers[id] { workerView(row, worker: t.workers[id]) }
        case .tool:
            EmptyView() // displayRows() が先に .tool をたたみ／道具の行にしているので、ここには来ない
        }
    }

    /// タスクの作業者からの知らせ（利用者の吹き出しとは分ける）: 中央寄せの小さな知らせ行。長ければ4行でたたむ
    private func taskNoticeView(number: Int?, text: String, injected: Bool, width: CGFloat) -> some View {
        let id = "notice-\(number ?? 0)-\(text.hashValue)"
        let open = model.expandedTools.contains(id)
        let long = text.split(separator: "\n", omittingEmptySubsequences: false).count > 4 || text.count > 240
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text("⚑").font(Theme.font(10.5)).foregroundStyle(Theme.accent)
                Text(number.map { "タスク #\($0) からの知らせ" } ?? "タスクからの知らせ")
                    .font(Theme.font(10.5, .semibold)).foregroundStyle(Color(hex: 0x8a4b0f))
                if injected {
                    Text("・作業の途中で渡しました").font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
                }
            }
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(Theme.font(11.5)).foregroundStyle(Color(hex: 0x555555))
                .lineSpacing(3)
                .lineLimit(open || !long ? nil : 4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if long {
                TextLink(title: open ? "▴ たたむ" : "▾ 全文を見る", color: Color(hex: 0x999999), size: 10.5) {
                    if open { model.expandedTools.remove(id) } else { model.expandedTools.insert(id) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.worker))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hestiaBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .frame(maxWidth: max(160, width * 0.68))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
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

    /// タスクの最初: 指示役が作業者に頼んだこと（左に線・薄い茶の地）
    private func leadBubble(_ text: String, width: CGFloat) -> some View {
        HStack {
            HStack(spacing: 0) {
                Rectangle().fill(Theme.accent).frame(width: 3)
                (Text("指示役：").bold() + Text(text))
                    .font(Theme.font(13)).foregroundStyle(Theme.text)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 7)
            }
            .background(Theme.worker)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                              bottomTrailingRadius: 12, topTrailingRadius: 12))
            .frame(maxWidth: max(120, width * 0.82), alignment: .leading)
            Spacer(minLength: 0)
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
                        .font(Theme.mono(11)).foregroundStyle(Color(hex: 0x555555))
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
        let inboxPending = model.inboxCount(key)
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
                              placeholder: model.isTask ? "この作業者に話しかける（指示役を通さず直接）"
                                : model.isHestia ? "ヘスティアに話しかける" : "\(model.currentTanto?.name ?? "")への依頼を書く",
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
                Text(inboxPending > 0 ? "次の区切りで渡す依頼 \(inboxPending)件" : "").font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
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
    var size: CGFloat = 13
    var color: Color = Theme.text
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            let a = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Text("◌").font(.system(size: size * ZaFont.shared.scale)).foregroundStyle(color).rotationEffect(.degrees(a))
        }
    }
}
