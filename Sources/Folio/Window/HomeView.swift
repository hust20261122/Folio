import SwiftUI
import FolioCore
import FolioReader

/// 今日: where reading starts. What to pick up again, what the agents wrote, what else moved.
struct HomeView: View {
    @ObservedObject var model: AppModel
    /// What lies further down joins a moment later, so that the page itself comes up at once.
    @StateObject private var settled = Flag()

    var body: some View {
        let theme = model.theme, shown = Contents(model)
        GeometryReader { geo in
            let width = min(geo.size.width - 2 * max(32, min(64, geo.size.width * 0.06)), 1000)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading(shown, theme, width)
                    if let d = shown.resume { Resume(doc: d, model: model, narrow: width < 560).padding(.top, 26) }
                    if !shown.fresh.isEmpty {
                        section("新产出", shown.fresh, width, theme, more: shown.freshTotal > shown.fresh.count ? "全部 \(shown.freshTotal) 篇" : nil) { model.choose(.unread) }
                    }
                    if !shown.latest.isEmpty, settled.on || shown.fresh.isEmpty {
                        section(shown.fresh.isEmpty ? "最近更新" : "更早", shown.latest, width, theme, more: "全部 \(model.snapshot.docs.count) 篇") { model.choose(.all) }
                    }
                    if model.snapshot.docs.isEmpty { empty(theme) }
                }
                .frame(width: max(width, 100), alignment: .leading)
                .padding(.top, 26).padding(.bottom, 64)
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear { DispatchQueue.main.async { settled.on = true } }
        .background(Color(hex: theme.bg).ignoresSafeArea())
        .tint(Color(hex: theme.accent))
    }

    private func heading(_ c: Contents, _ theme: Theme, _ width: CGFloat) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(c.weekday).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(hex: theme.accent))
                Text(c.date).font(Font(theme.titleFont(40, model.prefs.type))).foregroundStyle(Color(hex: theme.text))
                Text(c.summary).font(.system(size: 13.5)).foregroundStyle(Color(hex: theme.text2)).padding(.top, 2)
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 24)
            if width > 520 { Button { NSApp.sendAction(#selector(AppDelegate.quickOpen(_:)), to: nil, from: nil) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                    Text("搜索标题或正文").font(.system(size: 13))
                    Spacer(minLength: 20)
                    Text("⌘K").font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Color(hex: theme.text3))
                .padding(.horizontal, 13).frame(width: 230, height: 34)
                .background(Color(hex: theme.surface), in: .capsule).contentShape(.capsule)
            }
            .buttonStyle(.plain) }
        }
    }

    private func section(_ title: String, _ docs: [Doc], _ width: CGFloat, _ theme: Theme, more: String?, _ go: @escaping () -> Void) -> some View {
        // Whole columns of equal covers, however wide the window.
        let gap: CGFloat = 20, columns = max(2, Int((width + gap) / (190 + gap))), side = ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let docs = docs.count > columns ? Array(docs.prefix(docs.count / columns * columns)) : docs
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Font(theme.titleFont(18, model.prefs.type))).foregroundStyle(Color(hex: theme.text)).accessibilityAddTraits(.isHeader)
                Spacer()
                if let more {
                    Button(action: go) { Text(more).font(.system(size: 12)).foregroundStyle(Color(hex: theme.text3)).contentShape(Rectangle()) }.buttonStyle(.plain)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: gap, alignment: .topLeading), count: columns), alignment: .leading, spacing: 26) {
                ForEach(docs) { d in
                    DocCard(doc: d, project: model.projectTitle(d), date: RelativeDate.string(d.modified), tint: model.tint(d), theme: theme, type: model.prefs.type, width: side,
                            favorite: model.favorites.contains(d.path), unread: model.unread.contains(d.path)).equatable()
                }
            }
        }
        .padding(.top, 44)
    }

    private func empty(_ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.snapshot.isComplete ? "资料库还是空的" : "正在整理资料库").font(Font(theme.titleFont(20, model.prefs.type))).foregroundStyle(Color(hex: theme.text))
            Text(model.snapshot.isComplete ? "把一个文件夹拖进窗口，里面的 Markdown 就会出现在这里。" : "如果系统询问能否访问“文稿”，请点“允许”。")
                .font(.system(size: 13.5)).foregroundStyle(Color(hex: theme.text2))
            if model.snapshot.isComplete { Button("添加目录…") { model.chooseFolder() }.padding(.top, 6) }
        }
        .padding(.top, 60)
    }

    /// What the page shows, worked out once per redraw.
    @MainActor private struct Contents {
        let weekday: String, date: String, summary: String, resume: Doc?, fresh: [Doc], freshTotal: Int, latest: [Doc]
        init(_ m: AppModel) {
            let now = Date(), c = Calendar.current.dateComponents([.month, .day, .weekday], from: now)
            weekday = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"][c.weekday! - 1]
            date = "\(c.month!)\u{2009}月\u{2009}\(c.day!)\u{2009}日"
            // What agents note down for themselves counts, but does not need a cover here.
            let all = m.snapshot.docs.filter { $0.kind != .memory }, new = m.docs(in: .unread), unread = new.filter { $0.kind != .memory }
            let resume = m.resume
            self.resume = resume
            fresh = Array(unread.filter { $0.path != resume?.path }.prefix(10)); freshTotal = new.count
            let taken = Set(fresh.map(\.path) + [resume?.path].compactMap { $0 })
            latest = Array(all.lazy.filter { !taken.contains($0.path) }.prefix(10))
            let projects = Set(new.compactMap(\.projectPath)).count
            summary = !new.isEmpty ? "\(new.count) 篇新产出" + (projects > 1 ? "，来自 \(projects) 个项目" : "")
                : all.first.map { "没有新产出，最近一次更新在\(RelativeDate.string($0.modified, now: now))" } ?? " "
        }
    }
}

