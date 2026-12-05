import SwiftUI
import ZaCore

/// 左: 一番上にヘスティア本人（会話が新しい順）→ 担当（フォルダごと・フォルダの外は最後）→ ＋担当を足す・今日の使用量。
/// 状態は各担当のバッジで出す。フォルダは ▾／▸ でたためて、たたんだ見出しに確認待ち・動いているの数
/// 右クリック: 担当（フォルダへ移す・担当を外す）・フォルダの見出し（名前を変える・消す）・空き（新しいフォルダ）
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
                    let sections = model.sections
                    let hasFolders = sections.contains { $0.folder != nil }
                    ForEach(sections, id: \.folder) { sec in section(sec, hasFolders: hasFolders) }
                    // フォルダの外が空でも、見出しは出す（担当をフォルダから出す落とし先）
                    if hasFolders && !sections.contains(where: { $0.folder == nil }) { outsideHeader }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contextMenu { Button("新しいフォルダ…") { model.askNewFolder() } }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    TextLink(title: "＋ 担当を足す", size: 11) { model.askNewTanto() }
                    TextLink(title: "＋ フォルダ", size: 11) { model.askNewFolder() }
                }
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
        .contextMenu {
            if p.isWorking { Button("止める…") { model.confirmStopTask(r.key) } }
        }
    }

    @ViewBuilder
    private func section(_ sec: TantoSection, hasFolders: Bool) -> some View {
        if let f = sec.folder {
            folderHeader(f, sec)
            if !model.isCollapsed(f) {
                if sec.tantos.isEmpty {
                    Text("（空のフォルダ）").font(Theme.font(11)).foregroundStyle(Theme.gray2)
                        .padding(.leading, 26).padding(.vertical, 4)
                }
                ForEach(sec.tantos) { t in tantoRow(t, indent: 12) }
            }
        } else {
            if hasFolders {
                outsideHeader
            } else {
                Spacer().frame(height: 8)
            }
            ForEach(sec.tantos) { t in tantoRow(t, indent: 0) }
        }
    }

    /// 「フォルダの外」の見出し（アイコン無し）。ここへ落とすとフォルダから出る（フォルダなら最後へ）
    private var outsideHeader: some View {
        let hot = model.dropTarget == .outside
        return Text("フォルダの外").font(Theme.font(10.5, .bold)).foregroundStyle(Theme.gray)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(hot ? Theme.accent.opacity(0.18) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(hot ? Theme.accent : Color.clear, lineWidth: 1.5))
            .padding(.top, 8).padding(.bottom, 0)
            .contentShape(Rectangle())
            .onDrop(of: [.text], delegate: SidebarDropDelegate(target: .outside, model: model))
    }

    /// 落とす位置の線（担当の手前・フォルダの手前）
    private var dropLine: some View {
        Rectangle().fill(Theme.accent).frame(height: 2).padding(.horizontal, 4)
    }

    /// フォルダの見出し（▾／▸ でたたむ）。たたんでいるときは中の確認待ち・動いているの数
    private func folderHeader(_ f: String, _ sec: TantoSection) -> some View {
        let collapsed = model.isCollapsed(f)
        let c = model.counts(sec)
        return Button { model.toggleFolder(f) } label: {
            HStack(spacing: 3) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.gray)
                    .frame(width: 8, alignment: .center)
                Image(systemName: collapsed ? "folder.fill" : "folder")
                    .font(.system(size: 12)).foregroundStyle(Theme.accent)
                    .frame(width: 16, alignment: .center)
                Text(f).font(Theme.font(12, .bold)).foregroundStyle(Color(hex: 0x555555)).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if collapsed {
                    if c.waiting > 0 { miniBadge("確認待ち \(c.waiting)", .wait) }
                    if c.running > 0 { miniBadge("動いている \(c.running)", .run) }
                    if c.isEmpty {
                        Text("\(sec.tantos.count)").font(Theme.font(10)).foregroundStyle(Theme.gray2)
                    }
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 5)
            .hoverRow(selected: false, radius: 6)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if model.dropTarget == .folder(f), case .folder? = model.dragging { dropLine }
        }
        .overlay {
            if model.dropTarget == .folder(f), case .tanto? = model.dragging {
                RoundedRectangle(cornerRadius: 6).stroke(Theme.accent, lineWidth: 1.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.18)))
                    .allowsHitTesting(false)
            }
        }
        .padding(.top, 8)
        .onDrag {
            model.dragging = .folder(f); model.dropTarget = nil
            return NSItemProvider(object: f as NSString)
        }
        .onDrop(of: [.text], delegate: SidebarDropDelegate(target: .folder(f), model: model))
        .help(collapsed ? "開く" : "たたむ")
        .contextMenu {
            Button("名前を変える…") { model.askRenameFolder(f) }
            Button("フォルダを消す…") { model.confirmDeleteFolder(f) }
            Divider()
            Button("新しいフォルダ…") { model.askNewFolder() }
        }
    }

    /// たたんだ見出しの小さな数（バッジと同じ色で一回り小さく）
    private func miniBadge(_ text: String, _ kind: Badge.Kind) -> some View {
        let c = Theme.badgeColors(kind)
        return Text(text).font(Theme.font(9, .semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(c.fg).background(Capsule().fill(c.bg))
    }

    @ViewBuilder
    private func tantoRow(_ t: Tanto, indent: CGFloat) -> some View {
        let selected = model.selection == .tanto(t.id)
        let st = model.state(t.id)
        Button { model.selection = .tanto(t.id) } label: {
            HStack {
                Text(t.name).font(Theme.font(13)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                BadgeView(badge: TaskRules.tantoBadge(st, runningTasks: model.runningTaskCount(t.id), now: model.now))
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .hoverRow(selected: selected)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if model.dropTarget == .beforeTanto(t.id) { dropLine }
        }
        .onDrag {
            model.dragging = .tanto(t.id); model.dropTarget = nil
            return NSItemProvider(object: t.id as NSString)
        }
        .onDrop(of: [.text], delegate: SidebarDropDelegate(target: .beforeTanto(t.id), model: model))
        .padding(.leading, indent)
        .contextMenu { tantoMenu(t) }
        ForEach(model.visibleTasks(t.id), id: \.0.key) { (r, p) in taskRow(r, p).padding(.leading, indent) }
    }

    @ViewBuilder
    private func tantoMenu(_ t: Tanto) -> some View {
        let current = FolderRules.normalize(t.folder)
        let others = model.folderNames.filter { $0 != current }
        Menu("フォルダへ移す") {
            ForEach(others, id: \.self) { f in Button(f) { model.moveTanto(t.id, to: f) } }
            if !others.isEmpty { Divider() }
            Button("新しいフォルダ…") { model.askNewFolder(moving: t.id) }
            if current != nil {
                Divider()
                Button("フォルダから出す") { model.moveTanto(t.id, to: nil) }
            }
        }
        Divider()
        Button("担当を外す…") { model.confirmRemoveTanto(t.id) }
    }
}

/// 左の一覧のドロップ先。持ち上げているもの（model.dragging）に合うときだけ受ける
struct SidebarDropDelegate: DropDelegate {
    let target: AppModel.SidebarDrop
    let model: AppModel

    func validateDrop(info: DropInfo) -> Bool { model.canDrop(target) }
    func dropEntered(info: DropInfo) { if model.canDrop(target) { model.dropTarget = target } }
    func dropExited(info: DropInfo) { if model.dropTarget == target { model.dropTarget = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: model.canDrop(target) ? .move : .forbidden) }
    func performDrop(info: DropInfo) -> Bool { model.drop(on: target); return true }
}
