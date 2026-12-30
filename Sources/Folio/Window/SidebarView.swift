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
                            Button { toggle(row) } label: {
                                HStack(spacing: 5) {
                                    Text(row.title).font(.system(size: 11, weight: .semibold))
                                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(row.open ? 90 : 0)).opacity(row.open ? 0 : 1)
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(Color(hex: theme.text3)).padding(.leading, 10).padding(.top, 18).padding(.bottom, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(.isHeader).accessibilityHint(row.open ? "收起" : "展开")
                        } else {
                            SidebarRowView(row: row, theme: theme, selected: row.shelf != nil && row.shelf == model.collection,
                                           select: { select(row) }, toggle: { toggle(row) })
                                .equatable()
                                .contextMenu { menu(row) }
                        }
                    }
                    if model.roots.isEmpty {
                        Text("把文件夹拖进来").font(.system(size: 12)).foregroundStyle(Color(hex: theme.text3)).padding(.leading, 10).padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
            .focusable().focused($focused).focusEffectDisabled()
            .onMoveCommand { move($0, rows, proxy) }
            // A link may lead to a project further down.
            .onChange(of: model.collection) { proxy.scrollTo(SidebarRow.id($1)) }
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
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
            .background { LinearGradient(stops: [.init(color: Color(hex: theme.side).opacity(0), location: 0), .init(color: Color(hex: theme.side), location: 0.3)], startPoint: .top, endPoint: .bottom) }
        }
        .background(Color(hex: theme.side).opacity(0.72).ignoresSafeArea())
    }

    // MARK: Rows

    private var rows: [SidebarRow] {
        var out = [
            SidebarRow(title: "今日", icon: .symbol("sun.horizon"), shelf: .today),
            SidebarRow(title: "新产出", icon: .symbol("sparkles"), shelf: .unread, count: model.unread.count, strong: true),
            SidebarRow(title: "全部文档", icon: .symbol("square.stack"), shelf: .all, count: model.snapshot.docs.count),
            SidebarRow(title: "最近阅读", icon: .symbol("clock"), shelf: .recent),
            SidebarRow(title: "收藏", icon: .symbol("star"), shelf: .favorites, count: model.favorites.isEmpty ? 0 : model.docs(in: .favorites).count),
        ]
        // Sections start open; closing one is what gets remembered.
        func section(_ title: String) -> Bool {
            let open = !model.expanded.contains("closed:" + title)
            out.append(SidebarRow(header: title, open: open))
            return open
        }
        let projects = model.snapshot.projects
        if !projects.isEmpty, section("项目") {
            var fresh: [String: Int] = [:]
            for d in model.snapshot.docs where model.unread.contains(d.path) { if let p = d.projectPath { fresh[p, default: 0] += 1 } }
            let all = model.expanded.contains("projects:all") || projects.count <= 12
            // The one in view is always among them.
            let shown = projects.enumerated().filter { all || $0 < 10 || model.collection == .project(path: $1.path, agent: nil) }.map(\.element)
            out += shown.map {
                SidebarRow(title: $0.title, icon: .tile(model.tint(path: $0.path)), shelf: .project(path: $0.path, agent: nil), count: fresh[$0.path] ?? 0, strong: true, path: $0.path)
            }
            if shown.count < projects.count { out.append(SidebarRow(more: "其余 \(projects.count - shown.count) 个项目", branch: "projects:all")) }
        }
        if !model.snapshot.agents.isEmpty, section("来源") { for g in model.snapshot.agents {
            let key = "agent:" + g.id, open = model.expanded.contains(key)
            out.append(SidebarRow(title: g.agent.name, icon: .agent(g.agent), shelf: .agent(g.id), count: g.count, branch: g.projects.isEmpty ? nil : key, open: open))
            guard open else { continue }
            out += g.projects.map { SidebarRow(title: $0.name, icon: .symbol("folder"), shelf: .project(path: $0.path, agent: g.id), count: $0.count, depth: 1, path: $0.path) }
        } }
        guard section("文件夹") else { return out }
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
        if let s = row.shelf { model.choose(s) } else { toggle(row) }
    }
    private func toggle(_ row: SidebarRow) {
        guard let key = row.branch else { return }
        withAnimation(.snappy(duration: 0.18)) {
            if model.expanded.contains(key) { model.expanded.remove(key) } else { model.expanded.insert(key) }
        }
    }
    private func move(_ d: MoveCommandDirection, _ rows: [SidebarRow], _ proxy: ScrollViewProxy) {
        let all = rows.filter { !$0.isHeader && $0.shelf != nil }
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
        case .project(let path, nil):
            reveal(path)
            Button("全部标记为已读") { model.markAllRead(model.docs(in: .project(path: path, agent: nil))) }.disabled(row.count == 0)
            Menu("颜色") {
                ForEach(Tint.all.indices, id: \.self) { i in
                    Toggle(Tint.names[i], isOn: Binding(get: { model.tint(path: path) == Tint.all[i] }, set: { _ in model.setTint(i, for: path) }))
                }
            }
        case .project(let path, _): reveal(path)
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

struct SidebarRow: Identifiable, Equatable {
    enum Icon: Equatable { case symbol(String), agent(Agent), tile(Tint) }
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

    static func id(_ s: Shelf) -> String { "\(s)" }
    init(header: String, open: Bool) { id = "header:" + header; title = header; isHeader = true; self.open = open; branch = "closed:" + header }
    init(more: String, branch: String) { id = branch; title = more; icon = .symbol("ellipsis"); self.branch = branch }
    init(title: String, icon: Icon, shelf: Shelf, count: Int = 0, strong: Bool = false, depth: Int = 0, branch: String? = nil, open: Bool = false, path: String? = nil) {
        id = SidebarRow.id(shelf)
        self.title = title; self.icon = icon; self.shelf = shelf; self.count = count; self.strong = strong
        self.depth = depth; self.branch = branch; self.open = open; self.path = path
    }
}

/// The sidebar is worked out anew whenever anything in the app changes; only rows that came out different are drawn again.
private struct SidebarRowView: View, Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.theme == b.theme && a.selected == b.selected }
    let row: SidebarRow, theme: Theme, selected: Bool
    let select: () -> Void, toggle: () -> Void

    var body: some View {
        let inset = CGFloat(row.depth) * 14
        // Rows of the two trees leave room for their disclosure arrow.
        let tree = switch row.shelf { case .agent, .folder: true; case .project(_, let a): a != nil; default: false }
        HStack(spacing: 9) {
            Group {
                switch row.icon {
                case .agent(let a): AgentGlyph(agent: a, size: 14)
                case .tile(let t): ProjectTile(title: row.title, tint: t, theme: theme, size: 20)
                case .symbol(let s): Image(systemName: s).font(.system(size: 14)).foregroundStyle(Color(hex: selected ? theme.accent : theme.text2))
                }
            }
            .frame(width: 20)
            Text(row.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Color(hex: theme.text))
                .lineLimit(1).truncationMode(tree ? .middle : .tail)
            Spacer(minLength: 4)
            if row.count > 0 {
                Text("\(row.count)").font(.system(size: 11, weight: row.strong ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(Color(hex: row.strong ? theme.accent : theme.text3))
            }
        }
        .padding(.leading, (tree ? 18 : 10) + inset).padding(.trailing, 10)
        .frame(height: 32)
        .background(selected ? Color(hex: theme.accent).opacity(theme.isDark ? 0.20 : 0.12) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in if !selected { select() } })
        .simultaneousGesture(TapGesture().onEnded { if selected { select() } })
        .simultaneousGesture(TapGesture(count: 2).onEnded(toggle))
        .overlay(alignment: .leading) {
            if row.branch != nil, row.shelf != nil {
                Button(action: toggle) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: theme.text3))
                        .rotationEffect(.degrees(row.open ? 90 : 0)).frame(width: 18, height: 32).contentShape(Rectangle())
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
