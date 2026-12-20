import SwiftUI
import FolioReader

/// The "Aa" popover: palette and typesetting, applied live.
struct AppearancePanel: View {
    @ObservedObject var model: AppModel

    private var quiet: Color { Color(hex: model.theme.text2) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("", selection: $model.prefs.mode) { ForEach(AppearanceMode.allCases, id: \.self) { Text($0.name) } }
                .pickerStyle(.segmented).labelsHidden()
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { ForEach(Theme.light) { swatch($0) } }
                GridRow { ForEach(Theme.dark) { swatch($0) } }
            }
            Rectangle().fill(Color(hex: model.theme.line)).frame(height: 1)
            HStack {
                Picker("", selection: $model.prefs.type.face) { ForEach(Typography.Face.allCases, id: \.self) { Text($0.name) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                ControlGroup {
                    Button { model.zoom(-1) } label: { Image(systemName: "textformat.size.smaller") }
                    Button { model.zoom(1) } label: { Image(systemName: "textformat.size.larger") }
                }
                .frame(width: 90)
                Text("\(Int(model.prefs.type.size))").font(.system(size: 12)).monospacedDigit().foregroundStyle(quiet).frame(width: 20)
            }
            slider("行距", "line.3.horizontal", $model.prefs.type.lineHeight, Typography.lineHeights, 0.05, String(format: "%.2f", model.prefs.type.lineHeight))
            slider("栏宽", "arrow.left.and.right", $model.prefs.type.measure, Typography.measures, 20, "\(Int(model.prefs.type.measure))")
            Toggle("显示目录", isOn: $model.prefs.outline).toggleStyle(.switch).controlSize(.mini).font(.system(size: 12)).foregroundStyle(Color(hex: model.theme.text))
        }
        .padding(18)
        .frame(width: 304)
        .background(Color(hex: model.theme.raised))
        .tint(Color(hex: model.theme.accent))
    }

    private func slider(_ name: String, _ symbol: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ step: Double, _ shown: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(quiet).frame(width: 18)
            Slider(value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = ($0 / step).rounded() * step }), in: r).controlSize(.small).accessibilityLabel(name)
            Text(shown).font(.system(size: 12)).monospacedDigit().foregroundStyle(quiet).frame(width: 32, alignment: .trailing)
        }
        .help(name)
    }

    private func swatch(_ t: Theme) -> some View {
        let on = t.id == model.theme.id
        return Button { model.pick(t) } label: {
            VStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("文").font(.system(size: 17, weight: .bold, design: .serif)).foregroundStyle(Color(hex: t.text))
                    HStack(spacing: 4) {
                        Capsule().fill(Color(hex: t.accent)).frame(width: 18, height: 4)
                        Capsule().fill(Color(hex: t.text3).opacity(0.6)).frame(width: 26, height: 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(hex: t.bg), in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color(hex: model.theme.accent) : Color.primary.opacity(0.13), lineWidth: on ? 2 : 1) }
                Text(t.name).font(.system(size: 11, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color(hex: model.theme.text) : quiet)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(t.name) · \(t.note)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
