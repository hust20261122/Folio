import AppKit

/// One palette for the whole window: native panes and the page share it.
public struct Theme: Identifiable, Hashable, Sendable {
    public let id: String, name: String, note: String, isDark: Bool
    /// Page, list pane, code & table surface, floating panels.
    public let bg: UInt32, list: UInt32, surface: UInt32, raised: UInt32
    public let text: UInt32, text2: UInt32, text3: UInt32
    /// Hairline, table-head rule, quote bar.
    public let line: UInt32, rule: UInt32, quote: UInt32
    public let accent: UInt32, mark: UInt32
    public let blue: UInt32, green: UInt32, purple: UInt32, amber: UInt32, red: UInt32
    public let keyword: UInt32, string: UInt32, number: UInt32, comment: UInt32, function: UInt32, type: UInt32, attr: UInt32

    public static let light: [Theme] = [
        Theme(id: "snow", name: "素白", note: "瑞士式黑体，标题厚重", isDark: false,
              bg: 0xFFFFFF, list: 0xFAFAFB, surface: 0xF5F5F7, raised: 0xFFFFFF,
              text: 0x1E1F24, text2: 0x585A66, text3: 0x8F919D, line: 0xE7E7EC, rule: 0xC9CAD3, quote: 0xD9DAE2,
              accent: 0x4B55C8, mark: 0xFFE897,
              blue: 0x2F6BD8, green: 0x1F8656, purple: 0x7B4FC9, amber: 0xA86A00, red: 0xC93A3A,
              keyword: 0x9A3A9E, string: 0x2B7A4B, number: 0xB0561A, comment: 0x8F919D, function: 0x3558C9, type: 0x0E7587, attr: 0x8A5A12),
        Theme(id: "paper", name: "宣纸", note: "通篇宋体，朱砂序号", isDark: false,
              bg: 0xFBF8F1, list: 0xF6F1E7, surface: 0xF3EDE0, raised: 0xFFFDF8,
              text: 0x2B2620, text2: 0x655C50, text3: 0x978C7B, line: 0xE7DECE, rule: 0xCFC2AB, quote: 0xDCCFB8,
              accent: 0xAE432D, mark: 0xF8E09A,
              blue: 0x3A6A94, green: 0x52773A, purple: 0x7D5594, amber: 0x9C6612, red: 0xB23A34,
              keyword: 0x9B3B5A, string: 0x587530, number: 0xA85B1C, comment: 0x978C7B, function: 0x35678C, type: 0x82601B, attr: 0x78508F),
        Theme(id: "celadon", name: "青瓷", note: "宋体标题，黑体正文", isDark: false,
              bg: 0xF5F9F6, list: 0xEEF4F0, surface: 0xE9F1EC, raised: 0xFCFEFC,
              text: 0x1C2824, text2: 0x50635B, text3: 0x7F938A, line: 0xDAE5DF, rule: 0xB9CBC2, quote: 0xC5D8CE,
              accent: 0x1F7A5C, mark: 0xE6EC9C,
              blue: 0x2A6C9C, green: 0x2C7D4B, purple: 0x6C589F, amber: 0x8C6A12, red: 0xB5443E,
              keyword: 0x8A4585, string: 0x3B7436, number: 0x9E5C20, comment: 0x7F938A, function: 0x1E6A8E, type: 0x2B7268, attr: 0x7B6115),
    ]
    public static let dark: [Theme] = [
        Theme(id: "ink", name: "玄墨", note: "黑体，等宽编号", isDark: true,
              bg: 0x1B1C1F, list: 0x17181B, surface: 0x25262A, raised: 0x2A2B30,
              text: 0xDCDDE2, text2: 0xA3A5AF, text3: 0x747682, line: 0x2F3036, rule: 0x4A4C55, quote: 0x43454E,
              accent: 0x9CA6FF, mark: 0x685A1F,
              blue: 0x7FAEF8, green: 0x73C493, purple: 0xBB9AF2, amber: 0xDDB062, red: 0xEC8484,
              keyword: 0xD699DE, string: 0x93C98F, number: 0xE3AA78, comment: 0x747682, function: 0x8FB4F7, type: 0x73C6CE, attr: 0xD6BC7D),
        Theme(id: "ember", name: "暖夜", note: "通篇宋体，炉火色标题", isDark: true,
              bg: 0x211D19, list: 0x1C1916, surface: 0x2C2722, raised: 0x322C27,
              text: 0xE4DACC, text2: 0xB0A392, text3: 0x7F7467, line: 0x38322B, rule: 0x574D42, quote: 0x4E453A,
              accent: 0xE89E6E, mark: 0x67501F,
              blue: 0x8DB3D4, green: 0xA4BC78, purple: 0xC6A0CC, amber: 0xDFB064, red: 0xE38474,
              keyword: 0xDE9AA6, string: 0xABC07C, number: 0xE6AC6C, comment: 0x7F7467, function: 0x94BAD4, type: 0xD9B978, attr: 0xC4A6D0),
        Theme(id: "abyss", name: "深海", note: "纤细的大标题", isDark: true,
              bg: 0x101821, list: 0x0D141C, surface: 0x192430, raised: 0x1E2A37,
              text: 0xD3DEE8, text2: 0x94A6B7, text3: 0x647789, line: 0x22303D, rule: 0x3B4D5E, quote: 0x34485A,
              accent: 0x64BCEA, mark: 0x4F5A1E,
              blue: 0x72B4F5, green: 0x6CC5A1, purple: 0xB2A1EF, amber: 0xD8B46A, red: 0xEA8587,
              keyword: 0xC4A0EE, string: 0x8CCBA0, number: 0xE5B07E, comment: 0x647789, function: 0x7CC0F3, type: 0x6FCBC8, attr: 0xD4C085),
    ]
    public static let all = light + dark
    public static func find(_ id: String) -> Theme? { all.first { $0.id == id } }

