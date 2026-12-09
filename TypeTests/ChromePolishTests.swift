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

/// Fixes from the round's review: images under the outline's motion, threads on long pages, and the
/// page's undo of a board's edit.
@MainActor
final class ReviewFixTests: XCTestCase {
    /// An image's view sits under the caret layer, as boards and diagrams do, so a fold, zoom or move
    /// (whose motion goes above the caret layer) covers it while its picture slides.
    func testImagesSitUnderTheOutlinesMotion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewFixTests-\(UUID().uuidString)", isDirectory: true)
        let assets = dir.appendingPathComponent(".assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: assets.appendingPathComponent("x.png"))
        let e = LiveEditor("one\n\n![a](.assets/x.png)\n\ntwo\n\n## H\n\nthree\n", baseURL: dir)
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        guard let image = tv.subviews.firstIndex(where: { $0 is ImageBlockView }) else { return XCTFail("no image view") }
        let caret = tv.subviews.firstIndex { $0 === tv.caretOverlay }
        XCTAssertNotNil(caret)
        XCTAssertLessThan(image, caret ?? 0, "the image is under the caret")
        let motion = tv.beginMotion(tv.visibleRect)
        defer { tv.finishOutlineMotion() }
        XCTAssertGreaterThan(tv.subviews.firstIndex { $0 === motion } ?? -1, image, "and under the motion")
    }

    /// On a long page the threads come from the stretch between the headings around what's drawn,
    /// and they are the page's own.
    func testThreadsOnALongPageAreThePagesOwn() {
        var md = ""
        for n in 0..<160 {
            md += "## Section \(n)\n\nSome text for \(n).\n\n- item \(n)\n    - child\n        - grandchild\n    note under the child\n- next\n\n```\n# not a heading\n- not an item\n```\n\n"
        }
        XCTAssertGreaterThan((md as NSString).length, TypeTextView.threadWindowLength)
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        let ns = md as NSString
        for n in [0, 37, 159] {
            let visible = NSRange(location: ns.range(of: "- item \(n)\n").location + 2, length: 40)
            let window = tv.threadItems(around: visible).filter { NSIntersectionRange($0.range, visible).length > 0 }
            let page = tv.blockMap.items.filter { NSIntersectionRange($0.range, visible).length > 0 }
            XCTAssertEqual(window.map(\.line), page.map(\.line), "section \(n)")
            XCTAssertEqual(window.map(\.range), page.map(\.range), "section \(n)")
            XCTAssertEqual(window.map(\.children), page.map(\.children), "section \(n)")
        }
    }

    /// A "#" line inside a comment or a code block doesn't bound the stretch threads come from, so a
    /// list commented out on a long page draws none.
    func testThreadsLeaveCommentedOutListsAlone() {
        var md = ""
        for n in 0..<320 { md += "## Section \(n)\n\nSome text for \(n), long enough to fill the page out.\n\n" }
        md += "<!--\n# Old draft\n- point\n    - sub point\n-->\n\n```\n# shell comment\n- not\n    - an item\n```\n\nend\n"
        XCTAssertGreaterThan((md as NSString).length, TypeTextView.threadWindowLength)
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.3)
        let ns = md as NSString
        for probe in ["- point", "- not"] {
            let visible = NSRange(location: ns.range(of: probe).location, length: 20)
            XCTAssertEqual(e.tv.threadItems(around: visible).filter { NSIntersectionRange($0.range, visible).length > 0 }.count,
                           e.tv.blockMap.items.filter { NSIntersectionRange($0.range, visible).length > 0 }.count, probe)
        }
    }

    /// The page's undo of a board's edit leaves the caret where it was, not the board selected (a
    /// Backspace then would delete it).
    func testThePagesUndoOfABoardEditLeavesTheBoardUnselected() throws {
        let md = "intro\n\n<!-- board -->\n- Todo\n    - card one\n- Doing\n\nafter\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.6)
        let tv = e.tv
        e.window.makeFirstResponder(tv)
        let view = try XCTUnwrap(tv.boardViews.first)
        let old = (tv.string as NSString).substring(with: view.sourceRange)
        let um = try XCTUnwrap(tv.undoManager)
        um.groupsByEvent = false
        for caretAt in ["after", "intro"] {
            let caret = (tv.string as NSString).range(of: caretAt).location
            tv.setSelectedRange(NSRange(location: caret, length: 0))
            um.beginUndoGrouping()
            XCTAssertTrue(tv.commitBoard(view, old: old, new: old.replacingOccurrences(of: "card one", with: "card two"), actionName: "Rename"))
            um.endUndoGrouping()
            e.spin(0.1)
            let now = (tv.string as NSString).range(of: caretAt).location
            tv.setSelectedRange(NSRange(location: now, length: 0))
            um.undo()
            e.spin(0.1)
            XCTAssertEqual(tv.string, md)
            XCTAssertEqual(tv.selectedRange(), NSRange(location: caret, length: 0), "undo leaves the caret in \(caretAt)")
            tv.updateBoardSelection()
            XCTAssertFalse(tv.boardViews.first?.controller.isSelected ?? true, "and the board isn't selected")
            um.redo()
            e.spin(0.1)
            XCTAssertEqual(tv.selectedRange(), NSRange(location: now, length: 0), "redo too")
            um.undo()
            e.spin(0.1)
        }
        // With the board selected, it stays selected (as it is now).
        let block = try XCTUnwrap(BoardScanner.blocks(in: tv.string).first)
        tv.setSelectedRange(block)
        um.beginUndoGrouping()
        XCTAssertTrue(tv.commitBoard(view, old: old, new: old.replacingOccurrences(of: "card one", with: "card three"), actionName: "Rename"))
        um.endUndoGrouping()
        e.spin(0.1)
        tv.setSelectedRange(try XCTUnwrap(BoardScanner.blocks(in: tv.string).first))
        um.undo()
        e.spin(0.1)
        XCTAssertEqual(tv.string, md)
        XCTAssertEqual(tv.selectedRange(), block, "the board stays selected")
    }
}
