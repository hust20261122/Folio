import AppKit
import Combine
import SwiftUI
import FolioCore
import FolioReader

@MainActor
final class ReaderViewController: NSViewController {
    private let model: AppModel
    private var bag = Set<AnyCancellable>()
    private var findBar: NSHostingView<FindBar>?
    private let find = FindModel()

    init(model: AppModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedView()
        let web = model.reader.webView
        web.translatesAutoresizingMaskIntoConstraints = false
        web.setAccessibilityLabel("正文")
        root.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor), web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            web.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor), web.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        web.extraMenuItems = { [model] in model.current.map { DocActions.menu(for: $0, includeState: false) } ?? [] }
        web.unregisterDraggedTypes()   // drops belong to the window
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.$theme.sink { [weak self] t in (self?.view as? ThemedView)?.color = Theme.color(t.bg) }.store(in: &bag)
        model.$current.map { $0?.path }.removeDuplicates().dropFirst().sink { [weak self] _ in self?.hideFind(restoreFocus: false) }.store(in: &bag)
        find.$query.dropFirst().removeDuplicates().sink { [model] q in if q.isEmpty { model.reader.clearFind() } else { model.reader.find(q) } }.store(in: &bag)
        model.reader.onEscape = { [weak self] in self?.hideFind(restoreFocus: true) }
    }

    func showFind() {
        if findBar == nil {
            let bar = NSHostingView(rootView: FindBar(find: find, model: model, step: { [weak self] in self?.step($0) }, close: { [weak self] in self?.hideFind(restoreFocus: true) }))
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.sizingOptions = [.intrinsicContentSize]
            view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            ])
            findBar = bar
            if !find.query.isEmpty { model.reader.find(find.query) }
        }
        find.focus += 1
    }

    private func hideFind(restoreFocus: Bool) {
        guard let bar = findBar else { return }
        bar.removeFromSuperview()
        findBar = nil
        if restoreFocus { model.reader.clearFind(); view.window?.makeFirstResponder(model.reader.webView) }
    }

    func step(_ d: Int) { model.reader.findStep(d) }
}

@MainActor
final class FindModel: ObservableObject {
    @Published var query = ""
    @Published var focus = 0
}

struct FindBar: View {
    @ObservedObject var find: FindModel
    @ObservedObject var model: AppModel
    let step: (Int) -> Void, close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("页内查找", text: $find.query)
                .textFieldStyle(.plain).font(.system(size: 13)).frame(width: 180).focused($focused)
                .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1); focused = true }
                .onExitCommand(perform: close)
            Text(find.query.isEmpty ? "" : model.findTotal == 0 ? "无结果" : "\(model.findIndex)/\(model.findTotal)")
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 34, alignment: .trailing)
            Group {
                Button { step(-1) } label: { Image(systemName: "chevron.up") }.help("上一个（⇧⌘G）")
                Button { step(1) } label: { Image(systemName: "chevron.down") }.help("下一个（⌘G）")
            }
            .disabled(model.findTotal == 0)
            Button(action: close) { Image(systemName: "xmark") }.help("关闭（Esc）")
        }
        .buttonStyle(.borderless).font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
        .padding(4)
        .onAppear { focused = true }
        .onChange(of: find.focus) { focused = true }
    }
}
