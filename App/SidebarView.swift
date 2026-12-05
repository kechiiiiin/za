import SwiftUI
import ZaCore

/// 左: 一番上にヘスティア本人（会話が新しい順）→ 担当（確認待ち／動いている／そのほか）→ ＋担当を足す・今日の使用量
struct SidebarView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("座").font(Theme.font(17, .bold)).foregroundStyle(Theme.text)
                .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 10)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    hestiaRow
                    ForEach(model.threads) { t in threadRow(t) }
                    TextLink(title: "＋ 新しい会話", size: 11.5) { model.newThread() }
                        .padding(.leading, 18).padding(.top, 4).padding(.bottom, 6)
                    let list = model.sortedTantos
                    let g = { (t: Tanto, s: TantoState) in TaskRules.group(s, runningTasks: model.runningTaskCount(t.id)) }
                    group("確認待ち", list.filter { g($0.0, $0.1) == 0 })
                    group("動いている", list.filter { g($0.0, $0.1) == 1 })
                    group("そのほか", list.filter { g($0.0, $0.1) == 2 })
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 6) {
                TextLink(title: "＋ 担当を足す", size: 11) { model.askNewTanto() }
                Text(String(format: "今日 $%.2f（API 換算の目安）", model.usageToday))
                    .font(Theme.font(11)).foregroundStyle(Color(hex: 0x777777))
            }.padding(6)
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        .frame(width: 230)
        .frame(maxHeight: .infinity)
        .background(Theme.side)
    }

    private var hestiaRow: some View {
        let selected = model.isHestia
        return Button {
            if !selected, let t = model.threads.first { model.selection = .hestia(t.key) }
        } label: {
            HStack {
                Text("ヘスティア").font(Theme.font(13)).foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                BadgeView(badge: Badge.of(model.hestiaState, now: model.now, hestia: true))
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .hoverRow(selected: selected, base: .white)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? Color.clear : Theme.hestiaBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 2)
    }

    private func threadRow(_ t: HestiaThread) -> some View {
        let selected = model.selection == .hestia(t.key)
        let st = model.state(t.key)
        return Button { model.selection = .hestia(t.key) } label: {
            HStack(spacing: 6) {
                Text(t.title).font(Theme.font(12, selected ? .semibold : .regular)).foregroundStyle(Color(hex: 0x444444))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if st.isRunning {
                    BadgeView(badge: Badge.of(st, now: model.now, hestia: true))
                } else {
                    Text(HestiaThread.whenLabel(t.updated, now: model.now)).font(Theme.font(10)).foregroundStyle(Theme.gray2)
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 5)
            .hoverRow(selected: selected, radius: 6)
        }.buttonStyle(.plain)
    }

    /// 担当の下にぶら下がるタスクの行（#番号 何をするか ・ n分／済み）
    private func taskRow(_ r: TaskRecord, _ p: TaskPhase) -> some View {
        let selected = model.selection == .task(r.key)
        return Button { model.selection = .task(r.key) } label: {
            HStack(spacing: 6) {
                Text("#\(r.number) \(r.title)").font(Theme.font(11.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Color(hex: 0x555555))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                BadgeView(badge: TaskRules.badge(p, now: model.now))
            }
            .padding(.leading, 22).padding(.trailing, 8).padding(.vertical, 4)
            .hoverRow(selected: selected, radius: 6)
        }.buttonStyle(.plain)
    }

    @ViewBuilder
    private func group(_ label: String, _ items: [(Tanto, TantoState)]) -> some View {
        if !items.isEmpty {
            Text(label).font(Theme.font(10.5, .bold)).foregroundStyle(Theme.gray)
                .padding(.horizontal, 6).padding(.top, 12).padding(.bottom, 4)
            ForEach(items, id: \.0.id) { (t, st) in
                let selected = model.selection == .tanto(t.id)
                Button { model.selection = .tanto(t.id) } label: {
                    HStack {
                        Text(t.name).font(Theme.font(13)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer(minLength: 4)
                        BadgeView(badge: TaskRules.tantoBadge(st, runningTasks: model.runningTaskCount(t.id), now: model.now))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .hoverRow(selected: selected)
                }.buttonStyle(.plain)
                ForEach(model.visibleTasks(t.id), id: \.0.key) { (r, p) in taskRow(r, p) }
            }
        }
    }
}
