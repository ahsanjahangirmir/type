import AppKit
import SwiftUI
import XCTest
@testable import TypeApp

/// Pixel checks on the window's chrome: the sidebar's bottom bar.
@MainActor
final class ChromePolishTests: XCTestCase {
    /// The rows (in pixels) where `rep` has ink between `x0` and `x1` (in points), and their middle.
    private func inkRows(_ rep: NSBitmapImageRep, x0: CGFloat, x1: CGFloat) -> (top: Int, bottom: Int, mid: CGFloat)? {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        var top = -1, bottom = -1
        for y in 0..<rep.pixelsHigh {
            for x in Int(x0 * scale)..<min(Int(x1 * scale), rep.pixelsWide) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.5 else { continue }
                if top < 0 { top = y }
                bottom = y
                break
            }
        }
        guard top >= 0 else { return nil }
        return (top, bottom, CGFloat(top + bottom) / 2 / scale)
    }

    /// New Page's icon sits level with its title: the square's middle meets the middle of the capitals.
    /// (The symbol's frame takes in the pencil's tip, so centring the frame left the square low.)
    func testNewPageIconIsCentredOnItsTitle() throws {
        let view = NewPageLabel()
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(width: 200, height: 32, alignment: .leading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 32)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)

        // The square's left half (the pencil leans out to the right), and the "N"'s first stem.
        let square = try XCTUnwrap(inkRows(rep, x0: 10, x1: 10 + 9))
        let caps = try XCTUnwrap(inkRows(rep, x0: 10 + 18 + 8, x1: 10 + 18 + 8 + 3))
        XCTAssertGreaterThan(square.bottom - square.top, caps.bottom - caps.top, "the square is taller than the capitals")
        XCTAssertEqual(square.mid, caps.mid, accuracy: 0.26, "the square's middle meets the capitals' middle")
    }
}

/// Full screen's toolbar strip takes the page's colour, and everything changed is put back.
@MainActor
final class FullScreenToolbarTintTests: XCTestCase {
    private func make(_ name: String) throws -> NSView {
        let type = try XCTUnwrap(NSClassFromString(name) as? NSView.Type, "AppKit has no \(name) any more")
        return type.init(frame: NSRect(x: 0, y: 0, width: 400, height: 52))
    }

    func testTintsTheStripAndPutsItBack() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // The shape AppKit gives the toolbar's full-screen window on macOS 26.
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 52))
        let titlebar = NSView(frame: root.bounds)
        root.addSubview(titlebar)
        let background = try make("NSTitlebarBackgroundView")
        background.wantsLayer = true
        let grey = NSColor(white: 0.12, alpha: 1).cgColor
        background.layer?.backgroundColor = grey
        titlebar.addSubview(background)
        let pocket = try make("NSScrollPocket")
        background.addSubview(pocket)
        let separator = try make("NSTitlebarSeparatorView")
        background.addSubview(separator)
        let glass = NSView(frame: background.bounds)   // the sidebar's glass, which stays
        background.addSubview(glass)

        let page = NSColor(srgbRed: 0.02, green: 0.05, blue: 0.09, alpha: 1)
        let tint = FullScreenToolbarTint(window: window, color: page)
        tint.tint(root)
        XCTAssertTrue(pocket.isHidden, "the material is hidden")
        XCTAssertTrue(separator.isHidden, "the divider is hidden")
        XCTAssertFalse(glass.isHidden)
        XCTAssertNil(background.layer?.backgroundColor, "the strip's own grey is cleared")
        let band = try XCTUnwrap(background.subviews.first as? ToolbarBandView, "the band sits under everything else")
        XCTAssertEqual(band.color, page)
        XCTAssertEqual(band.frame, background.bounds)
        XCTAssertNil(band.hitTest(NSPoint(x: 10, y: 10)), "clicks go through to the toolbar")

        tint.tint(root)
        XCTAssertEqual(background.subviews.filter { $0 is ToolbarBandView }.count, 1, "applying again adds no second band")

        let ink = NSColor(srgbRed: 0.9, green: 0.9, blue: 0.85, alpha: 1)
        tint.color = ink
        XCTAssertEqual(band.color, ink, "a new theme repaints the band")

        // Leaving full screen: AppKit moves these views back into the window, as they were.
        tint.restore()
        XCTAssertFalse(pocket.isHidden)
        XCTAssertFalse(separator.isHidden)
        XCTAssertEqual(background.layer?.backgroundColor, grey)
        XCTAssertFalse(background.subviews.contains { $0 is ToolbarBandView })
    }

    /// The band is the page's colour behind the buttons and fades out over the strip's lower edge.
    func testBandIsSolidThenFades() throws {
        let band = ToolbarBandView(frame: NSRect(x: 0, y: 0, width: 40, height: 52))
        band.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let rep = try XCTUnwrap(band.bitmapImageRepForCachingDisplay(in: band.bounds))
        band.cacheDisplay(in: band.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / band.bounds.height
        func alpha(fromTop y: CGFloat) -> CGFloat { rep.colorAt(x: 4, y: Int(y * scale))?.alphaComponent ?? -1 }
        XCTAssertEqual(alpha(fromTop: 2), 1, accuracy: 0.01)
        XCTAssertEqual(alpha(fromTop: 52 - ToolbarBandView.fade - 1), 1, accuracy: 0.01)
        XCTAssertLessThan(alpha(fromTop: 51.5), 0.1, "nearly clear at the lower edge")
        // Fading all the way down, with no step.
        var last: CGFloat = 1
        for y in stride(from: 52 - ToolbarBandView.fade, through: 51.5, by: 0.5) {
            XCTAssertLessThanOrEqual(alpha(fromTop: y), last + 0.01, "at \(y)")
            last = alpha(fromTop: y)
        }
    }
}
