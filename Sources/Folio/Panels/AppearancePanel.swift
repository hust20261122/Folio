import SwiftUI
import FolioReader

/// The "Aa" popover: palette and typesetting, applied live.
struct AppearancePanel: View {
    @ObservedObject var model: AppModel

    private var quiet: Color { Color(hex: model.theme.text2) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("", selection: $model.prefs.mode) { ForEach(AppearanceMode.allCases, id: \.self) { Text($0.name) } }
                .pickerStyle(.segmented).labelsHidden().buttonSizing(.flexible)
            VStack(alignment: .leading, spacing: 10) {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow { ForEach(Theme.light) { swatch($0) } }
                    GridRow { ForEach(Theme.dark) { swatch($0) } }
                }
                .padding(.horizontal, -3)
                HStack(spacing: 10) {
                    Text(model.theme.name).fontWeight(.semibold).foregroundStyle(Color(hex: model.theme.text))
                    Text(model.prefs.type.face == .auto ? model.theme.note : "字体已固定为" + model.prefs.type.face.name).foregroundStyle(quiet)
                }
                .font(.system(size: 12))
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
            slider("行距", $model.prefs.type.lineHeight, Typography.lineHeights, 0.05, String(format: "%.2f", model.prefs.type.lineHeight))
            slider("栏宽", $model.prefs.type.measure, Typography.measures, 20, "\(Int(model.prefs.type.measure))")
            HStack {
                Text("正文旁的目录").font(.system(size: 12)).foregroundStyle(Color(hex: model.theme.text))
                Spacer()
                Toggle("正文旁的目录", isOn: $model.prefs.outline).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
        }
        .padding(18)
        .frame(width: 352)
        .background(Color(hex: model.theme.raised))
        .tint(Color(hex: model.theme.accent))
    }

    private func slider(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ step: Double, _ shown: String) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.system(size: 12)).foregroundStyle(Color(hex: model.theme.text)).frame(width: 34, alignment: .leading)
            Slider(value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = ($0 / step).rounded() * step }), in: r).controlSize(.small).accessibilityLabel(name)
            Text(shown).font(.system(size: 12)).monospacedDigit().foregroundStyle(quiet).frame(width: 32, alignment: .trailing)
        }
    }

    /// Each theme introduces itself: its name, set in its own heading style.
    private func swatch(_ t: Theme) -> some View {
        let on = t.id == model.theme.id, type = model.prefs.type, text = Color(hex: t.text), accent = Color(hex: t.accent)
        return Button { withAnimation(.easeOut(duration: 0.2)) { model.pick(t) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if t.id == "paper" { Text("一").foregroundStyle(accent) }
                    if t.id == "ink" { Text("01").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(accent) }
                    Text(t.name).foregroundStyle(t.id == "ember" ? Color(hex: Theme.mix(t.text, t.accent, 0.82)) : text)
                }
                .font(Font(t.titleFont(t.id == "abyss" ? 20 : 18, type)))
                .fontWeight(t.id == "abyss" && !type.headSerif(in: t) ? .light : nil)
                .frame(height: 24)
                Rectangle().fill(t.id == "snow" ? Color(hex: t.line) : accent).frame(width: t.id == "snow" ? nil : 14, height: t.id == "snow" ? 1 : 1.5)
                    .opacity(t.id == "snow" || t.id == "celadon" ? 1 : 0).padding(.top, 4)
                Spacer(minLength: 4)
                ForEach([1.0, 0.86, 0.6], id: \.self) { w in
                    GeometryReader { g in Capsule().fill(Color(hex: t.text3).opacity(0.55)).frame(width: g.size.width * w, height: 2.5) }.frame(height: 2.5).padding(.top, 4.5)
                }
            }
            .padding(11).frame(maxWidth: .infinity).frame(height: 84)
            .background(Color(hex: t.bg), in: .rect(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
            .padding(3)
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: model.theme.accent), lineWidth: 2).opacity(on ? 1 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(t.note)
        .accessibilityLabel("\(t.name)，\(t.note)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