/// The one thing to go on with.
private struct Resume: View {
    let doc: Doc
    @ObservedObject var model: AppModel
    let narrow: Bool
    @StateObject private var hover = Flag()

    var body: some View {
        let theme = model.theme, progress = model.progress(doc)
        Button { model.open(doc) } label: {
            HStack(alignment: .top, spacing: 26) {
                if !narrow { CoverView(doc: doc, tint: model.tint(doc), theme: theme, type: model.prefs.type, size: CGSize(width: 156, height: 200), titleSize: 18) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(progress > 0.03 && progress < 0.96 ? "继续阅读" : "上次读的").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: theme.accent))
                    Text(doc.title).font(Font(theme.titleFont(26, model.prefs.type))).foregroundStyle(Color(hex: theme.text)).lineLimit(2).padding(.top, 8)
                    Text(doc.excerpt).font(Font(theme.textFont(14.5, model.prefs.type))).lineSpacing(6).foregroundStyle(Color(hex: theme.text2)).lineLimit(3).padding(.top, 10)
                    Spacer(minLength: 14)
                    HStack(spacing: 12) {
                        if progress > 0.03, progress < 0.96 {
                            Capsule().fill(Color(hex: theme.line)).frame(width: narrow ? 80 : 150, height: 4)
                                .overlay(alignment: .leading) { Capsule().fill(Color(hex: theme.accent)).frame(width: (narrow ? 80 : 150) * progress, height: 4) }
                            Text("读到 \(Int(progress * 100))%")
                        }
                        Text([model.projectTitle(doc).flatMap { $0 == doc.title ? nil : $0 }, model.lastOpened(doc).map { let s = RelativeDate.string($0); return s + (s.last!.isNumber ? " 读过" : "读过") }].compactMap { $0 }.joined(separator: " · "))
                    }
                    .font(.system(size: 12)).monospacedDigit().lineLimit(1).foregroundStyle(Color(hex: theme.text3))
                }
                .multilineTextAlignment(.leading).frame(maxWidth: 560, maxHeight: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.system(size: 14, weight: .medium)).foregroundStyle(Color(hex: hover.on ? theme.bg : theme.text2))
                    .frame(width: 38, height: 38).background(Color(hex: hover.on ? theme.accent : theme.surface), in: .circle).frame(maxHeight: .infinity)
            }
            .frame(height: narrow ? 176 : 200).padding(.vertical, 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(Color(hex: theme.text)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: theme.line)).frame(height: 1) }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover.on = h } }
        .contextMenu { DocMenu(doc: doc) }
        .accessibilityLabel("继续阅读 \(doc.title)")
    }
}

private struct DocCard: View, Equatable {
    let doc: Doc, project: String?, date: String, tint: Tint, theme: Theme, type: Typography, width: CGFloat, favorite: Bool, unread: Bool
    @StateObject private var hover = Flag()

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.doc == b.doc && a.project == b.project && a.date == b.date && a.tint == b.tint && a.theme == b.theme && a.type == b.type && a.width == b.width && a.favorite == b.favorite && a.unread == b.unread
    }

    var body: some View {
        Button { AppModel.shared.open(doc) } label: {
            VStack(alignment: .leading, spacing: 0) {
                CoverView(doc: doc, tint: tint, theme: theme, type: type, size: CGSize(width: width, height: (width * 0.68).rounded()), titleSize: 17)
                    .offset(y: hover.on ? -3 : 0)
                    .background { if hover.on { RoundedRectangle(cornerRadius: 10).fill(.black.opacity(theme.isDark ? 0.5 : 0.22)).padding(.horizontal, 8).padding(.top, 12).offset(y: 6).blur(radius: 10).transition(.opacity) } }
                Text(doc.excerpt.isEmpty ? doc.fileName : doc.excerpt).font(.system(size: 12)).lineSpacing(2.5).lineLimit(2, reservesSpace: true)
                    .foregroundStyle(Color(hex: theme.text2)).padding(.top, 10)
                HStack(spacing: 5) {
                    if let a = Agent.find(doc.agent) { AgentGlyph(agent: a, size: 9) }
                    Text([project, date].compactMap { $0 }.joined(separator: " · ")).lineLimit(1).monospacedDigit()
                }
                .font(.system(size: 11)).foregroundStyle(Color(hex: theme.text3)).padding(.top, 6)
            }
            .frame(width: width, alignment: .leading).multilineTextAlignment(.leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { hover.on = h } }
        .contextMenu { DocMenu(doc: doc) }
        .accessibilityLabel("\(doc.title)，\(doc.kind.name)")
        .help(doc.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    }
}

private struct DocMenu: View {
    let doc: Doc
    var body: some View {
        let model = AppModel.shared
        Button(model.favorites.contains(doc.path) ? "取消收藏" : "收藏") { model.toggleFavorite(doc.path) }
        Button(model.unread.contains(doc.path) ? "标记为已读" : "标记为未读") { model.setUnread(doc, !model.unread.contains(doc.path)) }
        Divider()
        Button("在访达中显示") { DocActions.reveal(doc) }
        Button("拷贝路径") { DocActions.copyPath(doc) }
    }
}
