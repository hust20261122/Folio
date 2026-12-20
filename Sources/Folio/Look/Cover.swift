import AppKit
import SwiftUI
import FolioCore
import FolioReader

/// The colour a project is known by, everywhere in the app.
struct Tint: Hashable {
    let base: UInt32
    static let names = ["赭石", "靛蓝", "松绿", "紫棠", "胭脂", "藤黄", "黛灰", "石青", "驼褐", "橄榄"]
    static let all = [0xB4532A, 0x3F5F8A, 0x2F7A5F, 0x6A5499, 0xA83E4F, 0xA97A1F, 0x4A5568, 0x2C7A86, 0x7A6148, 0x66753A].map { Tint(base: $0) }
    /// For documents that belong to no project.
    static let none = Tint(base: 0x6B6F7A)

    func fill(_ t: Theme) -> UInt32 { t.isDark ? Theme.mix(base, t.bg, 0.16) : base }
    func onFill(_ t: Theme) -> UInt32 { Theme.mix(base, 0xFFFFFF, t.isDark ? 0.82 : 0.90) }
    func pale(_ t: Theme) -> UInt32 { Theme.mix(t.bg, base, t.isDark ? 0.26 : 0.15) }
    func onPale(_ t: Theme) -> UInt32 { t.isDark ? Theme.mix(base, 0xFFFFFF, 0.62) : Theme.mix(base, 0x000000, 0.38) }
}

/// Covers: a field of the project's colour and, for each kind of document, a figure of its own.
enum CoverArt {
    static func isSolid(_ k: DocKind) -> Bool { [.readme, .design, .report, .plan, .skill].contains(k) }
    static func ground(_ k: DocKind, _ tint: Tint, _ t: Theme) -> UInt32 { isSolid(k) ? tint.fill(t) : tint.pale(t) }
    static func ink(_ k: DocKind, _ tint: Tint, _ t: Theme) -> UInt32 { isSolid(k) ? tint.onFill(t) : tint.onPale(t) }

