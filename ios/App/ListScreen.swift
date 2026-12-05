import SwiftUI

/// ① 担当の一覧（Mac と同じフォルダごと・フォルダの外は最後）。状態は各担当のバッジ。
/// フォルダは ▾／▸ でたためて、たたんだ見出しに確認待ち・動いているの数。上に Mac とのつながり
struct ListScreen: View {
    @ObservedObject var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(store.link.text)
                        .font(.system(size: 13))
                        .foregroundStyle(store.link.isClosed ? Theme.waitText : (store.link == .unknown ? Theme.gray : Theme.okText))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20).padding(.bottom, 4)
                if let e = store.error {
                    Text(e).font(.system(size: 12)).foregroundStyle(Theme.waitText)
                        .padding(.horizontal, 20).padding(.top, 2)
                }
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    VStack(alignment: .leading, spacing: 0) {
                        let sections = TantoRules.sections(store.tantos)
                        ForEach(sections, id: \.folder) { sec in
                            let collapsed = sec.folder.map { store.collapsedFolders.contains($0) } ?? false
                            header(sec, collapsed: collapsed, hasFolders: sections.contains { $0.folder != nil })
                            if !collapsed {
                                VStack(spacing: 0) {
                                    ForEach(Array(sec.tantos.enumerated()), id: \.element.id) { i, t in
                                        if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 16) }
                                        NavigationLink(value: t.id) { row(t, now: store.demo ? Date() : ctx.date) }
                                            .buttonStyle(.plain)
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                                .padding(.horizontal, 14)
                            }
                        }
                    }
                }
                if store.tantos.isEmpty && store.error == nil {
                    Text("担当はまだ届いていません。Mac の座を開くと並びます")
                        .font(.system(size: 13)).foregroundStyle(Theme.gray).padding(20)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Theme.bg)
        .navigationTitle("座")
        .refreshable { await store.refresh() }
    }

    /// フォルダの見出し（押すとたたむ／開く）。フォルダの外は「フォルダの外」（フォルダが1つも無ければ出さない）
    @ViewBuilder
    private func header(_ sec: PhoneSection, collapsed: Bool, hasFolders: Bool) -> some View {
        if let f = sec.folder {
            Button { withAnimation(.easeOut(duration: 0.15)) { store.toggleFolder(f) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.gray).frame(width: 14)
                    Image(systemName: collapsed ? "folder.fill" : "folder")
                        .font(.system(size: 16)).foregroundStyle(Theme.accent).frame(width: 22)
                    Text(f).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(hex: 0x555555))
                        .lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 4)
                    if collapsed {
                        let c = TantoRules.counts(sec.tantos)
                        if c.waiting > 0 { BadgeView(badge: PhoneBadge("確認待ち \(c.waiting)", .wait)) }
                        if c.running > 0 { BadgeView(badge: PhoneBadge("動いている \(c.running)", .run)) }
                        if c.waiting == 0 && c.running == 0 {
                            Text("\(sec.tantos.count)").font(.system(size: 12)).foregroundStyle(Theme.gray2)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if hasFolders {
            Text("フォルダの外").font(.system(size: 13)).foregroundStyle(Theme.gray)
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)
        } else {
            Spacer().frame(height: 12)
        }
    }

    private func row(_ t: PhoneTanto, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(t.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                BadgeView(badge: TantoRules.badge(t, now: now))
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: 0xc7c0b8))
            }
            if !t.preview.isEmpty {
                Text(t.preview).font(.system(size: 14)).foregroundStyle(Theme.gray).lineLimit(1).truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
