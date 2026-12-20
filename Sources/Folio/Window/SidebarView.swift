import SwiftUI
import FolioCore
import FolioReader

/// Drawn by hand instead of with `List`, so selection and icons follow the reading theme and not the system accent.
struct SidebarView: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        let rows = self.rows, theme = model.theme
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        if row.isHeader {
                            Text(row.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: theme.text3))
                                .padding(.leading, 8).padding(.top, 16).padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        } else {
                            SidebarRowView(row: row, theme: theme, selected: row.shelf == model.collection,
                                           select: { select(row) }, toggle: { toggle(row) })
                                .contextMenu { menu(row) }
                        }
                    }
                    if model.roots.isEmpty {
                        Text("还没有目录").font(.system(size: 12)).foregroundStyle(Color(hex: theme.text3)).padding(.leading, 28).padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
            .focusable().focused($focused).focusEffectDisabled()
            .onMoveCommand { move($0, rows, proxy) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { model.chooseFolder() } label: {
                    Label("添加目录", systemImage: "plus").font(.system(size: 12)).foregroundStyle(Color(hex: theme.text2)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("把一个文件夹加入资料库（⇧⌘O）。也可以直接拖进窗口。")
                Spacer()
                if !model.snapshot.isComplete { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    // MARK: Rows

    private var rows: [SidebarRow] {
        var out = [
            SidebarRow(title: "全部文档", icon: .symbol("tray.full"), shelf: .all, count: model.snapshot.docs.count),
            SidebarRow(title: "新产出", icon: .symbol("sparkles"), shelf: .unread, count: model.unread.count, strong: true),
            SidebarRow(title: "最近阅读", icon: .symbol("clock"), shelf: .recent),
            SidebarRow(title: "收藏", icon: .symbol("star"), shelf: .favorites, count: model.favorites.isEmpty ? 0 : model.docs(in: .favorites).count),
        ]
        if !model.snapshot.agents.isEmpty { out.append(SidebarRow(header: "Agents")) }
        for g in model.snapshot.agents {
            let key = "agent:" + g.id, open = model.expanded.contains(key)
            out.append(SidebarRow(title: g.agent.name, icon: .agent(g.agent), shelf: .agent(g.id), count: g.count, branch: g.projects.isEmpty ? nil : key, open: open))
            guard open else { continue }
            out += g.projects.map { SidebarRow(title: $0.name, icon: .symbol("folder"), shelf: .project(agent: g.id, path: $0.path), count: $0.count, depth: 1, path: $0.path) }
        }
        out.append(SidebarRow(header: "目录"))
        func walk(_ n: FolderNode, _ depth: Int) {
            let open = model.expanded.contains(n.path)
            let icon = Agent.find(model.tags[n.path]).map(SidebarRow.Icon.agent) ?? .symbol(depth == 0 ? "folder.fill" : "folder")
            out.append(SidebarRow(title: n.name, icon: icon, shelf: .folder(n.path), count: n.count, depth: depth, branch: n.children.isEmpty ? nil : n.path, open: open, path: n.path))
            if open { n.children.forEach { walk($0, depth + 1) } }
        }
        model.snapshot.folders.forEach { walk($0, 0) }
        return out
    }

    private func select(_ row: SidebarRow) {
        focused = true
        if let s = row.shelf, s != model.collection { model.collection = s }
    }
    private func toggle(_ row: SidebarRow) {
        guard let key = row.branch else { return }
        withAnimation(.snappy(duration: 0.18)) {
            if row.open { model.expanded.remove(key) } else { model.expanded.insert(key) }
        }
    }
    private func move(_ d: MoveCommandDirection, _ rows: [SidebarRow], _ proxy: ScrollViewProxy) {
        let all = rows.filter { !$0.isHeader }
        guard let i = all.firstIndex(where: { $0.shelf == model.collection }) else { if let f = all.first { select(f) }; return }
        func go(_ r: SidebarRow) { select(r); proxy.scrollTo(r.id) }
        switch d {
        case .up: if i > 0 { go(all[i - 1]) }
        case .down: if i + 1 < all.count { go(all[i + 1]) }
        case .right: if all[i].branch != nil { if !all[i].open { toggle(all[i]) } else if i + 1 < all.count { go(all[i + 1]) } }
        case .left:
            if all[i].open { toggle(all[i]) } else if all[i].depth > 0, let p = all[..<i].last(where: { $0.depth < all[i].depth }) { go(p) }
        @unknown default: break
        }
    }

    @ViewBuilder private func menu(_ row: SidebarRow) -> some View {
        switch row.shelf {
        case .unread: Button("全部标记为已读") { model.markAllRead(model.docs(in: .unread)) }.disabled(model.unread.isEmpty)
        case .agent(let id): Button("在侧栏中隐藏 \(row.title) 的用户目录") { model.setAgent(id, hidden: true) }
        case .project(_, let path): reveal(path)
        case .folder(let path):
            reveal(path)
            Menu("标记为产自") {
                ForEach(Agent.all) { a in
                    Toggle(a.name, isOn: Binding(get: { model.tags[path] == a.id }, set: { model.tag(path, $0 ? a.id : nil) }))
                }
                Divider()
                Toggle("不属于任何 agent", isOn: Binding(get: { model.tags[path] == "" }, set: { model.tag(path, $0 ? "" : nil) }))
            }
            if row.depth == 0 { Divider(); Button("从资料库移除") { model.removeRoot(path) } }
        default: EmptyView()
        }
    }
    private func reveal(_ path: String) -> some View {
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }
}

struct SidebarRow: Identifiable {
    enum Icon { case symbol(String), agent(Agent) }
    let id: String, title: String
    var isHeader = false
    var icon = Icon.symbol("")
    var shelf: Shelf?
    var count = 0, depth = 0
    var strong = false
    /// Key in `AppModel.expanded` when the row has children.
    var branch: String?
    var open = false
    var path: String?

    init(header: String) { id = "header:" + header; title = header; isHeader = true }
    init(title: String, icon: Icon, shelf: Shelf, count: Int = 0, strong: Bool = false, depth: Int = 0, branch: String? = nil, open: Bool = false, path: String? = nil) {
        id = "\(shelf)"
        self.title = title; self.icon = icon; self.shelf = shelf; self.count = count; self.strong = strong
        self.depth = depth; self.branch = branch; self.open = open; self.path = path
    }
}

private struct SidebarRowView: View {
    let row: SidebarRow, theme: Theme, selected: Bool
    let select: () -> Void, toggle: () -> Void

    var body: some View {
        let inset = CGFloat(row.depth) * 14
        HStack(spacing: 8) {
            Group {
                switch row.icon {
                case .agent(let a): AgentGlyph(agent: a, size: 14)
                case .symbol(let s): Image(systemName: s).font(.system(size: 14)).foregroundStyle(Color(hex: selected ? theme.accent : theme.text2))
                }
            }
            .frame(width: 20)
            Text(row.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Color(hex: theme.text))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if row.count > 0 {
                Text("\(row.count)").font(.system(size: 11, weight: row.strong ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(Color(hex: row.strong ? theme.accent : theme.text3))
            }
        }
        .padding(.leading, 18 + inset).padding(.trailing, 10)
        .frame(height: 30)
        .background(selected ? Color(hex: theme.accent).opacity(theme.isDark ? 0.20 : 0.12) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in if !selected { select() } })
        .simultaneousGesture(TapGesture(count: 2).onEnded(toggle))
        .overlay(alignment: .leading) {
            if row.branch != nil {
                Button(action: toggle) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: theme.text3))
                        .rotationEffect(.degrees(row.open ? 90 : 0)).frame(width: 18, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 2 + inset)
                .accessibilityLabel(row.open ? "收起" : "展开")
            }
        }
        .help(row.path?.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.count > 0 ? "\(row.title)，\(row.count)" : row.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }
}

struct AgentGlyph: View {
    let agent: Agent
    var size: CGFloat = 13
    var body: some View {
        Image(systemName: agent.symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(Color(nsColor: Theme.color(agent.color)))
    }
}