    public static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    static func css(_ hex: UInt32) -> String { String(format: "#%06X", hex) }
    public static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        [16, 8, 0].reduce(0) { out, s in
            let x = Double(a >> UInt32(s) & 255), y = Double(b >> UInt32(s) & 255)
            return out | UInt32((x * (1 - t) + y * t).rounded()) << UInt32(s)
        }
    }

    // MARK: Character. A theme is more than a palette: it also picks the typefaces (see reader.css for the rest).

    /// Set in Songti: the two bookish themes.
    public var bodySerif: Bool { id == "paper" || id == "ember" }
    public var headSerif: Bool { bodySerif || id == "celadon" }
    /// Sidebar: one step further from the page than the list.
    public var side: UInt32 { isDark ? Theme.mix(list, 0, 0.22) : Theme.mix(list, text, 0.03) }

    public var accentSoft: UInt32 { Theme.mix(bg, accent, isDark ? 0.20 : 0.11) }
    /// Selected row in the list pane.
    public var selectedRow: UInt32 { Theme.mix(list, accent, isDark ? 0.20 : 0.12) }

    var variables: [String: String] {
        [
            "--bg": Theme.css(bg), "--list": Theme.css(list), "--surface": Theme.css(surface), "--raised": Theme.css(raised),
            "--text": Theme.css(text), "--text-2": Theme.css(text2), "--text-3": Theme.css(text3),
            "--line": Theme.css(line), "--rule": Theme.css(rule), "--quote": Theme.css(quote),
            "--accent": Theme.css(accent), "--mark": Theme.css(mark),
            "--accent-soft": Theme.css(accentSoft), "--accent-soft-solid": Theme.css(accentSoft),
            "--selection": Theme.css(Theme.mix(bg, accent, isDark ? 0.36 : 0.20)),
            "--code-inline": Theme.css(Theme.mix(surface, text, isDark ? 0.05 : 0.02)),
            "--c-blue": Theme.css(blue), "--c-green": Theme.css(green), "--c-purple": Theme.css(purple), "--c-amber": Theme.css(amber), "--c-red": Theme.css(red),
            "--syn-keyword": Theme.css(keyword), "--syn-string": Theme.css(string), "--syn-number": Theme.css(number), "--syn-comment": Theme.css(comment),
            "--syn-func": Theme.css(function), "--syn-type": Theme.css(type), "--syn-attr": Theme.css(attr),
        ]
    }
}

/// Reading preferences that do not depend on the palette.
public struct Typography: Codable, Equatable, Sendable {
    public enum Face: String, Codable, CaseIterable, Sendable {
        case auto, sans, serif
        public var name: String { switch self { case .auto: "随主题"; case .sans: "黑体"; case .serif: "宋体" } }
    }
    public var face: Face = .auto
    public var size: Double = 16
    public var lineHeight: Double = 1.75
    public var measure: Double = 720
    /// Font family for code; empty = SF Mono.
    public var codeFont = ""
    public init() {}

    private enum CodingKeys: String, CodingKey { case face = "typeface", size, lineHeight, measure, codeFont }
    // Before themes had typefaces of their own, "sans" was stored for everyone as `face`; that was a default, not a choice.
    private enum OldKeys: String, CodingKey { case face }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), old = try? decoder.container(keyedBy: OldKeys.self)
        let chosen = (try? c.decodeIfPresent(Face.self, forKey: .face)) ?? nil
        face = chosen ?? ((try? old?.decodeIfPresent(Face.self, forKey: .face)) == .serif ? .serif : .auto)
        size = (try? c.decodeIfPresent(Double.self, forKey: .size)) ?? 16
        lineHeight = (try? c.decodeIfPresent(Double.self, forKey: .lineHeight)) ?? 1.75
        measure = (try? c.decodeIfPresent(Double.self, forKey: .measure)) ?? 720
        codeFont = (try? c.decodeIfPresent(String.self, forKey: .codeFont)) ?? ""
    }

    public func bodySerif(in t: Theme) -> Bool { face == .auto ? t.bodySerif : face == .serif }
    public func headSerif(in t: Theme) -> Bool { face == .auto ? t.headSerif : face == .serif }

    public static let sizes = 13.0...24.0, lineHeights = 1.4...2.2, measures = 560.0...1000.0

    func variables(for theme: Theme) -> [String: String] {
        let sans = #"-apple-system, "PingFang SC", sans-serif"#
        let serif = #""STIX Two Text", "New York", "Folio Song", "Songti SC", serif"#
        let code = (codeFont.isEmpty ? "" : "\"\(codeFont.replacingOccurrences(of: "\"", with: ""))\", ") + #"ui-monospace, "SF Mono", Menlo, "PingFang SC", monospace"#
        let bookish = bodySerif(in: theme), body = bookish ? serif : sans, head = headSerif(in: theme) ? serif : sans
        // Songti and STIX look smaller than PingFang at the same size.
        let px = bookish ? size * 1.07 : size
        return [
            "--font-body": body, "--font-head": head, "--font-code": code,
            "--fs": String(format: "%.2fpx", px), "--lh": String(format: "%.2f", lineHeight), "--measure": String(format: "%.0fpx", measure),
        ]
    }
}
