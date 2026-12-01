import XCTest
import SwiftUI
@testable import TypeApp

/// The caret never jumps, flickers or stops on the way: each key press moves it once, from where it
/// was seen to where the finished layout puts it, and the page under it stays where it was.
@MainActor
final class CaretSmoothnessTests: XCTestCase {
    /// The settings the caret was reported glitching with.
    private func userEditor(_ markdown: String) -> LiveEditor {
        Motion.overrideReduced = false
        addTeardownBlock { Motion.overrideReduced = nil }
        let e = LiveEditor(markdown) { c in
            c.smoothTyping = true
            c.focusMode = true; c.focusOpacity = 0.186; c.typewriterScrolling = false
            c.fontChoice = .custom; c.customFontFamily = "Archivo"; c.fontSize = 14 * 1.46; c.bodyWeight = .light
            c.lineHeight = 1.2; c.paragraphSpacing = true; c.textWidth = .full; c.theme = .plain
            c.smartQuotes = true; c.smartDashes = true; c.smartArrows = true; c.smartEllipses = true; c.autoCapitalize = true
            c.continueLists = true
        }
        e.window.orderFront(nil)
        e.window.makeFirstResponder(e.tv)
        // As if keys were pressed in the key window (the caret shows and glides).
        e.tv.simulatesKeyboard = true
        e.spin(0.3)
        return e
    }

    private var longPage: String {
        (1...40).map { "Paragraph \($0) with a few words in it." }.joined(separator: "\n\n")
    }

    // MARK: Helpers

    /// The top-left of the visible part of the page, in the text view's coordinates.
    private func scroll(_ e: LiveEditor) -> NSPoint {
        let clip = e.tv.enclosingScrollView!.contentView
        return e.tv.convert(clip.bounds.origin, from: clip)
    }

    private func visible(_ e: LiveEditor) -> NSRect {
        let clip = e.tv.enclosingScrollView!.contentView
        return e.tv.convert(clip.bounds, from: clip)
    }

    /// Where the caret belongs for the selection, from the finished layout.
    private func truth(_ e: LiveEditor) -> NSRect? {
        e.tv.layoutManager!.ensureLayout(for: e.tv.textContainer!)
        return e.tv.caretFrame().map { e.tv.caretOverlay.backingAlignedRect($0, options: .alignAllEdgesNearest) }
    }

    /// The insertion point AppKit reports for the selection, in the text view's coordinates.
    private func insertionPoint(_ e: LiveEditor) -> NSRect {
        let screen = e.tv.firstRect(forCharacterRange: e.tv.selectedRange(), actualRange: nil)
        return e.tv.convert(e.window.convertFromScreen(screen), from: nil)
    }