    /// `box` is where the figure goes, in a top-left coordinate system.
    static func figure(_ kind: DocKind, in box: CGRect, color: CGColor, _ c: CGContext) {
        let s = box.width
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: box.minX + x * s, y: box.minY + y * s) }
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            let r = CGRect(x: box.minX + x * s, y: box.minY + y * s, width: w * s, height: h * s)
            c.addPath(CGPath(roundedRect: r, cornerWidth: min(r.width, r.height) / 2, cornerHeight: min(r.width, r.height) / 2, transform: nil)); c.fillPath()
        }
        func dot(_ x: Double, _ y: Double, _ r: Double) { let o = p(x, y); c.fillEllipse(in: CGRect(x: o.x - r * s, y: o.y - r * s, width: 2 * r * s, height: 2 * r * s)) }
        func ring(_ x: Double, _ y: Double, _ r: Double, _ w: Double) { let o = p(x, y); c.setLineWidth(w * s); c.strokeEllipse(in: CGRect(x: o.x - r * s, y: o.y - r * s, width: 2 * r * s, height: 2 * r * s)) }
        c.setFillColor(color); c.setStrokeColor(color); c.setLineCap(.round); c.setLineJoin(.round)
        switch kind {
        case .readme: dot(0.5, 0.5, 0.27); ring(0.5, 0.5, 0.44, 0.06)
        case .design:
            c.saveGState(); c.clip(to: box)
            for r in [0.26, 0.50, 0.74, 0.96] { ring(1, 0, r, 0.085) }
            c.restoreGState()
        case .plan: for (i, (x, w)) in [(0.0, 0.46), (0.22, 0.56), (0.10, 0.40), (0.42, 0.58)].enumerated() { bar(x, 0.10 + Double(i) * 0.23, w, 0.115) }
        case .report: for (i, h) in [0.34, 0.56, 0.46, 0.76, 1.0].enumerated() { bar(Double(i) * 0.215, 1 - h, 0.135, h) }
        case .changelog:
            bar(0.17, 0.02, 0.05, 0.96)
            for (i, w) in [0.52, 0.36, 0.60].enumerated() { let y = 0.18 + Double(i) * 0.32; dot(0.195, y, 0.085); bar(0.38, y - 0.035, w, 0.07) }
        case .memory: for i in 0..<5 { for j in 0..<5 { dot(0.08 + Double(i) * 0.21, 0.08 + Double(j) * 0.21, 0.078 - hypot(Double(i) - 2.6, Double(j) - 2.2) * 0.018) } }
        case .instruction:
            c.setLineWidth(0.10 * s)
            for x in [0.08, 0.38, 0.68] { c.move(to: p(x, 0.18)); c.addLine(to: p(x + 0.26, 0.5)); c.addLine(to: p(x, 0.82)) }
            c.strokePath()
        case .skill:
            c.setLineWidth(0.085 * s)
            for i in 0..<8 { let a = Double(i) * .pi / 4; c.move(to: p(0.5 + cos(a) * 0.20, 0.5 + sin(a) * 0.20)); c.addLine(to: p(0.5 + cos(a) * 0.46, 0.5 + sin(a) * 0.46)) }
            c.strokePath()
        case .document: for (i, w) in [0.62, 1.0, 1.0, 0.86, 1.0, 0.48].enumerated() { bar(0, 0.05 + Double(i) * 0.175, w, 0.062) }
        }
    }

    /// The small cover in front of a row.
    static func thumb(_ kind: DocKind, _ tint: Tint, _ theme: Theme, in r: CGRect, _ c: CGContext) {
        c.saveGState()
        c.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)); c.clip()
        c.setFillColor(Theme.color(ground(kind, tint, theme)).cgColor); c.fill(r)
        let s = r.width * 0.5
        figure(kind, in: CGRect(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s), color: Theme.color(ink(kind, tint, theme), alpha: isSolid(kind) ? 0.88 : 0.78).cgColor, c)
        c.restoreGState()
    }

    private static var cache: [String: NSImage] = [:]
    /// Background of a large cover. The figure grows out of the upper right corner, clear of the title.
    @MainActor static func image(_ kind: DocKind, _ tint: Tint, _ theme: Theme, _ size: CGSize) -> NSImage {
        let key = "\(kind.rawValue)/\(tint.base)/\(theme.id)/\(Int(size.width))x\(Int(size.height))"
        if let hit = cache[key] { return hit }
        if cache.count > 160 { cache.removeAll() }
        let image = NSImage(size: size, flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor(Theme.color(ground(kind, tint, theme)).cgColor); c.fill(r)
            // Rings may run off the edge; anything made of strokes stays whole.
            let round = kind == .readme || kind == .design, s = min(size.width, size.height) * (round ? 0.62 : 0.44)
            figure(kind, in: round ? CGRect(x: r.maxX - s * 0.90, y: kind == .design ? 0 : -s * 0.10, width: s, height: s)
                                   : CGRect(x: r.maxX - s - 16, y: 16, width: s, height: s), color: Theme.color(ink(kind, tint, theme), alpha: isSolid(kind) ? 0.18 : 0.16).cgColor, c)
            return true
        }
        cache[key] = image
        return image
    }

    @MainActor static func thumbImage(_ kind: DocKind, _ tint: Tint, _ theme: Theme, _ size: CGSize) -> NSImage {
        let key = "t\(kind.rawValue)/\(tint.base)/\(theme.id)/\(Int(size.width))"
        if let hit = cache[key] { return hit }
        let image = NSImage(size: size, flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            thumb(kind, tint, theme, in: r, c)
            return true
        }
        cache[key] = image
        return image
    }

    static func letter(_ title: String) -> String { title.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "·" }
    static func tile(_ title: String, _ tint: Tint, _ theme: Theme, in r: CGRect, _ c: CGContext) {
        c.addPath(CGPath(roundedRect: r, cornerWidth: r.width * 0.28, cornerHeight: r.width * 0.28, transform: nil))
        c.setFillColor(Theme.color(tint.fill(theme)).cgColor); c.fillPath()
        let s = NSAttributedString(string: letter(title), attributes: [.font: NSFont.systemFont(ofSize: r.width * 0.58, weight: .semibold), .foregroundColor: Theme.color(tint.onFill(theme))])
        let b = s.size()
        s.draw(at: CGPoint(x: r.midX - b.width / 2, y: r.midY - b.height / 2))
    }
}

