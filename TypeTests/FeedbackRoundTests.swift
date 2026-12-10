import XCTest
import SwiftUI
@testable import TypeApp

/// The fixes from the round of feedback after the outlining update.
@MainActor
final class FeedbackRoundTests: XCTestCase {
    private var dirs: [URL] = []

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        dirs.append(u)
        return u
    }

    private func spin(_ seconds: TimeInterval = 0.1) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: "/" over a selection

    /// When nothing in the Format menu matches what's typed, the menu goes and the typing replaces
    /// the selection, as it would have without the menu.
    func testTypingPastTheFormatMenuReplacesTheSelection() {
        let e = LiveEditor("Hello brave world\n")
        defer { e.close() }
        e.select("brave")
        e.tv.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertNotNil(e.controller.slash?.format)
        e.type("bo")
        XCTAssertNotNil(e.controller.slash, "a match keeps the menu")
        XCTAssertEqual(e.text, "Hello brave world\n")
        e.type("z")
        XCTAssertNil(e.controller.slash, "no match: the menu goes")
        XCTAssertEqual(e.text, "Hello /boz world\n")
        e.type("z")
        XCTAssertEqual(e.text, "Hello /bozz world\n")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 11, length: 0))
        // One Undo step puts the selection's text back.
        e.spin()
        e.tv.undoManager?.undo()
        e.spin()
        XCTAssertTrue(e.text.contains("brave"), e.text)

        // A space typed first isn't lost.
        let f = LiveEditor("Hello brave world\n")
        defer { f.close() }
        f.select("brave")
        f.tv.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        f.type(" zz")
        XCTAssertNil(f.controller.slash)
        XCTAssertEqual(f.text, "Hello / zz world\n")
    }

    // MARK: Comments

    func testReturnInACommentStartsAPlainLineBelowIt() {
        let e = LiveEditor("\n")
        defer { e.close() }
        e.caret(at: 0)
        e.controller.comment()
        XCTAssertEqual(e.text, "<!--  -->\n")
        e.type("note")
        XCTAssertEqual(e.text, "<!-- note -->\n")
        // In the middle of the text too: the comment stays whole.
        e.caret(at: 7)
        e.type("\n")
        XCTAssertEqual(e.text, "<!-- note -->\n\n")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 14, length: 0))
        e.type("plain")
        XCTAssertEqual(e.text, "<!-- note -->\nplain\n")
        let at = (e.text as NSString).range(of: "plain").location
        XCTAssertNil(e.tv.textStorage!.attribute(.typeComment, at: at, effectiveRange: nil), "the new line isn't a comment")
        XCTAssertEqual(e.visible, " note \nplain\n", "the comment's marks stay hidden")
    }

    func testReturnInAnEmptyCommentTakesItAway() {
        let e = LiveEditor("Above\n\n")
        defer { e.close() }
        e.caret(at: 6)
        e.controller.comment()
        XCTAssertEqual(e.text, "Above\n<!--  -->\n")
        e.type("\n")
        XCTAssertEqual(e.text, "Above\n\n")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 6, length: 0))
    }

    func testBackspaceAtACommentsStartTakesTheMarksOff() {
        let e = LiveEditor("<!-- note -->\n")
        defer { e.close() }
        e.caret(at: 5)
        e.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "note\n")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 0, length: 0))
        // In an empty comment, Backspace takes it away.
        let empty = LiveEditor("Above\n<!--  -->\n")
        defer { empty.close() }
        empty.caret(at: 11)
        empty.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(empty.text, "Above\n\n")
        XCTAssertEqual(empty.tv.selectedRange(), NSRange(location: 6, length: 0))
        // Inside the text, Backspace deletes a character as usual.
        let f = LiveEditor("<!-- note -->\n")
        defer { f.close() }
        f.caret(at: 7)
        f.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(f.text, "<!-- nte -->\n")
    }

    func testInsertCommentInsideACommentTakesItOff() {
        let e = LiveEditor("Intro <!-- a note --> end\n")
        defer { e.close() }
        e.select("not")
        e.controller.comment()
        XCTAssertEqual(e.text, "Intro a note end\n", "no comment inside a comment")
        XCTAssertEqual(e.tv.selectedRange(), (e.text as NSString).range(of: "not"))
        // And on again from there.
        e.select("a note")
        e.controller.comment()
        XCTAssertEqual(e.text, "Intro <!-- a note --> end\n")
    }

    func testReturnInACommentInsideCodeIsAPlainNewline() {
        let e = LiveEditor("```\n<!-- note -->\n```\n")
        defer { e.close() }
        e.caret(at: 11)
        e.type("\n")
        XCTAssertEqual(e.text, "```\n<!-- no\nte -->\n```\n")
    }

    // MARK: The line after a code block

    func testTheLineAfterACodeBlockGetsParagraphSpacing() {
        let md = "```\nlet x = 1\n```\nAfter the code\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let at = (md as NSString).range(of: "After").location
        let style = e.tv.textStorage!.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.paragraphSpacingBefore ?? 0, 8, accuracy: 0.01, "half the font size, like the gap between paragraphs")
        let tight = LiveEditor(md) { $0.paragraphSpacing = false }
        defer { tight.close() }
        let tightStyle = tight.tv.textStorage!.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertLessThan(tightStyle?.paragraphSpacingBefore ?? 0, 8, "no added gap with paragraph spacing off")
        // The code itself keeps its tight lines.
        let code = e.tv.textStorage!.attribute(.paragraphStyle, at: 4, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(code?.paragraphSpacingBefore ?? 0, 0)
    }

    // MARK: Board drag

    private func boardPage() -> String {
        "Plans\n\n<!-- board -->\n- Todo\n  - One\n  - Two\n- Doing\n  - Three\n- Done\n"
    }

    /// The drag follows the mouse itself, so a release ends it even when the card's gesture
    /// never hears about it (the card leaves the list as it lifts), and the next drag can begin.
    func testReleasingTheMouseEndsADragTheGestureLost() throws {
        let e = LiveEditor(boardPage())
        defer { e.close() }
        e.spin(0.3)
        let c = try XCTUnwrap(e.tv.boardViews.first?.controller)
        let card = try XCTUnwrap(c.board?.columns.first?.cards.first)
        c.beginCardDrag(id: card.item.uid, at: CGPoint(x: 40, y: 60))
        XCTAssertNotNil(c.drag)
        XCTAssertNotNil(c.dragMouseMonitor, "the drag watches the mouse")
        // A move carries the copy by the distance the mouse went (window y runs up).
        c.dragAnchor = (CGPoint(x: 40, y: 60), CGPoint(x: 300, y: 500))
        c.handleDragMouse(.leftMouseDragged, windowLocation: CGPoint(x: 330, y: 480))
        XCTAssertEqual(c.dragPointer, CGPoint(x: 70, y: 80))
        // Esc mid-drag leaves the gesture spent until the button comes up.
        c.dragSpent = true
        c.handleDragMouse(.leftMouseUp, windowLocation: CGPoint(x: 330, y: 480))
        XCTAssertNil(c.dragMouseMonitor)
        XCTAssertNil(c.dragAnchor)
        XCTAssertFalse(c.dragSpent, "the next drag isn't refused")
        XCTAssertNil(c.drag, "the release dropped the card")
        e.spin(1.4)
        XCTAssertTrue(c.floaters.items.isEmpty, "nothing is left lifted")
        XCTAssertTrue(c.floating.isEmpty, "every card shows in its place")
        // A later move or release with no drag does nothing.
        c.handleDragMouse(.leftMouseDragged, windowLocation: .zero)
        c.handleDragMouse(.leftMouseUp, windowLocation: .zero)
        XCTAssertNil(c.drag)
    }

    // MARK: ⌘⌫ in the page list

    private struct Library {
        let store: LibraryStore
        let notebook: URL
        let bin: URL
        func page(_ name: String) -> URL { notebook.appendingPathComponent(name + ".md").standardizedFileURL }
    }

    /// A library in a temporary folder whose "Trash" is another temporary folder.
    private func makeLibrary(_ pages: [String]) throws -> Library {
        let root = tmp(), bin = tmp()
        let notebook = root.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notebook, withIntermediateDirectories: true)
        for name in pages {
            try "# \(name)\n\nText of \(name)\n".write(to: notebook.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        }
        let store = LibraryStore(rootURL: root, watch: false)
        store.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        store.refresh()
        return Library(store: store, notebook: notebook.standardizedFileURL, bin: bin)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testTrashingThePageUndoesAndRedoes() throws {
        let lib = try makeLibrary(["Alpha", "Beta", "Gamma"])
        let state = LibraryWindowState(library: lib.store)
        let undo = UndoManager()
        let beta = lib.page("Beta"), gamma = lib.page("Gamma")
        state.notebook = lib.notebook
        state.page = beta
        // An edit still waiting to be saved goes to the Trash with the page.
        state.model?.text = "# Beta\n\nEdited just now\n"
        state.trashPage(beta, selecting: gamma, undoManager: undo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: beta.path))
        XCTAssertEqual(state.page, gamma, "the next page is selected")
        let trashed = try FileManager.default.contentsOfDirectory(at: lib.bin, includingPropertiesForKeys: nil)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(read(trashed[0]), "# Beta\n\nEdited just now\n")
        XCTAssertEqual(undo.undoActionName, "Move to Trash")

        spin()
        undo.undo()
        XCTAssertEqual(read(beta), "# Beta\n\nEdited just now\n", "Undo puts the page back where it was")
        XCTAssertEqual(state.page, beta, "and opens it again")
        XCTAssertTrue(lib.store.pages(in: lib.notebook, sort: .name).map(\.url).contains(beta))
        XCTAssertTrue(undo.canRedo)

        spin()
        undo.redo()
        XCTAssertFalse(FileManager.default.fileExists(atPath: beta.path), "Redo trashes it again")
        XCTAssertEqual(state.page, gamma)
        spin()
        undo.undo()
        XCTAssertEqual(read(beta), "# Beta\n\nEdited just now\n")
        XCTAssertEqual(read(lib.page("Alpha")), "# Alpha\n\nText of Alpha\n", "other pages are untouched")
        XCTAssertEqual(read(gamma), "# Gamma\n\nText of Gamma\n")
    }

    /// If a page took the trashed page's name meanwhile, Undo brings the old one back beside it.
    func testUndoNeverReplacesAPageThatTookTheName() throws {
        let lib = try makeLibrary(["Alpha", "Beta"])
        let state = LibraryWindowState(library: lib.store)
        let undo = UndoManager()
        let beta = lib.page("Beta")
        state.notebook = lib.notebook
        state.page = beta
        state.trashPage(beta, selecting: lib.page("Alpha"), undoManager: undo)
        try "# New Beta\n".write(to: beta, atomically: true, encoding: .utf8)
        spin()
        undo.undo()
        XCTAssertEqual(read(beta), "# New Beta\n", "the new page is kept")
        let back = lib.notebook.appendingPathComponent("Beta 2.md").standardizedFileURL
        XCTAssertEqual(read(back), "# Beta\n\nText of Beta\n")
        XCTAssertEqual(state.page, back)
    }

    // MARK: Bold over a light or medium body

    /// Bold is heavier than the text around it whatever the body's weight, and italic keeps it.
    func testBoldIsHeavierAtEveryBodyWeight() {
        let md = "Plain **bold** and *slanted* and ***both***\n"
        let ns = md as NSString
        for face in [FontChoice.sans, .serif, .rounded, .mono] {
            for weight in BodyWeight.allCases {
                let e = LiveEditor(md) { $0.fontChoice = face; $0.bodyWeight = weight }
                defer { e.close() }
                func font(_ word: String) -> NSFont { e.tv.textStorage!.attribute(.font, at: ns.range(of: word).location, effectiveRange: nil) as! NSFont }
                let body = FontResolver.weight(of: font("Plain"))
                let label = "\(face) \(weight)"
                XCTAssertGreaterThan(FontResolver.weight(of: font("bold")), body + 0.05, "\(label): bold")
                XCTAssertGreaterThan(FontResolver.weight(of: font("both")), body + 0.05, "\(label): bold italic")
                XCTAssertLessThanOrEqual(FontResolver.weight(of: font("slanted")), body + 0.01, "\(label): italic isn't bold")
                if face != .rounded {  // SF Pro Rounded has no italic
                    XCTAssertTrue(font("slanted").fontDescriptor.symbolicTraits.contains(.italic), "\(label): italic")
                    XCTAssertTrue(font("both").fontDescriptor.symbolicTraits.contains(.italic), "\(label): bold italic slants")
                }
            }
        }
    }

    // MARK: Zooming into a list item

    private let plans = "# Plans\n\n## Side hustles\n\n- Ideas for 2026\n  - Crypto course\n    - outline\n  - Chiropractors outreach\n- Other\n  - [ ] call\n\nAfter the list\n"

    private func shown(_ substring: String, in e: LiveEditor) -> Bool {
        !e.tv.isCollapsed((e.text as NSString).range(of: substring).location)
    }

    private func clickBullet(of item: String, in e: LiveEditor) throws {
        let line = (e.text as NSString).lineRange(for: NSRange(location: (e.text as NSString).range(of: item).location, length: 0))
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(line.location)).rect
        let point = e.tv.convert(NSPoint(x: ring.midX, y: ring.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                    windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        e.tv.mouseDown(with: click)
        e.spin(0.8)
    }

    /// A click on a bullet zooms into its item: only it and the items under it show, the crumbs
    /// lead back through the items and headings around it, and Esc steps out one level at a time.
    func testClickingABulletZoomsIntoItsItem() throws {
        let e = LiveEditor(plans)
        defer { e.close() }
        try clickBullet(of: "Crypto course", in: e)
        XCTAssertEqual(e.text, plans, "zooming never changes the text")
        XCTAssertEqual(e.tv.zoomedRange, (e.text as NSString).range(of: "  - Crypto course\n    - outline\n"))
        XCTAssertTrue(shown("Crypto course", in: e))
        XCTAssertTrue(shown("outline", in: e))
        XCTAssertFalse(shown("Chiropractors", in: e))
        XCTAssertFalse(shown("Ideas for 2026", in: e))
        XCTAssertFalse(shown("After the list", in: e))
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Plans", "Side hustles", "Ideas for 2026", "Crypto course"])
        XCTAssertTrue(NSLocationInRange(e.tv.selectedRange().location, e.tv.zoomedRange!), "the caret is in what shows")

        // Esc: out to the item around it, then the section, then the page.
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.8)
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Plans", "Side hustles", "Ideas for 2026"])
        XCTAssertTrue(shown("Chiropractors", in: e))
        XCTAssertFalse(shown("Other", in: e))
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.8)
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Plans", "Side hustles"])
        XCTAssertTrue(shown("After the list", in: e))
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.8)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertEqual(e.text, plans)
    }

    /// Writing inside a zoomed item keeps the zoom around what you write: a new item under it shows.
    func testTypingInAZoomedItemKeepsTheZoom() throws {
        let e = LiveEditor(plans)
        defer { e.close() }
        try clickBullet(of: "Ideas for 2026", in: e)
        let outreach = (e.text as NSString).range(of: "Chiropractors outreach")
        e.caret(at: NSMaxRange(outreach))
        e.type("\nNewsletter")
        e.spin(0.4)
        XCTAssertTrue(e.text.contains("  - Chiropractors outreach\n  - Newsletter\n- Other"), e.text)
        XCTAssertTrue(shown("Newsletter", in: e))
        XCTAssertFalse(shown("Other", in: e))
        XCTAssertEqual(e.controller.zoomTrail.last?.title, "Ideas for 2026")
    }

    /// Only bullets zoom: a checklist item's box ticks, a number is text, and a modified click is a click.
    func testOnlyAPlainClickOnABulletZooms() throws {
        let e = LiveEditor(plans + "\n1. First\n2. Second\n")
        defer { e.close() }
        let ns = e.text as NSString
        let numbered = ns.lineRange(for: NSRange(location: ns.range(of: "1. First").location, length: 0)).location
        if let ring = e.tv.foldedBulletRingRect(numbered)?.rect {
            XCTAssertNil(e.tv.bulletAnchor(at: NSPoint(x: ring.midX, y: ring.midY)), "a number doesn't zoom")
        }
        let task = ns.lineRange(for: NSRange(location: ns.range(of: "[ ] call").location, length: 0)).location
        if let ring = e.tv.foldedBulletRingRect(task)?.rect {
            XCTAssertNil(e.tv.bulletAnchor(at: NSPoint(x: ring.midX, y: ring.midY)), "a checkbox doesn't zoom")
        }
        // Beside the bullet, on the item's text: no zoom.
        let crypto = ns.lineRange(for: NSRange(location: ns.range(of: "Crypto course").location, length: 0)).location
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(crypto)?.rect)
        XCTAssertEqual(e.tv.bulletAnchor(at: NSPoint(x: ring.midX, y: ring.midY)), crypto)
        XCTAssertNil(e.tv.bulletAnchor(at: NSPoint(x: ring.maxX + 30, y: ring.midY)))
        // A plain click on the bullet zooms; a modified or double click selects as usual.
        let point = e.tv.convert(NSPoint(x: ring.midX, y: ring.midY), to: nil)
        func click(_ flags: NSEvent.ModifierFlags, count: Int) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: flags, timestamp: 0,
                               windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        XCTAssertEqual(e.tv.bulletZoomAnchor(for: click([], count: 1)), crypto)
        for flags: NSEvent.ModifierFlags in [.shift, .command, .option, .control] {
            XCTAssertNil(e.tv.bulletZoomAnchor(for: click(flags, count: 1)), "\(flags)")
        }
        XCTAssertNil(e.tv.bulletZoomAnchor(for: click([], count: 2)))
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertEqual(e.text, plans + "\n1. First\n2. Second\n")
    }

    /// ⌥⌘↩ inside a zoomed item doesn't jump out to the section around it.
    func testZoomIntoSectionDoesNotLeaveAZoomedItem() throws {
        let e = LiveEditor(plans)
        defer { e.close() }
        try clickBullet(of: "Crypto course", in: e)
        let zoom = e.tv.zoomedRange
        XCTAssertFalse(e.tv.zoomIntoSectionAtCaret())
        XCTAssertEqual(e.tv.zoomedRange, zoom)
    }

    // MARK: The ring around a folded bullet

    /// The ring sits centred on the bullet's dot as drawn, in each of the built-in faces.
    func testTheFoldedBulletRingIsCentredOnTheDot() throws {
        for face in [FontChoice.sans, .serif, .rounded, .mono] {
            let e = LiveEditor("- Parent item\n  - Child\n") { $0.fontChoice = face }
            defer { e.close() }
            let tv = e.tv
            e.caret(at: (e.text as NSString).length)
            let ring = try XCTUnwrap(tv.foldedBulletRingRect(0)).rect
            let dot = try XCTUnwrap(inkCentre(in: tv, around: ring), "\(face)")
            // Within the rounding of the drawn glyph to the pixel grid.
            XCTAssertEqual(ring.midX, dot.x, accuracy: 0.4, "\(face): across")
            XCTAssertEqual(ring.midY, dot.y, accuracy: 0.4, "\(face): up and down")
        }
    }

    /// The middle of the ink drawn in `rect` (the text view's own drawing, without a fold).
    private func inkCentre(in tv: TypeTextView, around rect: NSRect) -> CGPoint? {
        let bounds = tv.bounds
        guard let rep = tv.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        tv.cacheDisplay(in: bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / bounds.width
        guard let paper = rep.colorAt(x: rep.pixelsWide - 2, y: rep.pixelsHigh - 2)?.usingColorSpace(.deviceRGB) else { return nil }
        var sum = CGPoint.zero, weight: CGFloat = 0
        let x0 = max(0, Int(rect.minX * scale)), x1 = min(rep.pixelsWide - 1, Int(rect.maxX * scale))
        let y0 = max(0, Int(rect.minY * scale)), y1 = min(rep.pixelsHigh - 1, Int(rect.maxY * scale))
        guard x0 < x1, y0 < y1 else { return nil }
        for y in y0...y1 {
            for x in x0...x1 {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let w = (abs(c.redComponent - paper.redComponent) + abs(c.greenComponent - paper.greenComponent)
                         + abs(c.blueComponent - paper.blueComponent)) / 3
                guard w > 0.05 else { continue }
                sum.x += (CGFloat(x) + 0.5) * w; sum.y += (CGFloat(y) + 0.5) * w; weight += w
            }
        }
        guard weight > 0 else { return nil }
        return CGPoint(x: sum.x / weight / scale, y: sum.y / weight / scale)
    }
}