    /// The line fragment the insertion point is on, in the text view's coordinates.
    private func insertionLine(_ e: LiveEditor) -> NSRect {
        let lm = e.tv.layoutManager!, ns = e.text as NSString, loc = e.tv.selectedRange().location
        let rect = loc >= ns.length && (ns.length == 0 || ns.character(at: ns.length - 1) == 10)
            ? lm.extraLineFragmentRect
            : lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(loc, ns.length - 1)), effectiveRange: nil)
        return rect.offsetBy(dx: e.tv.textContainerOrigin.x, dy: e.tv.textContainerOrigin.y)
    }

    private func caretToEnd(_ e: LiveEditor) {
        let len = (e.text as NSString).length
        e.caret(at: len)
        e.tv.scrollRangeToVisible(NSRange(location: len, length: 0))
        e.spin(0.3)
    }

    struct Press {
        var moves: [(drawn: NSRect, from: NSRect?, to: NSRect)]
        var scrollBefore: NSPoint
        var scrollAfter: NSPoint
    }

    /// One key press: `key` runs the key's command, then the caret moves as `keyDown` moves it once the key
    /// is handled. Checks that the caret moved at most once (stopping nowhere on the way), from where it was
    /// seen before the key (on screen, wherever the key scrolled the page), to where the finished layout
    /// puts it.
    @discardableResult
    private func press(_ e: LiveEditor, _ what: String, pause: TimeInterval = 0.2, atInsertionPoint: Bool = true,
                       file: StaticString = #filePath, line: UInt = #line, _ key: () -> Void) -> Press {
        CATransaction.flush()
        let scrollBefore = scroll(e)
        let wasSettled = e.tv.caretOverlay.drawnFrame == e.tv.caretOverlay.target
        let seen = e.tv.caretOverlay.drawnFrame.offsetBy(dx: -scrollBefore.x, dy: -scrollBefore.y)
        e.tv.caretOverlay.moves = []
        key()
        e.tv.flushCaretUpdate()
        let scrollAfter = scroll(e)
        e.spin(pause)
        let moves = e.tv.caretOverlay.moves ?? []
        e.tv.caretOverlay.moves = nil
        XCTAssertLessThanOrEqual(moves.count, 1, "\(what): the caret stops on its way \(moves.map(\.to))", file: file, line: line)
        if let move = moves.first, let from = move.from {
            // The glide starts where the caret was on screen before the key, though the key scrolled the page.
            let start = from.offsetBy(dx: -scrollAfter.x, dy: -scrollAfter.y)
            let drawn = move.drawn.offsetBy(dx: -scrollBefore.x, dy: -scrollBefore.y)
            XCTAssertEqual(start.midY, drawn.midY, accuracy: 0.5, "\(what): the glide starts a scroll away from the caret", file: file, line: line)
            XCTAssertEqual(start.midX, drawn.midX, accuracy: 0.5, "\(what): the glide starts a scroll away from the caret", file: file, line: line)
            if wasSettled {
                XCTAssertEqual(start.midY, seen.midY, accuracy: 0.5, "\(what): the glide starts away from where the caret was seen", file: file, line: line)
                XCTAssertEqual(start.midX, seen.midX, accuracy: 0.5, "\(what): the glide starts away from where the caret was seen", file: file, line: line)
            }
        }
        let target = e.tv.caretOverlay.target
        XCTAssertEqual(target, truth(e), "\(what): the caret isn't where the finished layout puts it", file: file, line: line)
        if atInsertionPoint {
            let point = insertionPoint(e), row = insertionLine(e)
            XCTAssertEqual(target.midX, point.minX, accuracy: 1.5, "\(what): the caret isn't at the insertion point", file: file, line: line)
            XCTAssertTrue(target.minY >= row.minY - 0.5 && target.maxY <= row.maxY + 0.5,
                          "\(what): the caret \(target) isn't on the insertion point's line \(row)", file: file, line: line)
            XCTAssertTrue(point.minY >= row.minY - 0.5 && point.minY <= row.maxY, "\(what): AppKit's insertion point \(point) is off its line \(row)", file: file, line: line)
        }
        return Press(moves: moves, scrollBefore: scrollBefore, scrollAfter: scrollAfter)
    }

    private func returnKey(_ e: LiveEditor) { e.tv.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    private func backspace(_ e: LiveEditor) { e.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:))) }

    // MARK: The reported cases

    func testHoldingReturnAtTheEndOfThePage() {
        let e = userEditor(longPage)
        defer { e.close() }
        caretToEnd(e)
        var steady: [CGFloat] = []
        for i in 0..<14 {
            // Key repeat: the next Return comes while the caret is still gliding.
            let p = press(e, "Return \(i)", pause: 0.035) { returnKey(e) }
            XCTAssertGreaterThanOrEqual(p.scrollAfter.y, p.scrollBefore.y - 0.5, "Return \(i): the page scrolls back")
            XCTAssertLessThan(p.scrollAfter.y - p.scrollBefore.y, 45, "Return \(i): the page leaps more than a line")
            let caret = e.tv.caretOverlay.target, shown = visible(e)
            XCTAssertTrue(caret.minY >= shown.minY && caret.maxY <= shown.maxY, "Return \(i): the caret \(caret) is off screen \(shown)")
            if i >= 4 { steady.append(caret.minY - p.scrollAfter.y) }
        }
        // Once the caret reaches the bottom it stays put and the page moves up a line at a time under it.
        XCTAssertLessThan((steady.max() ?? 0) - (steady.min() ?? 0), 1, "the caret bobs up and down: \(steady)")
    }

    func testHoldingReturnAndArrowsNearTheBottomOfTheWindowScrollALineAtATime() {
        let e = userEditor((1...120).map { "Paragraph \($0) with a few words in it." }.joined(separator: "\n\n"))
        defer { e.close() }
        let ns = e.text as NSString
        e.caret(at: NSMaxRange(ns.range(of: "Paragraph 30 with a few words in it.")))
        e.tv.scrollRangeToVisible(e.tv.selectedRange())
        e.spin(0.3)
        func hold(_ what: String, _ times: Int, _ key: () -> Void) -> [CGFloat] {
            var onScreen: [CGFloat] = []
            for i in 0..<times {
                let p = press(e, "\(what) \(i)", pause: 0.035, key)
                XCTAssertLessThan(abs(p.scrollAfter.y - p.scrollBefore.y), 45, "\(what) \(i): the page leaps more than a line")
                let caret = e.tv.caretOverlay.target, shown = visible(e)
                XCTAssertTrue(caret.minY >= shown.minY + 52 && caret.maxY <= shown.maxY, "\(what) \(i): the caret is out of view")
                onScreen.append(caret.minY - p.scrollAfter.y)
            }
            return onScreen
        }
        let returns = hold("Return", 24) { returnKey(e) }.suffix(8)
        XCTAssertLessThan(returns.max()! - returns.min()!, 1, "the caret bobs: \(returns)")
        let downs = hold("↓", 30) { e.tv.doCommand(by: #selector(NSResponder.moveDown(_:))) }.suffix(8)
        XCTAssertLessThan(downs.max()! - downs.min()!, 1, "the caret bobs: \(downs)")
        let ups = hold("↑", 50) { e.tv.doCommand(by: #selector(NSResponder.moveUp(_:))) }.suffix(8)
        XCTAssertLessThan(ups.max()! - ups.min()!, 1, "the caret bobs: \(ups)")
    }

    func testSlashMenuThenBackspaceAtTheEndOfThePage() {
        let e = userEditor(longPage + "\n\n")
        defer { e.close() }
        caretToEnd(e)
        let start = scroll(e)
        press(e, "/") { e.type("/") }
        XCTAssertNotNil(e.controller.slash, "the slash menu opens")
        let lm = e.tv.layoutManager!
        let p = press(e, "Backspace") {
            backspace(e)
            // The restyle after the deletion leaves the rest of the page laid out (else it is laid out
            // again from estimates, and the page and caret jump while it is).
            let line = (e.text as NSString).paragraphRange(for: NSRange(location: max(0, e.tv.selectedRange().location - 2), length: 0))
            XCTAssertGreaterThanOrEqual(lm.firstUnlaidCharacterIndex(), line.location, "the deletion re-laid out the page above it")
        }
        XCTAssertEqual(p.scrollAfter.y, start.y, accuracy: 0.5, "the page stays put")
        XCTAssertEqual(scroll(e).y, start.y, accuracy: 0.5, "the page stays put")
        XCTAssertNil(e.controller.slash, "the slash menu closes")
        XCTAssertEqual(e.text, longPage + "\n\n")
    }

    func testBackspaceAtTheEndOfTheTextKeepsThePageStill() {
        let e = userEditor(longPage + " and more")
        defer { e.close() }
        caretToEnd(e)
        let start = scroll(e)
        for i in 0..<5 {
            let p = press(e, "Backspace \(i)") { backspace(e) }
            XCTAssertEqual(p.scrollAfter.y, start.y, accuracy: 0.5, "Backspace \(i): the page moves")
        }
        XCTAssertTrue(e.text.hasSuffix("in it. and"), e.text)
    }

    func testAnEditAtTheVeryEndRestylesTheLastLine() {
        let styler = MarkdownStyler(config: AppSettings.shared.editorConfig)
        let text = "First line\n\nThe *last* one"
        let storage = NSTextStorage(string: text)
        styler.style(storage, blocks: MarkdownStyler.scanBlocks(text as NSString))
        let mark = NSAttributedString.Key("CaretSmoothnessMark")
        storage.addAttribute(mark, value: true, range: NSRange(location: 0, length: 10))
        let last = (text as NSString).range(of: "The *last* one")
        storage.removeAttribute(.typeHidden, range: last)
        styler.style(storage, range: NSRange(location: storage.length, length: 0), blocks: MarkdownStyler.scanBlocks(text as NSString))
        XCTAssertNotNil(storage.attribute(mark, at: 0, effectiveRange: nil), "the first line is left alone")
        XCTAssertNotNil(storage.attribute(.typeHidden, at: last.location + 4, effectiveRange: nil), "the last line is restyled")
    }

    // MARK: Typing at the end of the page

    func testTypingAndHoldingAKeyAtTheEndOfThePage() {
        let e = userEditor(longPage + "\n\n")
        defer { e.close() }
        caretToEnd(e)
        let words = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua."
        var previous = scroll(e).y
        for (i, ch) in words.enumerated() {
            let p = press(e, "type \(i)", pause: 0.03) { e.type(String(ch)) }
            XCTAssertGreaterThanOrEqual(p.scrollAfter.y, previous - 0.5, "type \(i): the page scrolls back")
            previous = p.scrollAfter.y
            let caret = e.tv.caretOverlay.target, shown = visible(e)
            XCTAssertTrue(caret.minY >= shown.minY && caret.maxY <= shown.maxY, "type \(i): the caret is off screen")
        }
    }

    func testReturnInAListAtTheEndOfThePage() {
        let e = userEditor(longPage + "\n\n- first")
        defer { e.close() }
        caretToEnd(e)
        for i in 0..<10 {
            // The next item is made by the editor (not AppKit), and still keeps the caret in view.
            let p = press(e, "Return \(i)", pause: 0.05) { returnKey(e) }
            XCTAssertLessThan(p.scrollAfter.y - p.scrollBefore.y, 45, "Return \(i): the page leaps more than a line")
            var caret = e.tv.caretOverlay.target, shown = visible(e)
            XCTAssertTrue(caret.minY >= shown.minY && caret.maxY <= shown.maxY, "Return \(i): the caret \(caret) is off screen \(shown)")
            press(e, "type \(i)", pause: 0.05) { e.type("x") }
            caret = e.tv.caretOverlay.target
            shown = visible(e)
            XCTAssertTrue(caret.minY >= shown.minY && caret.maxY <= shown.maxY, "item \(i): the caret \(caret) is off screen \(shown)")
        }
        XCTAssertTrue(e.text.hasSuffix("- first\n" + Array(repeating: "- X", count: 10).joined(separator: "\n")), String(e.text.suffix(40)))
        // Return on an empty item ends the list.
        press(e, "Return") { returnKey(e) }
        press(e, "Return on the empty item") { returnKey(e) }
    }

    // MARK: Deleting

    func testBackspaceAndForwardDeleteInTheMiddle() {
        let e = userEditor("First line of text.\n\nSecond **bold** line here.\n\nThird line.")
        defer { e.close() }
        let ns = e.text as NSString
        e.caret(at: ns.range(of: " line here").location)
        e.spin(0.3)
        for i in 0..<6 { press(e, "Backspace \(i)") { backspace(e) } }
        for i in 0..<4 { press(e, "Delete \(i)") { e.tv.doCommand(by: #selector(NSResponder.deleteForward(_:))) } }
        e.caret(at: (e.text as NSString).range(of: "\n\nThird").location)
        e.spin(0.3)
        press(e, "Delete joins the lines") { e.tv.doCommand(by: #selector(NSResponder.deleteForward(_:))) }
        press(e, "Delete joins the lines") { e.tv.doCommand(by: #selector(NSResponder.deleteForward(_:))) }
    }

    // MARK: Moving

    func testArrowsOverHiddenSyntax() {
        let e = userEditor("Plain **bold** and *it* with [a link](https://example.com) and `code` end.\n\n# Heading\n\n> quote")
        defer { e.close() }
        e.caret(at: 0)
        e.spin(0.3)
        let len = (e.text as NSString).length
        var i = 0
        while e.tv.selectedRange().location < len, i < 200 {
            press(e, "→ \(i)", pause: 0.03) { e.tv.doCommand(by: #selector(NSResponder.moveRight(_:))) }
            i += 1
        }
        while e.tv.selectedRange().location > 0, i < 400 {
            press(e, "← \(i)", pause: 0.03) { e.tv.doCommand(by: #selector(NSResponder.moveLeft(_:))) }
            i += 1
        }
        for j in 0..<6 { press(e, "↓ \(j)") { e.tv.doCommand(by: #selector(NSResponder.moveDown(_:))) } }
        for j in 0..<6 { press(e, "↑ \(j)") { e.tv.doCommand(by: #selector(NSResponder.moveUp(_:))) } }
    }

    func testArrowsOverAFoldADiagramAndABoard() {
        let board = "<!-- board -->\n* To do\n    * a\n* Done"
        let diagram = "```mermaid\ngraph TD\n  a --> b\n```"
        let e = userEditor("# Alpha\n\none\ntwo\nthree\n\n# Beta\n\nAbove the diagram.\n\n" + diagram + "\n\nBetween.\n\n" + board + "\n\nAfter all.\n")
        defer { e.close() }
        e.tv.setCollapsedSpans([(e.text as NSString).range(of: "one\ntwo\nthree\n")])
        e.caret(at: 2)
        e.spin(0.4)
        for i in 0..<16 { press(e, "↓ \(i)", atInsertionPoint: false) { e.tv.doCommand(by: #selector(NSResponder.moveDown(_:))) } }
        for i in 0..<16 { press(e, "↑ \(i)", atInsertionPoint: false) { e.tv.doCommand(by: #selector(NSResponder.moveUp(_:))) } }
    }

    // MARK: Undo, the slash menu, resizing

    func testUndoAndRedo() {
        let e = userEditor(longPage + "\n\n")
        defer { e.close() }
        caretToEnd(e)
        e.type("Some words")
        e.tv.breakUndoCoalescing()
        returnKey(e)
        e.type("More words")
        e.spin(0.3)
        press(e, "undo") { e.tv.undoManager?.undo() }
        press(e, "undo") { e.tv.undoManager?.undo() }
        press(e, "redo") { e.tv.undoManager?.redo() }
        press(e, "redo") { e.tv.undoManager?.redo() }
    }

    func testASlashCommandMovesTheCaretOnce() {
        let e = userEditor("Intro.\n\n")
        defer { e.close() }
        caretToEnd(e)
        press(e, "/") { e.type("/") }
        press(e, "h") { e.type("h") }
        press(e, "2") { e.type("2") }
        XCTAssertNotNil(e.controller.slash)
        press(e, "Return runs the command") { returnKey(e) }
        XCTAssertNil(e.controller.slash)
        XCTAssertEqual(e.text, "Intro.\n\n## ")
        press(e, "type the heading") { e.type("T") }
    }

    func testResizingTheWindowKeepsTheCaretOnItsCharacter() {
        let e = userEditor(longPage)
        defer { e.close() }
        e.caret(at: (e.text as NSString).range(of: "Paragraph 3 with").location + 6)
        e.spin(0.3)
        for width: CGFloat in [700, 520, 900, 640] {
            e.window.setContentSize(NSSize(width: width, height: 900))
            e.window.layoutIfNeeded()
            e.spin(0.2)
            XCTAssertEqual(e.tv.caretOverlay.target, truth(e), "width \(width)")
            XCTAssertEqual(e.tv.caretOverlay.drawnFrame, e.tv.caretOverlay.target, "width \(width): no glide on resize")
        }
    }
}
