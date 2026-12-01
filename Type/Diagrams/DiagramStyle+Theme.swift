import AppKit

@MainActor
extension DiagramStyle {
    /// Diagram labels are a little smaller than the body text, as captions are.
    static let labelScale: CGFloat = 0.86

    /// The style for a page: the theme's colors in `appearance` (Light or Dark) and the page's body font.
    static func page(_ config: EditorConfig, appearance: NSAppearance) -> DiagramStyle {
        let palette = config.theme.palette
        var colors: (page: String, ink: String, muted: String, accent: String, rule: String, highlight: String) = ("", "", "", "", "", "")
        appearance.performAsCurrentDrawingAppearance {
            func hex(_ c: NSColor, over page: NSColor? = nil) -> String {
                guard let page else { return RGB(c).hex }
                // Colors with transparency (Plain's secondary text) are laid over the page first.
                let rgba = c.usingColorSpace(.sRGB) ?? c
                let a = Double(rgba.alphaComponent)
                return RGB(page).mixed(with: RGB(r: Double(rgba.redComponent), g: Double(rgba.greenComponent), b: Double(rgba.blueComponent)), a).hex
            }
            let page = palette.page
            colors = (hex(page), hex(palette.ink, over: page), hex(palette.muted, over: page), hex(palette.accent, over: page),
                      hex(palette.rule, over: page), hex(palette.highlight, over: page))
        }
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let family = Exporter.cssFontStack(config.fontChoice, config.customFontFamily, target: .screen)
        return DiagramStyle(page: colors.page, ink: colors.ink, muted: colors.muted, accent: colors.accent, rule: colors.rule,
                            highlight: colors.highlight, dark: dark, fontFamily: family,
                            fontSize: max(11, (config.fontSize * labelScale).rounded()),
                            fontCSS: fontCSS(config.fontChoice == .custom ? config.customFontFamily : ""))
    }

    /// The style for exports and printing: the theme's light accent on white paper, in the export's font.
    static func print(theme: PaperTheme, fontChoice: FontChoice, customFamily: String, dark: Bool = false) -> DiagramStyle {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var accent = "#0A84FF"
        appearance.performAsCurrentDrawingAppearance { accent = RGB(theme.palette.accent).hex }
        let family = Exporter.cssFontStack(fontChoice, customFamily, target: .screen)
        return DiagramStyle(page: dark ? "#1C1C1E" : "#FFFFFF", ink: dark ? "#E5E5E7" : "#1D1D1F", muted: dark ? "#98989D" : "#6E6E73",
                            accent: accent, rule: dark ? "#3A3A3C" : "#D1D1D6", highlight: dark ? "#4D4024" : "#FFF3A3",
                            dark: dark, fontFamily: family, fontSize: 13,
                            fontCSS: fontCSS(fontChoice == .custom ? customFamily : ""))
    }

    nonisolated(unsafe) private static var fontRules: [String: String] = [:]

    /// `@font-face` rules for a catalogue family (made once per family).
    private static func fontCSS(_ family: String) -> String {
        guard !family.isEmpty else { return "" }
        if let css = fontRules[family] { return css }
        let css = Exporter.embeddedFontCSS([family])
        fontRules[family] = css
        return css
    }
}
