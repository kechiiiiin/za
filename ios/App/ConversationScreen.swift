import SwiftUI
import PhotosUI

/// ② 担当の会話（Mac と同じ中身）。下に依頼の欄
struct ConversationScreen: View {
    @ObservedObject var store: Store
    let id: String
    @State private var hasMarked = false
    /// PhotosPicker で選んだもの（読み込んで JPEG にしたら空に戻す）
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var loadingPhotos = 0
    @State private var photoNote: String?

    var body: some View {
        let tanto = store.tanto(id)
        let items = store.convs[id] ?? []
        let bubbles = store.bubbles(id)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if items.isEmpty && bubbles.isEmpty {
                            Text("まだ会話はありません").font(.system(size: 12)).foregroundStyle(Theme.gray2)
                                .frame(maxWidth: .infinity).padding(.top, 12)
                        }
                        ForEach(Array(items.filter { $0.k != "working" }.enumerated()), id: \.offset) { _, item in itemView(item) }
                        ForEach(bubbles) { b in
                            meBubble(b.text, photos: store.photos(b.id), count: b.attachments)
                            caption(b.caption, color: b.phase == .failed ? Theme.waitText : Theme.gray2)
                        }
                        // 作業中の行（Mac の runner が生きている間）があればそれを、無ければ走っている間「考えています」
                        if let w = ConvRules.working(items) {
                            workingRow(w)
                        } else if tanto?.status == "running" {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini).tint(Theme.accent)
                                Text("考えています…").font(.system(size: 12)).foregroundStyle(Theme.gray)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: items.count + bubbles.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            composer(tanto)
        }
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    VStack(spacing: 1) {
                        Text(tanto?.name ?? "").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                        if let t = tanto {
                            let b = TantoRules.badge(t, now: ctx.date)
                            Text(b.text).font(.system(size: 11)).foregroundStyle(Theme.badge(b.kind).fg)
                        }
                    }
                }
            }
        }
        .onAppear {
            store.openTanto = id
            Task { try? await store.refreshConv(id) }
        }
        .onDisappear { if store.openTanto == id { store.openTanto = nil } }
    }

    // MARK: 項目

    @ViewBuilder
    private func itemView(_ i: PhoneItem) -> some View {
        switch i.k {
        case "sep":
            Text("── \(i.text ?? "") ──").font(.system(size: 11)).foregroundStyle(Color(hex: 0xaaaaaa))
                .frame(maxWidth: .infinity).padding(.vertical, 2)
        case "restart":
            Text("── 新しい会話 ──").font(.system(size: 11)).foregroundStyle(Color(hex: 0xaaaaaa))
                .frame(maxWidth: .infinity).padding(.vertical, 2)
        case "me":
            // `添付:` の行（パス）は出さず、写真の枚数だけ小さな文字で
            let m = ConvRules.meText(i)
            meBubble(m.body, photos: [], count: m.photos)
            if let c = ConvRules.caption(i) { caption(c, color: Theme.gray2) }
        case "her":
            herBubble(i.text ?? "")
        case "tools":
            Text(ConvRules.toolsText(i)).font(.system(size: 12)).foregroundStyle(Theme.gray2).padding(.leading, 4)
        case "notice":
            VStack(spacing: 3) {
                Text(ConvRules.noticeTitle(i)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.noticeTitle)
                Text(i.text ?? "").font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.noticeBg))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.noticeLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .padding(.horizontal, 10)
        default:
            EmptyView()
        }
    }

    /// 「作業者が動いています · 最後の動き 1分前 · DaVinci を操作」。長く動きが無ければ控えめに「止まっているかも」
    private func workingRow(_ i: PhoneItem) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let w = ConvRules.workingText(i, now: ctx.date)
            HStack(alignment: .center, spacing: 6) {
                if w.stale {
                    Text("…").font(.system(size: 12)).foregroundStyle(Theme.gray2)
                } else {
                    ProgressView().controlSize(.mini).tint(Theme.accent)
                }
                Text(w.text).font(.system(size: 12)).foregroundStyle(w.stale ? Theme.gray2 : Theme.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 依頼の吹き出し。この iPhone から送った写真が手元にあれば縮小図を上に並べる。
    /// 本文が空で縮小図も無ければ（写真だけの依頼）「写真 n枚」
    @ViewBuilder
    private func meBubble(_ text: String, photos: [UIImage] = [], count: Int = 0) -> some View {
        if !photos.isEmpty {
            HStack(spacing: 4) {
                Spacer(minLength: 50)
                ForEach(Array(photos.enumerated()), id: \.offset) { _, img in
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: photos.count > 2 ? 64 : 96, height: photos.count > 2 ? 64 : 96)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        if !text.isEmpty || (photos.isEmpty && count > 0) {
            HStack {
                Spacer(minLength: 50)
                Group {
                    if text.isEmpty {
                        Label(ConvRules.photosText(count), systemImage: "photo")
                    } else {
                        Text(text)
                    }
                }
                .font(.system(size: 15)).foregroundStyle(.white).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16,
                                                   bottomTrailingRadius: 4, topTrailingRadius: 16).fill(Theme.accent))
            }
        }
    }

    private func caption(_ s: String, color: Color) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4).padding(.top, -4)
    }

    private func herBubble(_ text: String) -> some View {
        let m = ConvRules.marker(text)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                if !m.body.isEmpty {
                    Text(Self.inline(m.body)).font(.system(size: 15)).foregroundStyle(Theme.text).lineSpacing(3)
                }
                if let marker = m.marker {
                    Text(marker).font(.system(size: 15, weight: .bold))
                        .foregroundStyle(m.kind == .wait ? Theme.waitText : Theme.okText)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 4,
                                               bottomTrailingRadius: 16, topTrailingRadius: 16).fill(Theme.her))
            Spacer(minLength: 36)
        }
    }

    /// 太字などの行内の書式だけ生かす（Mac と同じ）
    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    // MARK: 依頼の欄

    private func composer(_ tanto: PhoneTanto?) -> some View {
        let text = Binding(get: { store.drafts[id] ?? "" }, set: { store.drafts[id] = $0 })
        let photos = store.picked[id] ?? []
        let room = ComposerPolicy.maxPhotos - photos.count
        let can = ComposerPolicy.canSend(text: text.wrappedValue, hasMarkedText: hasMarked, photos: photos.count) && loadingPhotos == 0
        return VStack(alignment: .leading, spacing: 8) {
            if !photos.isEmpty || loadingPhotos > 0 { pickedRow(photos) }
            if let n = photoNote { Text(n).font(.system(size: 11)).foregroundStyle(Theme.waitText).padding(.leading, 4) }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: max(1, room), matching: .images,
                             preferredItemEncoding: .compatible) {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 18)).foregroundStyle(room > 0 ? Theme.accent : Theme.gray2)
                        .frame(width: 36, height: 36)
                }
                .disabled(room <= 0)
                .accessibilityLabel("写真を選ぶ")
                ComposerField(text: text, hasMarkedText: $hasMarked, placeholder: "\(tanto?.name ?? "担当")への依頼を書く")
                    .frame(minHeight: 38)
                    .background(RoundedRectangle(cornerRadius: 19).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 19).stroke(Theme.line, lineWidth: 1))
                Button { store.send(id) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(can ? Theme.accent : Theme.accent.opacity(0.35)))
                }
                .disabled(!can)
                .accessibilityLabel("送る")
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 8)
        .background(Theme.bg.overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) })
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
    }

    /// 入力欄の上に並べる、選んだ写真（×で外す）
    private func pickedRow(_ photos: [PickedPhoto]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { p in
                    Image(uiImage: p.thumb).resizable().scaledToFill()
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            Button { store.removePhoto(id, p.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                            }
                            .offset(x: 6, y: -6)
                            .accessibilityLabel("写真を外す")
                        }
                }
                if loadingPhotos > 0 {
                    ProgressView().frame(width: 60, height: 60)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
                }
            }
            .padding(.top, 6).padding(.trailing, 6).padding(.leading, 2)
        }
    }

    /// 選んだ写真を読み込み、長辺 1600px の JPEG にして欄に足す（HEIC なども JPEG になる）
    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        loadingPhotos += items.count
        let key = id
        Task {
            for item in items {
                let data = try? await item.loadTransferable(type: Data.self)
                let jpeg = await Task.detached { data.flatMap { PhotoPrep.jpeg(from: $0) } }.value
                if let jpeg { store.addPhoto(key, jpeg: jpeg); photoNote = nil } else { photoNote = "読み込めない写真がありました" }
                loadingPhotos -= 1
            }
        }
    }
}