// MARK: From the review

extension FeedbackRoundTests {
    /// Return in a comment at the end of a list item carries the list on, as at the end of the line.
    func testReturnInACommentOnAListItemContinuesTheList() {
        let e = LiveEditor("- task <!-- note -->\n")
        defer { e.close() }
        e.caret(at: (e.text as NSString).range(of: "note").location + 2)
        e.type("\n")
        XCTAssertEqual(e.text, "- task <!-- note -->\n- \n")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 23, length: 0))
    }

    /// Insert Comment over a whole comment line, or a selection running past its marks, takes the
    /// comment off rather than putting one around it.
    func testInsertCommentOverACommentTakesItOff() {
        let e = LiveEditor("Intro\n<!-- a note -->\nEnd\n")
        defer { e.close() }
        e.select("<!-- a note -->\n")
        e.controller.comment()
        XCTAssertEqual(e.text, "Intro\na note\nEnd\n")
        XCTAssertEqual(e.tv.selectedRange(), (e.text as NSString).range(of: "a note\n"))

        let f = LiveEditor("Intro <!-- a note --> end\n")
        defer { f.close() }
        f.select("note --> e")
        f.controller.comment()
        XCTAssertEqual(f.text, "Intro a note end\n")
        XCTAssertEqual(f.tv.selectedRange(), (f.text as NSString).range(of: "note e"))

        // Just after a comment, a caret puts a new one in.
        let g = LiveEditor("Intro <!-- a note -->\n")
        defer { g.close() }
        g.caret(at: 21)
        g.controller.comment()
        XCTAssertEqual(g.text, "Intro <!-- a note --><!--  -->\n")
    }

    /// Bold in an italic run (a quote, say) stays italic at a light body weight.
    func testBoldKeepsTheSlantOfTheTextAroundIt() {
        let md = "> quoted **bold** quoted\n"
        for weight in [BodyWeight.light, .medium] {
            let e = LiveEditor(md) { $0.fontChoice = .sans; $0.bodyWeight = weight }
            defer { e.close() }
            let font = e.tv.textStorage!.attribute(.font, at: (md as NSString).range(of: "bold").location, effectiveRange: nil) as! NSFont
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.italic), "\(weight)")
        }
    }

    /// A click that drags off a bullet selects text rather than zooming.
    func testDraggingFromABulletDoesNotZoom() throws {
        let e = LiveEditor(plans)
        defer { e.close() }
        let ns = e.text as NSString
        let crypto = ns.lineRange(for: NSRange(location: ns.range(of: "Crypto course").location, length: 0)).location
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(crypto)?.rect)
        let point = e.tv.convert(NSPoint(x: ring.midX, y: ring.midY), to: nil)
        func event(_ type: NSEvent.EventType, dx: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x + dx, y: point.y), modifierFlags: [], timestamp: 0,
                               windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let down = event(.leftMouseDown, dx: 0)
        NSApp.postEvent(event(.leftMouseDragged, dx: 1), atStart: false)
        NSApp.postEvent(event(.leftMouseUp, dx: 1), atStart: false)
        XCTAssertTrue(e.tv.mouseStaysPut(after: down), "a wobble is still a click")
        NSApp.postEvent(event(.leftMouseDragged, dx: 12), atStart: false)
        XCTAssertFalse(e.tv.mouseStaysPut(after: down), "a drag isn't")
        XCTAssertNil(e.tv.zoomedRange)
    }

    /// While zoomed into an item, Fold All and folding around the caret keep to what shows.
    func testFoldingWhileZoomedKeepsInsideTheZoom() throws {
        let e = LiveEditor(plans)
        defer { e.close() }
        try clickBullet(of: "Ideas for 2026", in: e)
        let zoom = e.tv.zoomedRange
        e.tv.foldAll()
        e.spin(0.4)
        XCTAssertEqual(e.tv.zoomedRange, zoom)
        XCTAssertTrue(shown("Ideas for 2026", in: e), "the item zoomed into never folds away")
        XCTAssertTrue(shown("Crypto course", in: e))
        XCTAssertFalse(e.tv.isFolded((e.text as NSString).range(of: "## Side hustles").location), "nor the section around it")
        // Nor by name (the outline's fold button), and its own bullet no longer zooms.
        let ideas = (e.text as NSString).lineRange(for: NSRange(location: (e.text as NSString).range(of: "Ideas for 2026").location, length: 0)).location
        e.tv.fold(ideas, animated: false)
        e.tv.fold((e.text as NSString).range(of: "## Side hustles").location, animated: false)
        XCTAssertTrue(shown("Crypto course", in: e))
        // Drawn as the title, without its bullet: where it was does nothing.
        XCTAssertNil(e.tv.foldedBulletRingRect(ideas), "the title shows no bullet")
        let lm = try XCTUnwrap(e.tv.layoutManager)
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: ideas), effectiveRange: nil)
        XCTAssertNil(e.tv.bulletAnchor(at: NSPoint(x: frag.minX + e.tv.textContainerOrigin.x + 4, y: frag.midY + e.tv.textContainerOrigin.y)))
        // An item inside still folds.
        let crypto = (e.text as NSString).lineRange(for: NSRange(location: (e.text as NSString).range(of: "Crypto course").location, length: 0)).location
        e.tv.fold(crypto, animated: false)
        XCTAssertTrue(e.tv.isFolded(crypto))
    }

    /// Without an undo manager, ⌘⌫ asks first rather than trashing a page nothing can bring back.
    func testTrashingWithoutUndoAsksFirst() throws {
        let lib = try makeLibrary(["Alpha", "Beta"])
        let state = LibraryWindowState(library: lib.store)
        let beta = lib.page("Beta")
        state.notebook = lib.notebook
        state.page = beta
        state.trashPage(beta, selecting: lib.page("Alpha"), undoManager: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: beta.path))
        XCTAssertEqual(state.pendingTrash, beta)
        XCTAssertEqual(state.page, beta)
    }

    /// Undo brings back the page's notebook with it, and only that very file comes back.
    func testUndoReopensTheNotebookAndChecksTheFile() throws {
        let lib = try makeLibrary(["Alpha", "Beta"])
        let state = LibraryWindowState(library: lib.store)
        let undo = UndoManager()
        let beta = lib.page("Beta")
        state.notebook = lib.notebook
        state.page = beta
        state.trashPage(beta, selecting: lib.page("Alpha"), undoManager: undo)
        state.notebook = lib.notebook.deletingLastPathComponent().appendingPathComponent("Elsewhere", isDirectory: true)
        spin()
        undo.undo()
        XCTAssertEqual(state.page, beta)
        XCTAssertEqual(state.notebook?.standardizedFileURL, lib.notebook)

        // Another file put in the Trash under the trashed one's name isn't brought back.
        let alpha = lib.page("Alpha")
        _ = try lib.store.deletePage(alpha)
        let trashed = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: lib.bin, includingPropertiesForKeys: nil).first)
        let identity = LibraryStore.fileIdentity(of: trashed)
        XCTAssertNotNil(identity)
        try FileManager.default.removeItem(at: trashed)
        try "# Someone else\n".write(to: trashed, atomically: false, encoding: .utf8)
        XCTAssertThrowsError(try lib.store.restorePage(from: trashed, to: alpha, identity: identity))
        XCTAssertFalse(FileManager.default.fileExists(atPath: alpha.path))
        XCTAssertEqual(read(trashed), "# Someone else\n", "the stranger stays where it is")
    }

    /// Typing over a selection of only hidden syntax (a code block's closing fence) leaves it be,
    /// rather than trying again for ever.
    func testTypingOverOnlyHiddenSyntaxLeavesItBe() {
        let md = "```\ncode\n```\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let fence = NSRange(location: 9, length: 3)
        XCTAssertTrue(e.tv.visibleDeletion(of: fence).isEmpty)
        e.tv.setSelectedRange(fence)
        e.tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(e.text, md)
    }

    /// Typing over a selection whose deletion a fold refuses (it would cut into the folded lines)
    /// opens the fold rather than trying again for ever.
    func testTypingOverASelectionAFoldRefusesEnds() {
        let md = "## Tasks\n- [ ] milk\n- [ ] eggs\n\nAfter\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.spin(0.2)
        XCTAssertTrue(e.tv.isCollapsed(9), "the list is folded")
        let cut = NSRange(location: 5, length: 4)  // "ks" and the line break, up to the folded list
        e.tv.setSelectedRange(cut)
        XCTAssertTrue(e.tv.needsVisibleDeletion(cut))
        e.tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        e.spin(0.4)
        XCTAssertTrue(e.text.contains("- [ ] milk\n- [ ] eggs\n\nAfter\n"), "the folded lines are whole: \(e.text)")
    }
}
