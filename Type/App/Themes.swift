import SwiftUI
import AppKit

/// A theme: the page and everything written on it, designed separately for Light and Dark.
enum PaperTheme: String, CaseIterable, Identifiable {
    case plain, paper, sepia, slate, ink, graphite, glacier, rosewood
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// The themes Type has always had, then the newer ones (for grouping in pickers).
    static let classic: [PaperTheme] = [.plain, .paper, .sepia, .slate]

    var palette: ThemePalette { ThemePalette.of(self) }

    /// The page color.
    var nsColor: NSColor { palette.page }
    var color: Color { Color(nsColor: palette.page) }

    /// The hue sidebar fills are tinted with (selection, hover, edit outlines).
    var tint: Color { Color(nsColor: palette.tint) }
}

/// Every color a theme sets. All colors are dynamic: each resolves to its Light or Dark value.
struct ThemePalette {
    /// The page.
    let page: NSColor
    /// A faint wash laid over the glass sidebar and status pill (nil keeps the glass untinted).
    let chrome: NSColor?
    /// Sidebar selection and hover fills.
    let tint: NSColor
    /// Body text and headings.
    let ink: NSColor
    /// Dates, finished tasks, image captions.
    let muted: NSColor
    /// Markdown markers that stay visible (#, **, list markers).
    let syntax: NSColor
    /// Links, checkboxes, quote bars, the selected rule.
    let accent: NSColor
    /// The checkmark drawn on an accent-filled checkbox.
    let onAccent: NSColor
    /// The selection when the selection color is set to Theme.
    let selection: NSColor
    /// The caret when the caret color is set to Theme.
    let caret: NSColor
    /// ==Highlighted== text.
    let highlight: NSColor
    /// Code blocks and inline code.
    let code: NSColor
    /// Table header row.
    let tableHeader: NSColor
    /// Dividers, table grid, image outlines.
    let rule: NSColor

    static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    /// The nine designed colors for one appearance.
    struct Swatch {
        let page, sidebar, ink, muted, accent, selection, highlight, code, rule: NSColor
        init(_ hex: String) {
            let c = hex.split(separator: " ").map { NSColor(hex: String($0))! }
            precondition(c.count == 9)
            (page, sidebar, ink, muted, accent, selection, highlight, code, rule) = (c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8])
        }
    }

    /// The light and dark swatches of every designed theme (Plain follows macOS instead).
    /// Order: page, sidebar, ink, secondary, accent, selection, highlight, code, lines.
    static let designs: [PaperTheme: (light: Swatch, dark: Swatch)] = [
        .paper: (Swatch("#FAF8F3 #F1EEE7 #23201B #6C655A #33507F #DCE3EE #F6E3A1 #F0EDE5 #E3DED4"),
                 Swatch("#1C1B19 #252320 #E7E2D8 #9A9387 #9DB4DB #34404F #4E4428 #24221F #34312C")),
        .sepia: (Swatch("#F5ECDC #EDE2CF #3A2C1E #76614A #82522A #E6D3B3 #EFD38A #EDE1CB #DDCCB0"),
                 Swatch("#221B14 #2B231B #EADBC4 #A8937A #E0A96D #4A3A28 #533E1D #2A2219 #3A2F24")),
        .slate: (Swatch("#EEF2F6 #E4E9F0 #1C2531 #586779 #3459A3 #CCD8EC #F3DC8B #E2E8F0 #D3DBE6"),
                 Swatch("#151A21 #1D232C #D6DEE8 #8795A8 #8EB1EE #2A3A54 #483F23 #1C222B #2A323D")),
        .ink: (Swatch("#F6F4EE #ECE8DE #172033 #5E6577 #84631F #E4DCC6 #EBD9A0 #ECE8DD #DCD5C4"),
               Swatch("#070B14 #0C1220 #E8E2D2 #8F95A3 #D4B26A #222B40 #4D4024 #0D1322 #1A2132")),
        .graphite: (Swatch("#F4F4F2 #EAEAE7 #1F1F1F #646462 #4A4A48 #D6D6D3 #E6E1C8 #EBEBE8 #DADAD6"),
                    Swatch("#191919 #222221 #E3E3E0 #92928F #C8C8C4 #3A3A38 #474232 #202020 #2E2E2D")),
        .glacier: (Swatch("#F1F6F7 #E6EEF0 #15282D #546970 #1F6F78 #CBE3E6 #F0DE95 #E5EEF0 #D2E0E3"),
                   Swatch("#0E171A #142024 #D3E6E8 #7F9A9F #6CC6CB #1F3A40 #45432A #132024 #20313A")),
        .rosewood: (Swatch("#F8F1EF #F0E5E2 #33222A #7A6068 #9B3D5A #EBD3D9 #F2DA9B #F0E6E4 #E3D2D0"),
                    Swatch("#1B1416 #241B1E #EBDCDF #A68C93 #E58FA8 #4A2E38 #4E3E2A #221A1D #33262B")),
    ]

    private static let cache: [PaperTheme: ThemePalette] = Dictionary(uniqueKeysWithValues: PaperTheme.allCases.map { ($0, make($0)) })
    static func of(_ theme: PaperTheme) -> ThemePalette { cache[theme]! }

    private static func make(_ theme: PaperTheme) -> ThemePalette {
        guard let d = designs[theme] else {
            // Plain is the macOS page: system colors and your accent color, on white or black.
            return ThemePalette(
                page: dynamic(.white, .black), chrome: nil, tint: dynamic(.black, .white),
                ink: .labelColor,
                // A little stronger than secondaryLabelColor in Light, which is under 4.5:1 on white.
                muted: dynamic(NSColor(white: 0, alpha: 0.6), NSColor(white: 1, alpha: 0.55)),
                syntax: .tertiaryLabelColor,
                accent: .controlAccentColor, onAccent: .white,
                selection: NSColor.controlAccentColor.dynamicAlpha(0.28), caret: .controlAccentColor,
                highlight: NSColor.systemYellow.dynamicAlpha(0.35), code: NSColor.labelColor.dynamicAlpha(0.06),
                tableHeader: NSColor.labelColor.dynamicAlpha(0.05), rule: .separatorColor)
        }
        let (l, k) = (d.light, d.dark)
        func both(_ key: KeyPath<Swatch, NSColor>) -> NSColor { dynamic(l[keyPath: key], k[keyPath: key]) }
        let ink = both(\.ink), muted = both(\.muted)
        return ThemePalette(
            page: both(\.page), chrome: both(\.sidebar), tint: both(\.accent),
            ink: ink, muted: muted, syntax: muted.dynamicAlpha(0.72),
            accent: both(\.accent), onAccent: both(\.page),
            selection: both(\.selection), caret: both(\.accent),
            highlight: both(\.highlight), code: both(\.code),
            tableHeader: ink.dynamicAlpha(0.05), rule: both(\.rule))
    }
}

