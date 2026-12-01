import XCTest
import AppKit
@testable import TypeApp

final class ThemeTests: XCTestCase {
    private let appearances: [(String, NSAppearance)] = [("Light", NSAppearance(named: .aqua)!), ("Dark", NSAppearance(named: .darkAqua)!)]

    /// Every theme keeps text readable: body text 7:1 or more, secondary text and links 4.5:1 or more.
    func testEveryThemeMeetsTheContrastFloor() {
        for theme in PaperTheme.allCases {
            let p = theme.palette
            for (name, appearance) in appearances {
                func check(_ what: String, _ fg: NSColor, on bg: NSColor, _ floor: CGFloat) {
                    let r = fg.contrast(with: bg, in: appearance, over: p.page)
                    XCTAssertGreaterThanOrEqual(r, floor, "\(theme.label) \(name): \(what) is \(String(format: "%.2f", r)):1")
                }
                check("body text", p.ink, on: p.page, 7)
                check("secondary text", p.muted, on: p.page, 4.5)
                check("text on a selection", p.ink, on: p.selection, 4.5)
                check("text on a highlight", p.ink, on: p.highlight, 4.5)
                check("text in code", p.ink, on: p.code, 4.5)
                if theme != .plain {
                    // Plain follows the system accent color, which the user chooses.
                    check("links", p.accent, on: p.page, 4.5)
                    check("checkmark", p.onAccent, on: p.accent, 3)
                }
            }
        }
    }

    /// Each designed theme is drawn twice: Light and Dark are separate colors, not one inverted.
    func testDesignedThemesHaveSeparateLightAndDarkPages() {
        for theme in PaperTheme.allCases {
            let light = theme.palette.page.resolved(dark: false), dark = theme.palette.page.resolved(dark: true)
            XCTAssertNotEqual(light.hexString, dark.hexString, theme.label)
            XCTAssertGreaterThan(light.luminance(in: NSAppearance(named: .aqua)!), 0.7, "\(theme.label) Light page is light")
            XCTAssertLessThan(dark.luminance(in: NSAppearance(named: .darkAqua)!), 0.03, "\(theme.label) Dark page is dark")
        }
    }

    func testPlainDarkIsBlackAndInkIsNearBlackNavy() {
        XCTAssertEqual(PaperTheme.plain.palette.page.resolved(dark: true).hexString, "#000000FF")
        XCTAssertEqual(PaperTheme.plain.palette.page.resolved(dark: false).hexString, "#FFFFFFFF")
        XCTAssertEqual(PaperTheme.ink.palette.page.resolved(dark: true).hexString, "#070B14FF")
    }

    /// Saved themes from older versions still load; the new Theme caret and selection options exist alongside the old ones.
    func testSavedValuesStillLoad() {
        for raw in ["plain", "paper", "sepia", "slate"] { XCTAssertNotNil(PaperTheme(rawValue: raw)) }
        for raw in ["accent", "graphite", "blue"] { XCTAssertNotNil(CaretColor(rawValue: raw)) }
        for raw in ["system", "graphite", "custom"] { XCTAssertNotNil(SelectionColor(rawValue: raw)) }
        XCTAssertEqual(CaretColor.theme.nsColor(theme: .slate).resolved(dark: true).hexString, "#8EB1EEFF")
        XCTAssertEqual(SelectionColor.theme.nsColor(custom: "", theme: .slate).resolved(dark: true).hexString, "#2A3A54FF")
        XCTAssertEqual(SelectionColor.graphite.nsColor(custom: "", theme: .slate).resolved(dark: true).alphaComponent, 0.32, accuracy: 0.01)
    }

    /// Changing the theme restyles the page: text takes the theme's ink.
    @MainActor func testEditorUsesThemeInk() {
        let h = RegressionEditor("Hello **world** and [a link](https://example.com)") { $0.theme = .sepia }
        let ink = h.tv.textStorage!.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        XCTAssertEqual(ink.resolved(dark: false).hexString, "#3A2C1EFF")
        let ns = h.tv.string as NSString
        let link = h.tv.textStorage!.attribute(.foregroundColor, at: ns.range(of: "a link").location, effectiveRange: nil) as! NSColor
        XCTAssertEqual(link.resolved(dark: false).hexString, "#82522AFF")
    }
}