extension Theme {
    /// Looking a font up by description takes a while, and a page of covers asks for the same few again and again.
    @MainActor private static var fonts: [String: NSFont] = [:]
    @MainActor private func font(_ key: String, _ make: () -> NSFont) -> NSFont {
        if let f = Theme.fonts[key] { return f }
        let f = make()
        Theme.fonts[key] = f
        return f
    }

    /// Titles outside the page speak in the same voice as titles on it.
    @MainActor func titleFont(_ size: CGFloat, _ type: Typography) -> NSFont {
        let serif = type.headSerif(in: self)
        return font("title \(id) \(serif) \(size)") { makeTitleFont(size, serif) }
    }
    private func makeTitleFont(_ size: CGFloat, _ serif: Bool) -> NSFont {
        guard serif else {
            return .systemFont(ofSize: size, weight: id == "abyss" ? (size > 24 ? .light : .regular) : id == "snow" ? .bold : .semibold)
        }
        let latin = NSFontDescriptor(fontAttributes: [.family: "STIX Two Text", .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.bold]])
        return NSFont(descriptor: latin.addingAttributes([.cascadeList: [NSFontDescriptor(name: "STSongti-SC-Black", size: size)]]), size: size) ?? .systemFont(ofSize: size, weight: .bold)
    }
    /// Running text in the same voice.
    @MainActor func textFont(_ size: CGFloat, _ type: Typography) -> NSFont {
        let serif = type.bodySerif(in: self)
        return font("text \(serif) \(size)") { makeTextFont(size, serif) }
    }
    private func makeTextFont(_ size: CGFloat, _ serif: Bool) -> NSFont {
        guard serif else { return .systemFont(ofSize: size) }
        let latin = NSFontDescriptor(fontAttributes: [.family: "STIX Two Text"])
        return NSFont(descriptor: latin.addingAttributes([.cascadeList: [NSFontDescriptor(name: "STSongti-SC-Regular", size: size)]]), size: size * 1.05) ?? .systemFont(ofSize: size)
    }
}

/// A document as an object you can pick up.
struct CoverView: View {
    let doc: Doc, tint: Tint, theme: Theme, type: Typography
    var size = CGSize(width: 184, height: 128), titleSize: CGFloat = 17

    var body: some View {
        let ink = Color(hex: CoverArt.ink(doc.kind, tint, theme))
        VStack(alignment: .leading, spacing: 0) {
            Text(doc.kind.name).font(.system(size: 11, weight: .medium)).foregroundStyle(ink.opacity(0.78))
            Spacer(minLength: 6)
            Text(doc.title).font(Font(theme.titleFont(titleSize, type))).lineSpacing(2).lineLimit(3).foregroundStyle(ink)
                .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
        }
        .padding(size.height > 160 ? 16 : 13)
        .frame(width: size.width, height: size.height)
        .background { Image(nsImage: CoverArt.image(doc.kind, tint, theme, size)) }
        .clipShape(.rect(cornerRadius: 10))
    }
}

struct ProjectTile: View {
    let title: String, tint: Tint, theme: Theme
    var size: CGFloat = 20
    var body: some View {
        Text(CoverArt.letter(title)).font(.system(size: size * 0.58, weight: .semibold)).foregroundStyle(Color(hex: tint.onFill(theme)))
            .frame(width: size, height: size).background(Color(hex: tint.fill(theme)), in: .rect(cornerRadius: size * 0.28))
    }
}

/// Stands in for `@State` (see SettingsWindow).
@MainActor final class Flag: ObservableObject { @Published var on = false }
