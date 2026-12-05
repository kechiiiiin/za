import SwiftUI

/// ① 担当の一覧（確認待ち／動いている／そのほか）。上に Mac とのつながり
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
                        ForEach(TantoRules.grouped(store.tantos), id: \.title) { g in
                            Text(g.title).font(.system(size: 13)).foregroundStyle(Theme.gray)
                                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)
                            VStack(spacing: 0) {
                                ForEach(Array(g.tantos.enumerated()), id: \.element.id) { i, t in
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
