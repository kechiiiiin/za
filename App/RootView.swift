import SwiftUI
import AppKit
import ZaCore

/// 3列: 左に担当の一覧・真ん中に会話・右にメモ（しまう／出す・境目のドラッグで幅）
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var memo: MemoModel
    @ObservedObject private var fontScale = ZaFont.shared
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                SidebarView(model: model)
                Rectangle().fill(Theme.line).frame(width: 1)
                ConversationView(model: model, memo: memo)
                    .frame(minWidth: 360)
                if memo.shown {
                    Rectangle().fill(Theme.line).frame(width: 1)
                    splitter(windowWidth: geo.size.width)
                    MemoView(memo: memo, model: model)
                        .frame(width: min(memo.width, max(MemoModel.minWidth, geo.size.width * 0.75)))
                }
            }
            .overlay { if memo.paletteOpen { PaletteView(memo: memo) } }
            .overlay { if let a = model.ask { AskView(request: a) { model.ask = nil } } }
            .overlay { if let c = model.confirm { ConfirmView(request: c) { model.confirm = nil } } }
        }
        .background(Theme.bg)
        .environment(\.colorScheme, .light)
        .id(fontScale.scale)
    }

    private func splitter(windowWidth: CGFloat) -> some View {
        SplitterHandle(active: dragStart != nil)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if dragStart == nil { dragStart = memo.width }
                    memo.setWidth((dragStart ?? memo.width) - v.translation.width, windowWidth: windowWidth)
                }
                .onEnded { _ in dragStart = nil; memo.persist() })
            .onTapGesture(count: 2) { memo.resetWidth() }
    }
}

struct SplitterHandle: View {
    let active: Bool
    @State private var hovering = false
    var body: some View {
        Rectangle()
            .fill(active || hovering ? Color(hex: 0xe3c39f) : Color.white)
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { h in
                hovering = h
                if h { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .help("ドラッグで幅を変える・ダブルクリックで元の幅")
    }
}

/// ⌘O: 名前と全文検索・無ければ新しいページ
struct PaletteView: View {
    @ObservedObject var memo: MemoModel
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture { memo.closePalette() }
            VStack(alignment: .leading, spacing: 0) {
                TextField("ページの名前・本文を検索", text: $memo.query)
                    .textFieldStyle(.plain)
                    .font(Theme.font(15))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.accent, lineWidth: 2))
                    .focused($focused)
                    .onChange(of: memo.query) { _, _ in memo.runSearch() }
                    .onSubmit { memo.pick(memo.selectedHit) }
                    .onKeyPress(.downArrow) { memo.selectedHit = min(memo.paletteCount - 1, memo.selectedHit + 1); return .handled }
                    .onKeyPress(.upArrow) { memo.selectedHit = max(0, memo.selectedHit - 1); return .handled }
                    .onExitCommand { memo.closePalette() }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { results }
                }
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white).shadow(color: .black.opacity(0.3), radius: 20, y: 14))
            .padding(.top, 90)
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    @ViewBuilder
    private var results: some View {
        let q = memo.query.trimmingCharacters(in: .whitespaces)
        let names = memo.hits.enumerated().filter { $0.element.kind == .name }
        let bodies = memo.hits.enumerated().filter { $0.element.kind == .body }
        if !names.isEmpty {
            sec(q.isEmpty ? "最近開いた・ページ" : "ページの名前")
            ForEach(names, id: \.offset) { i, h in row(i) { pageLabel(h, q) } }
        }
        if !bodies.isEmpty {
            sec("本文（全文検索）")
            ForEach(bodies, id: \.offset) { i, h in row(i) { pageLabel(h, q) } }
        }
        if !q.isEmpty {
            sec("無ければ")
            row(memo.hits.count) {
                Text("＋「\(q)」という新しいページを作る（\(memo.newPageFolder)/）").font(Theme.font(13)).foregroundStyle(Theme.accent)
            }
        }
    }

    private func sec(_ s: String) -> some View {
        Text(s).font(Theme.font(10.5, .bold)).foregroundStyle(Theme.gray).padding(.horizontal, 4).padding(.top, 9).padding(.bottom, 3)
    }

    private func row<C: View>(_ i: Int, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(i == memo.selectedHit ? Theme.chip : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { memo.pick(i) }
    }

    private func pageLabel(_ h: Vault.Hit, _ q: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Vault.title(h.path)).font(Theme.font(13)).foregroundStyle(Theme.text).lineLimit(1)
            if let s = h.snippet, let m = h.snippetMatch {
                Text(Self.snippet(s, m)).font(Theme.font(10.5)).foregroundStyle(Theme.gray2).lineLimit(1)
            } else {
                Text(h.path).font(Theme.font(10.5)).foregroundStyle(Theme.gray2).lineLimit(1).truncationMode(.head)
            }
        }
    }

    static func snippet(_ s: String, _ m: NSRange) -> AttributedString {
        let ns = s as NSString
        var a = AttributedString("…" + ns.substring(to: m.location))
        var hit = AttributedString(ns.substring(with: m))
        hit.backgroundColor = Theme.hit
        hit.foregroundColor = Theme.text
        a += hit
        a += AttributedString(ns.substring(from: NSMaxRange(m)) + "…")
        return a
    }
}

/// 名前を聞く小窓
struct AskView: View {
    let request: AskRequest
    let close: () -> Void
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 8) {
                Text(request.label).font(Theme.font(13))
                TextField("", text: $value)
                    .textFieldStyle(.plain).font(Theme.font(15))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.accent, lineWidth: 2))
                    .focused($focused)
                    .onSubmit(done)
                    .onExitCommand(perform: close)
                HStack(spacing: 8) {
                    Spacer()
                    Button(action: close) {
                        Text("やめる").font(Theme.font(13)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: 0xcccccc)))
                    }.buttonStyle(.plain)
                    Button(action: done) {
                        Text(request.okTitle).font(Theme.font(13)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent))
                    }.buttonStyle(.plain)
                }
            }
            .padding(14)
            .frame(width: 420)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white).shadow(color: .black.opacity(0.3), radius: 20, y: 14))
            .padding(.top, 120)
        }
        .onAppear { value = request.initial; DispatchQueue.main.async { focused = true } }
    }

    private func done() {
        let v = value.trimmingCharacters(in: .whitespaces)
        close()
        if !v.isEmpty { request.done(v) }
    }
}

/// 確かめの小窓（担当を外す・フォルダを消す）。Enter で決める・Esc でやめる
struct ConfirmView: View {
    let request: ConfirmRequest
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 8) {
                Text(request.title).font(Theme.font(14, .bold)).foregroundStyle(Theme.text)
                Text(request.message).font(Theme.font(13)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button(action: close) {
                        Text("やめる").font(Theme.font(13)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: 0xcccccc)))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    Button(action: { close(); request.done() }) {
                        Text(request.okTitle).font(Theme.font(13)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                }.padding(.top, 4)
            }
            .padding(14)
            .frame(width: 420)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white).shadow(color: .black.opacity(0.3), radius: 20, y: 14))
            .padding(.top, 120)
        }
    }
}