/// 依頼の欄（UITextView）。日本語の変換中（markedTextRange がある）を外へ知らせ、その間は送らせない。
/// 改行は改行のまま（送るのは右のボタンだけ）
struct ComposerField: UIViewRepresentable {
    @Binding var text: String
    @Binding var hasMarkedText: Bool
    let placeholder: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.font = .systemFont(ofSize: 16)
        v.backgroundColor = .clear
        v.textContainerInset = UIEdgeInsets(top: 9, left: 8, bottom: 9, right: 8)
        v.isScrollEnabled = false
        v.delegate = context.coordinator
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let p = UILabel()
        p.text = placeholder
        p.font = .systemFont(ofSize: 16)
        p.textColor = UIColor(white: 0.6, alpha: 1)
        p.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(p)
        NSLayoutConstraint.activate([p.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 13),
                                     p.topAnchor.constraint(equalTo: v.topAnchor, constant: 9)])
        context.coordinator.placeholder = p
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        if v.text != text && v.markedTextRange == nil { v.text = text }
        context.coordinator.placeholder?.isHidden = !v.text.isEmpty
        // 5行までは伸ばし、それより長ければ中でスクロール
        v.isScrollEnabled = v.contentSize.height > 140
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? 280
        let h = uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        return CGSize(width: w, height: min(max(38, h), 140))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerField
        weak var placeholder: UILabel?
        init(_ p: ComposerField) { parent = p }
        func textViewDidChange(_ v: UITextView) {
            parent.hasMarkedText = v.markedTextRange != nil
            parent.text = v.text
            placeholder?.isHidden = !v.text.isEmpty
        }
        func textViewDidChangeSelection(_ v: UITextView) {
            let marked = v.markedTextRange != nil
            if parent.hasMarkedText != marked { parent.hasMarkedText = marked }
        }
    }
}
