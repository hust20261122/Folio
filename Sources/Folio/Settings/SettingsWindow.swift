import AppKit
import SwiftUI
import FolioCore
import FolioReader

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    static func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: .shared))
            let w = NSWindow(contentViewController: host)
            w.title = "设置"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// `@State` needs a compiler plugin that ships only with Xcode; an observable object does the same job.
@MainActor
private final class Draft: ObservableObject { @Published var ignored = "" }

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @StateObject private var draft = Draft()

    private static let codeFonts: [String] = {
        let wanted = ["Maple Mono NF CN", "Maple Mono NF", "Maple Mono", "JetBrains Mono", "Fira Code", "Cascadia Code", "Sarasa Mono SC", "Menlo", "Monaco"]
        let have = Set(NSFontManager.shared.availableFontFamilies)
        return wanted.filter(have.contains)
    }()

    var body: some View {
        Form {
            Section("阅读") {
                Picker("代码字体", selection: $model.prefs.type.codeFont) {
                    Text("SF Mono").tag("")
                    ForEach(SettingsView.codeFonts, id: \.self) { Text($0).tag($0) }
                }
                Toggle(isOn: $model.prefs.keepLineBreaks) {
                    Text("单个换行也分行")
                    Text("标准 Markdown 会把相邻的行连成一段。随手记的笔记适合打开。")
                }
                Toggle(isOn: $model.prefs.remoteImages) {
                    Text("加载网络图片")
                    Text("默认关闭：Folio 不联网，网络图片显示为可点按的标签。打开后，图片所在的网站会知道你在看。")
                }
            }
            Section {
                ForEach(model.roots, id: \.self) { r in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(r.replacingOccurrences(of: NSHomeDirectory(), with: "~")).truncationMode(.middle).lineLimit(1)
                        Spacer()
                        Button { model.removeRoot(r) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("从资料库移除，不删除任何文件")
                    }
                }
                Button("添加目录…") { model.chooseFolder() }
            } header: { Text("目录") } footer: { Text("只读取 Markdown 文件。依赖、构建产物和缓存目录会自动跳过。").foregroundStyle(.secondary) }
            Section("Agent 的用户目录") {
                let home = model.home
                let present = Agent.all.filter { a in a.homes.contains { FileManager.default.fileExists(atPath: home + "/" + $0) } }
                ForEach(present) { a in
                    Toggle(isOn: Binding(get: { !model.hiddenAgents.contains(a.id) }, set: { model.setAgent(a.id, hidden: !$0) })) {
                        HStack { AgentGlyph(agent: a).frame(width: 18); Text(a.name); Text(a.homes.map { "~/" + $0 }.joined(separator: "、")).foregroundStyle(.tertiary) }
                    }
                }
                if present.isEmpty { Text("没有发现 agent 的用户目录").foregroundStyle(.secondary) }
            }
            Section {
                TextField("文件夹名", text: $draft.ignored, prompt: Text("例如 archive, drafts")).onSubmit(applyIgnored)
            } header: { Text("额外忽略") } footer: { Text("用逗号分隔，按回车生效。").foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
        .tint(Color(hex: model.theme.accent))
        .onAppear { draft.ignored = model.ignored.joined(separator: ", ") }
        .onDisappear(perform: applyIgnored)
    }

    private func applyIgnored() {
        model.setIgnored(draft.ignored.split { ",，、".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}
