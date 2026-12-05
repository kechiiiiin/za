import SwiftUI
import ZaCore

/// 右: メモ帳（vault の Markdown をそのまま読み書き）
struct MemoView: View {
    @ObservedObject var memo: MemoModel
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                SmallButton(title: "☰ ページ") { memo.treeShown.toggle(); memo.persist() }
                Button { memo.openPalette() } label: {
                    Text("ページを開く ⌘O ／ 全文検索").font(Theme.font(11.5)).foregroundStyle(Color(hex: 0xaaaaaa))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.line, lineWidth: 1))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                SmallButton(title: "＋ 新しいページ") { askNewPage() }
                SmallButton(title: "しまう ▸") { memo.toggleShown() }
            }
            .padding(.bottom, 8)

            tabs.padding(.bottom, 8)

            HStack(alignment: .top, spacing: 10) {
                if memo.treeShown {
                    tree.frame(width: 170)
                    Rectangle().fill(Theme.faint).frame(width: 1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(memo.current ?? "ページを開いてください").font(Theme.font(10.5)).foregroundStyle(Theme.gray2)
                            .lineLimit(1).truncationMode(.head)
                        Spacer()
                        Text(memo.saveStatus).font(Theme.font(10.5)).foregroundStyle(Theme.gray2).fixedSize()
                    }
                    if memo.current != nil {
                        MarkdownEditor(text: memo.text, generation: memo.loadGeneration, flash: memo.flashLines,
                                       onEdit: { memo.edited($0) }, onLink: { memo.openLink($0) })
                    } else {
                        Spacer()
                    }
                    Text("[[リンク]] は ⌘クリック・自動で保存・⌘\\ でしまう／出す・境目をドラッグで幅")
                        .font(Theme.font(10.5)).foregroundStyle(Theme.gray2).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.white)
        .overlay(alignment: .bottomTrailing) {
            if let t = memo.toast {
                Text(t).font(Theme.font(11.5)).foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0x2b2b2b)))
                    .padding(14)
            }
        }
    }

    private func askNewPage() {
        model.ask = AskRequest(label: "新しいページの名前（\(memo.newPageFolder)/ に作ります）", okTitle: "作る") { name in
            memo.newPage(name: name)
        }
    }

    private var tabs: some View {
        FlowTabs(items: memo.tabs, current: memo.current,
                 onSelect: { memo.select($0) }, onClose: { memo.closeTab($0) }, onPlus: { memo.openPalette() })
    }

    private var tree: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                section("最近開いた")
                ForEach(memo.recent, id: \.self) { p in pageRow(p, depth: 0, indentBase: 6) }
                section("フォルダ")
                ForEach(memo.treeRows) { r in
                    switch r.kind {
                    case .folder(let count, let open):
                        Button { memo.toggleFolder(r.path) } label: {
                            HStack(spacing: 4) {
                                Text("\(open ? "▾" : "▸") \(Vault.title(r.path))/").font(Theme.font(12, .semibold))
                                    .foregroundStyle(Color(hex: 0x555555)).lineLimit(1)
                                Text("\(count)").font(Theme.font(12)).foregroundStyle(Color(hex: 0xaaaaaa))
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, 4 + CGFloat(r.depth) * 10).padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    case .page:
                        pageRow(r.path, depth: r.depth, indentBase: 18)
                    }
                }
            }
            .padding(.trailing, 6)
        }
    }

    private func section(_ s: String) -> some View {
        Text(s).font(Theme.font(10.5, .bold)).foregroundStyle(Theme.gray)
            .padding(.horizontal, 2).padding(.top, 8).padding(.bottom, 3)
    }

    private func pageRow(_ p: String, depth: Int, indentBase: CGFloat) -> some View {
        let on = p == memo.current
        return Button { memo.select(p); if !memo.tabs.contains(p) { memo.open(p) } } label: {
            Text(Vault.title(p)).font(Theme.font(12, on ? .semibold : .regular)).foregroundStyle(Theme.text)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, indentBase + CGFloat(depth) * 10).padding(.trailing, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Theme.chip : Color.clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// タブ（折り返す）
struct FlowTabs: View {
    let items: [String]
    let current: String?
    let onSelect: (String) -> Void
    let onClose: (String) -> Void
    let onPlus: () -> Void

    var body: some View {
        WrapLayout(spacing: 4) {
            ForEach(items, id: \.self) { p in
                let on = p == current
                HStack(spacing: 6) {
                    Text(Vault.title(p)).font(Theme.font(11.5)).lineLimit(1)
                    Button { onClose(p) } label: { Text("×").font(Theme.font(11.5)).opacity(0.6) }.buttonStyle(.plain)
                }
                .foregroundStyle(on ? Color.white : Color(hex: 0x555555))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? Theme.accent : Theme.faint))
                .contentShape(Rectangle())
                .onTapGesture { onSelect(p) }
            }
            Button(action: onPlus) {
                Text("＋").font(Theme.font(11.5)).foregroundStyle(Color(hex: 0x555555))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.faint))
            }.buttonStyle(.plain)
        }
    }
}

/// 左から詰めて、はみ出したら次の行へ
struct WrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 10000
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