extension ThemePalette {
    /// Liquid Glass for floating controls (the status pill): tinted with the theme, or plain glass for Plain.
    var chromeGlass: Glass {
        guard let chrome else { return .regular }
        return .regular.tint(Color(nsColor: chrome).opacity(0.5))
    }
}

// MARK: - Switching

/// Crossfades every window when the theme changes, so the page, sidebar and text change together.
@MainActor
enum ThemeTransition {
    static func crossfade() {
        guard !Motion.reduced, !AppSettings.isTestHost else { return }
        for window in NSApp.windows where window.isVisible {
            guard let layer = window.contentView?.superview?.layer ?? window.contentView?.layer else { continue }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "typeThemeFade")
        }
    }
}

// MARK: - Contrast

extension NSColor {
    /// The fixed sRGB color this dynamic color is in Light or Dark.
    func resolved(dark: Bool) -> NSColor {
        var c = self
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            c = self.usingColorSpace(.sRGB) ?? self
        }
        return c
    }

    /// WCAG relative luminance of the color as resolved in `appearance` (alpha composited over `background`).
    func luminance(in appearance: NSAppearance, over background: NSColor? = nil) -> CGFloat {
        var c = self
        appearance.performAsCurrentDrawingAppearance {
            c = self.usingColorSpace(.sRGB) ?? self
        }
        var r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        if c.alphaComponent < 1, let background {
            var bg = background
            appearance.performAsCurrentDrawingAppearance { bg = background.usingColorSpace(.sRGB) ?? background }
            let a = c.alphaComponent
            r = r * a + bg.redComponent * (1 - a); g = g * a + bg.greenComponent * (1 - a); b = b * a + bg.blueComponent * (1 - a)
        }
        func lin(_ x: CGFloat) -> CGFloat { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio between this color and `other` in `appearance` (both composited over `background`).
    func contrast(with other: NSColor, in appearance: NSAppearance, over background: NSColor) -> CGFloat {
        let a = luminance(in: appearance, over: background), b = other.luminance(in: appearance, over: background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
