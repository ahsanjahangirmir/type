import XCTest
import SwiftUI
@testable import TypeApp

/// Writing regressions found by the editor audit. Each test drives the real
/// editor (text view + SwiftUI coordinator restyling on every edit), one undo
/// group per event like keystrokes in the app, and asserts what a writer expects.
@MainActor
final class RegressionEditor {
    let window: NSWindow
    let controller = EditorController()
    let undo = UndoManager()
    var tv: TypeTextView { controller.textView! }
    var text: String { tv.string }
    var sel: NSRange { tv.selectedRange() }

    init(_ markdown: String, baseURL: URL? = nil, width: CGFloat = 800, configure: (inout EditorConfig) -> Void = { _ in }) {
        var config = EditorConfig(
            fontChoice: .sans, customFontFamily: "Charter", fontSize: 16, lineHeight: 1.5, paragraphSpacing: true,
            textWidth: .medium, direction: .natural, caretColor: .accent, hideCaret: false, selectionColor: .system,
            selectionCustomHex: "#FF9F0A59", focusMode: false, focusOpacity: 0.25, typewriterScrolling: false,
            smartQuotes: false, smartDashes: false, smartEllipses: false, smartArrows: false, autoCapitalize: false,
            continueLists: true, typingSounds: false, commentTint: .green, smoothTyping: false)
        configure(&config)
        undo.groupsByEvent = false
        let view = EditorTextView(text: .constant(markdown), config: config, controller: controller, baseURL: baseURL, undoManager: undo)
            .frame(width: width, height: 900)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        spin()
        window.makeFirstResponder(tv)
        spin(0.05)
    }

    func spin(_ seconds: TimeInterval = 0.12) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// One "event": its own undo group, like a keystroke in the app.
    func event(_ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    func type(_ s: String) {
        for ch in s {
            event {
                if ch == "\n" { tv.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
                else if ch == "\t" { tv.doCommand(by: #selector(NSResponder.insertTab(_:))) }
                else { tv.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
        }
    }

    func command(_ sel: Selector, times: Int = 1) {
        for _ in 0..<times { event { tv.doCommand(by: sel) } }
    }

    func caret(_ location: Int) { tv.setSelectedRange(NSRange(location: location, length: 0)) }
    func select(_ r: NSRange) { tv.setSelectedRange(r) }
    func select(_ substring: String) {
        let r = (text as NSString).range(of: substring)
        precondition(r.location != NSNotFound, "\(substring) not in \(text)")
        tv.setSelectedRange(r)
    }
    func index(of s: String) -> Int { (text as NSString).range(of: s).location }

    /// What the reader sees (hidden syntax removed, bullets/boxes as drawn).
    var shown: String { tv.visibleText(in: NSRange(location: 0, length: (text as NSString).length)) }

    func attr(_ key: NSAttributedString.Key, at i: Int) -> Any? { tv.textStorage!.attribute(key, at: i, effectiveRange: nil) }

    /// Copy through a private pasteboard (never the user's clipboard).
    func copySelection() -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("TypeRegression-\(UUID().uuidString)"))
        pb.clearContents()
        XCTAssertTrue(tv.writeSelection(to: pb, types: tv.writablePasteboardTypes))
        return pb
    }

    func paste(_ pb: NSPasteboard) {
        event { _ = tv.readSelection(from: pb, type: .string) }
    }

    func pastePlain(_ s: String) {
        let pb = NSPasteboard(name: NSPasteboard.Name("TypeRegression-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString(s, forType: .string)
        paste(pb)
    }

    /// Caret drawn position vs glyph position at the caret.
    func caretX() -> CGFloat? { tv.caretFrame()?.midX }

    func close() { window.close() }
}

@MainActor
final class WritingRegressionTests: XCTestCase {
    typealias Cmd = NSResponder

    // MARK: Block prefixes & line joins

    func testReturnAtStartOfHeadingKeepsHeading() {
        let e = RegressionEditor("Intro\n\n# Title\n\nBody")
        defer { e.close() }
        e.caret(e.index(of: "Title"))
        e.type("\n")
        XCTAssertTrue(e.text.contains("# Title"), "the heading text must stay a heading: \(e.text.debugDescription)")
    }

    func testForwardDeleteBeforeHeadingDoesNotExposeHashes() {
        let e = RegressionEditor("para\n# Title")
        defer { e.close() }
        e.caret(4)
        e.command(#selector(Cmd.deleteForward(_:)))
        XCTAssertFalse(e.shown.contains("#"), "joined heading shows raw #: \(e.text.debugDescription)")
    }

    func testForwardDeleteBeforeListItemDoesNotExposeMarker() {
        for (md, bad) in [("para\n- item", "-"), ("para\n- [ ] task", "["), ("para\n> quote", ">"), ("para\n1. one", "1.")] {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.caret(4)
            e.command(#selector(Cmd.deleteForward(_:)))
            XCTAssertFalse(e.shown.contains(bad), "joined line shows raw \(bad): \(e.text.debugDescription) shown \(e.shown.debugDescription)")
        }
    }

    func testBackspaceAtStartOfBulletItemRemovesBullet() {
        for md in ["- item", "1. item", "    - nested"] {
            let e = RegressionEditor("para\n" + md)
            defer { e.close() }
            let start = 5 + (md as NSString).range(of: md.contains("nested") ? "nested" : "item").location
            e.caret(start)
            e.command(#selector(Cmd.deleteBackward(_:)))
            XCTAssertFalse(e.shown.contains("-") || e.shown.contains("1."), "a raw marker is left behind: \(e.text.debugDescription)")
        }
    }

    func testCaretAtLineStartOfBulletThenTyping() {
        let e = RegressionEditor("para\n- item")
        defer { e.close() }
        e.caret(e.index(of: "item") + 2)
        e.command(#selector(Cmd.moveToBeginningOfLine(_:)))
        e.type("x")
        XCTAssertTrue(e.text.hasSuffix("- xitem"), "typing at the start of a list item goes after the bullet: \(e.text.debugDescription)")
    }

    func testMoveLeftFromHeadingStartGoesToPreviousLine() {
        let e = RegressionEditor("para\n# Title")
        defer { e.close() }
        e.caret(e.index(of: "Title"))
        e.command(#selector(Cmd.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, 4, "one Left goes to the end of the line above")
        e.type("x")
        XCTAssertTrue(e.text.contains("# Title"), "heading intact: \(e.text.debugDescription)")
    }

    func testMoveLeftFromChecklistContentStart() {
        let e = RegressionEditor("para\n- [ ] task")
        defer { e.close() }
        e.caret(e.index(of: "task"))
        e.command(#selector(Cmd.moveLeft(_:)))
        let afterLeft = e.sel.location
        e.type("Z")
        XCTAssertTrue(e.text.contains("- [ ] task"), "checklist syntax intact (caret was at \(afterLeft)): \(e.text.debugDescription)")
    }

    // MARK: Word deletion

    func testOptionBackspaceOverFormattedWord() {
        for md in ["x **bold**", "x *it*", "x `code`", "x ~~gone~~", "x ==mark=="] {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.caret((md as NSString).length)
            e.command(#selector(Cmd.deleteWordBackward(_:)))
            XCTAssertFalse(e.shown.contains("*") || e.shown.contains("`") || e.shown.contains("~") || e.shown.contains("="), "stray markers: \(e.text.debugDescription)")
        }
    }

    func testOptionBackspaceAfterEscapedPunctuation() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("a*b c")
        e.caret(e.index(of: " c"))
        e.command(#selector(Cmd.deleteWordBackward(_:)))
        XCTAssertFalse(e.shown.contains("\\"), "a lone backslash shows: \(e.text.debugDescription)")
    }

    func testOptionForwardDeleteBeforeFormattedWord() {
        for md in ["**bold** x", "*it* x", "[link](https://a.b) x"] {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.caret(0)
            e.command(#selector(Cmd.deleteWordForward(_:)))
            XCTAssertFalse(e.shown.contains("*") || e.shown.contains("]") || e.shown.contains("("), "stray markers: \(e.text.debugDescription)")
        }
    }

    func testCommandBackspaceInListItemKeepsBullet() {
        for md in ["- item", "- [ ] task", "> quote", "# Head"] {
            let e = RegressionEditor("para\n" + md)
            defer { e.close() }
            e.caret((e.text as NSString).length)
            e.command(#selector(Cmd.deleteToBeginningOfLine(_:)))
            XCTAssertNotEqual(e.text, "para\n", "Cmd-Backspace deleted the block marker too: \(md)")
        }
    }

    // MARK: Copy / paste

    func testCopyPartOfBoldSpanAndPaste() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.select(NSRange(location: 3, length: 8)) // "old** te"
        let pb = e.copySelection()
        e.caret((e.text as NSString).length)
        e.type(" ")
        e.paste(pb)
        XCTAssertFalse(e.shown.contains("*"), "pasting part of a bold span shows raw markers: \(e.text.debugDescription)")
    }

    func testCopyCodeIntoProse() {
        let e = RegressionEditor("```\nx*y*z [a](b)\n```\n\nsee ")
        defer { e.close() }
        e.select(e.tv.contentLineRange(at: 4))
        let pb = e.copySelection()
        e.caret((e.text as NSString).length)
        e.paste(pb)
        let line = e.tv.contentLineRange(at: (e.text as NSString).length)
        XCTAssertEqual(e.tv.visibleText(in: line), "see x*y*z [a](b)", "code pasted into prose turned into formatting: \(e.text.debugDescription)")
    }

    func testCopyFromInlineCodeIntoProse() {
        let e = RegressionEditor("use `a*b*c` here\n\n")
        defer { e.close() }
        e.select("a*b*c")
        let pb = e.copySelection()
        e.caret((e.text as NSString).length)
        e.paste(pb)
        XCTAssertTrue(e.shown.hasSuffix("a*b*c"), "shown: \(e.shown.debugDescription)")
    }

    // MARK: Editing a selection that cuts through a span

    func testTypingOverSelectionThatCutsBoldSpan() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.select(NSRange(location: 3, length: 8)) // "old** te"
        e.type("X")
        XCTAssertEqual(e.shown, "bXxt")
        XCTAssertFalse(e.shown.contains("*"))
    }

    func testDeletingSelectionThatCutsBoldSpan() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.select(NSRange(location: 3, length: 8))
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertEqual(e.shown, "bxt")
    }

    func testDeletingSelectionThatCutsLinkSpan() {
        let e = RegressionEditor("see [the docs](https://a.b) now")
        defer { e.close() }
        let start = e.index(of: "docs")
        e.select(NSRange(location: start, length: e.index(of: " now") + 2 - start)) // "docs](https://a.b) n"
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertFalse(e.shown.contains("[") || e.shown.contains("]"), "raw link syntax shows: \(e.text.debugDescription)")
    }

    // MARK: Undo

    func testUndoAfterSpaceAtEndOfBold() {
        let e = RegressionEditor("**hi**")
        defer { e.close() }
        e.caret(4)
        e.type(" there")
        var states: [String] = []
        while e.undo.canUndo {
            e.undo.undo()
            states.append(e.text)
        }
        XCTAssertEqual(e.text, "**hi**")
        for s in states { XCTAssertEqual(InlineFormatter.strayMarkers(in: s), 0, "undo state shows markers: \(s.debugDescription)") }
    }

    // MARK: Code blocks

    func testTypingFenceInsideCodeBlockDoesNotSwallowDocument() {
        let e = RegressionEditor("```\nlet a = 1\n\n```\n\n# After\n\nprose")
        defer { e.close() }
        e.caret(e.index(of: "let a = 1") + 10)
        e.type("```")
        let after = e.index(of: "# After")
        XCTAssertNil(e.attr(.typeCodeBlock, at: after), "everything after the block became code")
        XCTAssertNotNil(e.attr(.typeHeading, at: after + 2))
    }

    // MARK: Lists

    func testIndentingNumberedItemRenumbers() {
        let e = RegressionEditor("1. a\n2. b\n3. c")
        defer { e.close() }
        e.caret(e.index(of: "b") + 1)
        e.type("\t")
        XCTAssertTrue(e.text.hasSuffix("\n2. c"), "outer list should continue 1, 2: \(e.text.debugDescription)")
    }

    // MARK: Caret

    func testArrowOverSpanEndIsNeverADeadPress() {
        let e = RegressionEditor("**bold** x")
        defer { e.close() }
        e.caret(5) // between l and d
        var xs: [CGFloat] = []
        var locs: [Int] = []
        for _ in 0..<3 {
            e.command(#selector(Cmd.moveRight(_:)))
            e.spin(0.02)
            locs.append(e.sel.location)
            xs.append(e.tv.caretFrame()?.midX ?? -1)
        }
        XCTAssertFalse(zip(xs, xs.dropFirst()).contains { abs($0 - $1) < 0.5 }, "a Right press did not move the caret visibly: \(locs) \(xs)")
    }

    func testCaretVisibleWhenDocumentEndsWithDivider() {
        let e = RegressionEditor("para\n---")
        defer { e.close() }
        e.caret(4)
        e.command(#selector(Cmd.moveDown(_:)))
        e.spin(0.05)
        XCTAssertNotNil(e.tv.caretFrame(), "caret is invisible (sel \(e.sel))")
    }

    func testLinkLabelBackspacedToEmpty() {
        let e = RegressionEditor("Go [x](https://example.com) on")
        defer { e.close() }
        e.caret(e.index(of: "x]") + 1)
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertFalse(e.shown.contains("example.com"), "deleting the label made the URL appear as text")
        e.command(#selector(Cmd.deleteBackward(_:)))
    }

    func testSelectHeadingWithShiftCmdLeftAndRetype() {
        let e = RegressionEditor("para\n# Title")
        defer { e.close() }
        e.caret((e.text as NSString).length)
        e.command(#selector(Cmd.moveToBeginningOfLineAndModifySelection(_:)))
        e.type("New")
        XCTAssertTrue(e.text.hasSuffix("# New"), "retyping a selected heading drops the heading: \(e.text.debugDescription)")
    }

    // MARK: Batch 2

    func testReturnAtEndOfLinkLabelKeepsLink() {
        let e = RegressionEditor("see [link](https://a.b)")
        defer { e.close() }
        e.caret(e.index(of: "]"))
        e.type("\n")
        XCTAssertTrue(e.text.contains("[link](https://a.b)"), "Return split the link: \(e.text.debugDescription)")
        XCTAssertFalse(e.shown.contains("]") || e.shown.contains("["), "raw link syntax shows: \(e.shown.debugDescription)")
    }

    func testOptionBackspaceAtEndOfComment() {
        let e = RegressionEditor("<!-- note -->\nafter\n\n# Head")
        defer { e.close() }
        e.caret(e.tv.contentLineRange(at: 0).length)
        e.command(#selector(Cmd.deleteWordBackward(_:)))
        let after = e.index(of: "after")
        XCTAssertNil(e.attr(.typeComment, at: after), "the rest of the document turned into a comment")
    }

    func testDeletingTailOfCommentSwallowsDocument() {
        let e = RegressionEditor("<!-- a note --> tail\nafter")
        defer { e.close() }
        let start = e.index(of: "note")
        e.select(NSRange(location: start, length: e.index(of: "tail") - start))
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertNil(e.attr(.typeComment, at: e.index(of: "after")), "the rest of the document turned into a comment")
    }

    func testCopyEscapedProseIntoCodeBlock() {
        let e = RegressionEditor("a\\*b \\[x\\] snake\\_case\n\n```\n\n```")
        defer { e.close() }
        e.select(e.tv.contentLineRange(at: 0))
        let pb = e.copySelection()
        e.caret(e.index(of: "```") + 4)
        e.paste(pb)
        let codeLine = (e.text as NSString).substring(with: e.tv.contentLineRange(at: e.index(of: "```") + 4))
        XCTAssertEqual(codeLine, "a*b [x] snake_case", "pasted into code the escapes show as backslashes")
    }

    func testInlineCodeOverPartOfLink() {
        let e = RegressionEditor("see [the docs](https://a.b) now")
        defer { e.close() }
        let start = e.index(of: "docs")
        e.select(NSRange(location: start, length: e.index(of: "now") + 3 - start))
        e.event { e.controller.inlineCode() }
        XCTAssertFalse(e.shown.contains("]("), "link syntax exposed: \(e.text.debugDescription)")
    }

    func testBoldOverPartOfLink() {
        let e = RegressionEditor("see [the docs](https://a.b) now")
        defer { e.close() }
        let start = e.index(of: "docs")
        e.select(NSRange(location: start, length: e.index(of: "now") + 3 - start))
        e.event { e.controller.bold() }
        let ns = e.text as NSString
        let label = ns.range(of: "[")
        let labelEnd = ns.range(of: "](")
        guard label.location != NSNotFound, labelEnd.location != NSNotFound else { return XCTFail("link gone: \(e.text)") }
        let inside = ns.substring(with: NSRange(location: label.location, length: labelEnd.location - label.location))
        let outside = ns.substring(from: NSMaxRange(labelEnd))
        let crosses = inside.components(separatedBy: "**").count % 2 == 0 && outside.contains("**")
        XCTAssertFalse(crosses, "bold opens inside the link label and closes outside it: \(e.text.debugDescription)")
    }

    func testCaretAtSoftWrapEndAfterCmdRight() {
        let long = String(repeating: "word ", count: 60)
        let e = RegressionEditor(long, width: 600)
        defer { e.close() }
        e.caret(3)
        e.command(#selector(Cmd.moveToEndOfLine(_:)))
        e.spin(0.05)
        let loc = e.sel.location
        let lm = e.tv.layoutManager!
        let gPrev = lm.glyphIndexForCharacter(at: loc - 1)
        let fragPrev = lm.lineFragmentRect(forGlyphAt: gPrev, effectiveRange: nil).offsetBy(dx: 0, dy: e.tv.textContainerOrigin.y)
        let caret = e.tv.caretFrame() ?? .zero
        XCTAssertTrue(caret.midY >= fragPrev.minY && caret.midY <= fragPrev.maxY, "after Cmd-Right the caret should be drawn at the end of the first visual line, not on the next one")
    }

    func testShiftDownIntoChecklistThenDelete() {
        let e = RegressionEditor("paragraph above\n- [ ] task below")
        defer { e.close() }
        e.caret(2)
        e.command(#selector(Cmd.moveDownAndModifySelection(_:)))
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertFalse(e.shown.contains("[") || e.shown.contains("]"), "raw checklist syntax shows: \(e.text.debugDescription)")
    }

    func testClickPositionsOnChecklistLineThenType() {
        var bad: [String] = []
        for dx in stride(from: -10.0, through: 60.0, by: 2.0) {
            let f = RegressionEditor("para\n- [ ] task")
            defer { f.close() }
            let lm = f.tv.layoutManager!
            let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: 5), effectiveRange: nil)
            let y = frag.midY + f.tv.textContainerOrigin.y
            f.caret(0)
            let p = NSPoint(x: f.tv.textContainerOrigin.x + CGFloat(dx), y: y)
            let idx = f.tv.characterIndexForInsertion(at: p)
            f.event { f.tv.setSelectedRange(NSRange(location: idx, length: 0)) }
            let landed = f.sel.location
            f.type("Z")
            if !f.text.contains("- [ ] ") { bad.append("dx=\(dx) idx=\(idx) landed=\(landed) -> \(f.text.debugDescription)") }
        }
        XCTAssertTrue(bad.isEmpty, "clicking on a checklist line and typing breaks it: \(bad)")
    }

    func testUpArrowIntoChecklistFromBelow() {
        let e = RegressionEditor("- [ ] task\nab")
        defer { e.close() }
        e.caret((e.text as NSString).length - 2)
        e.command(#selector(Cmd.moveUp(_:)))
        e.type("Z")
        XCTAssertTrue(e.text.hasPrefix("- [ ] "), "checklist broken: \(e.text.debugDescription)")
    }

    func testDownArrowIntoBulletFromAbove() {
        let e = RegressionEditor("ab\n- item")
        defer { e.close() }
        e.caret(0)
        e.command(#selector(Cmd.moveDown(_:)))
        e.type("Z")
        XCTAssertFalse(e.text.contains("Z- "), "typed in front of the bullet: \(e.text.debugDescription)")
    }

    func testTransposeOverEscape() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("ab*")
        e.command(#selector(Cmd.transpose(_:)))
        XCTAssertFalse(e.shown.contains("\\"), "a backslash became visible: \(e.text.debugDescription)")
    }

    func testCtrlKInsideBold() {
        let e = RegressionEditor("**bold** tail")
        defer { e.close() }
        e.caret(4)
        e.command(#selector(Cmd.deleteToEndOfParagraph(_:)))
        XCTAssertFalse(e.shown.contains("*"), "stray markers: \(e.text.debugDescription)")
    }

    func testOptionLeftOverLinkIsNeverDeadPress() {
        let e = RegressionEditor("go [link](https://example.com/path)")
        defer { e.close() }
        e.caret((e.text as NSString).length)
        e.spin(0.02)
        var xs: [CGFloat] = [e.tv.caretFrame()?.midX ?? -1]
        var locs: [Int] = [e.sel.location]
        for _ in 0..<2 {
            e.command(#selector(Cmd.moveWordLeft(_:)))
            e.spin(0.02)
            locs.append(e.sel.location)
            xs.append(e.tv.caretFrame()?.midX ?? -1)
        }
        XCTAssertFalse(zip(xs, xs.dropFirst()).contains { abs($0 - $1) < 0.5 }, "an Option-Left press did not move the caret visibly: \(locs) \(xs)")
    }

    func testFindSeesEscapedSource() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("rename snake_case and a*b")
        _ = e.tv.drawnFinder
        let client = e.tv.drawnFinderClient!
        XCTAssertEqual(client.string, "rename snake_case and a*b", "Find reads the text as drawn")
        let found = (client.string as NSString).range(of: "snake_case")
        client.selectedRanges = [NSValue(range: found)]
        XCTAssertEqual(e.tv.visibleText(in: e.sel), "snake_case", "a match selects the word")
        XCTAssertEqual(client.firstSelectedRange, found)
    }

    func testFindMatchesAcrossFormattingAndLinks() {
        let e = RegressionEditor("- really **important** stuff\n## see [the docs](https://a.b) now")
        defer { e.close() }
        _ = e.tv.drawnFinder
        let text = e.tv.drawnFinderClient!.string
        XCTAssertEqual(text, "really important stuff\nsee the docs now", "markers, prefixes and bullets aren't searched")
    }

    func testFindBarOpensForTheDrawnText() {
        let e = RegressionEditor("some **bold** text")
        defer { e.close() }
        e.controller.showFind()
        e.spin(0.2)
        XCTAssertEqual(e.tv.enclosingScrollView?.isFindBarVisible, true, "⌘F shows the find bar")
        XCTAssertEqual(e.tv.drawnFinderClient?.string, "some bold text")
        let hide = NSMenuItem()
        hide.tag = NSTextFinder.Action.hideFindInterface.rawValue
        e.tv.performTextFinderAction(hide)
        e.spin(0.2)
        XCTAssertEqual(e.tv.enclosingScrollView?.isFindBarVisible, false)
    }

    func testReplaceWritesLiteralTextAndKeepsFormatting() {
        let e = RegressionEditor("a\\*b and **bold** end")
        defer { e.close() }
        _ = e.tv.drawnFinder
        let client = e.tv.drawnFinderClient!
        // Replace All goes match by match; either order leaves the same text.
        let star = (client.string as NSString).range(of: "a*b")
        let cross = (client.string as NSString).range(of: "bold end")
        XCTAssertTrue(client.shouldReplaceCharacters(inRanges: [NSValue(range: star), NSValue(range: cross)], with: ["x_y", "Z"]))
        e.event {
            client.replaceCharacters(in: cross, with: "Z")
            client.replaceCharacters(in: star, with: "x_y")
            client.didReplaceCharacters()
        }
        XCTAssertEqual(e.shown, "x_y and Z")
        XCTAssertEqual(client.string, "x_y and Z")
        XCTAssertFalse(e.text.contains("**"), "no empty bold left behind: \(e.text.debugDescription)")
        e.undo.undo()
        XCTAssertEqual(e.text, "a\\*b and **bold** end", "one undo restores everything")
    }

    func testReplaceInsideBoldStaysBold() {
        let e = RegressionEditor("a **bold word** b")
        defer { e.close() }
        _ = e.tv.drawnFinder
        let client = e.tv.drawnFinderClient!
        let r = (client.string as NSString).range(of: "word")
        e.event { client.replaceCharacters(in: r, with: "move") }
        XCTAssertEqual(e.text, "a **bold move** b")
    }

    func testReplaceNeverSpansLines() {
        let e = RegressionEditor("one\ntwo")
        defer { e.close() }
        _ = e.tv.drawnFinder
        let client = e.tv.drawnFinderClient!
        XCTAssertFalse(client.shouldReplaceCharacters(inRanges: [NSValue(range: NSRange(location: 2, length: 3))], with: ["x"]))
    }

    // MARK: Images & dividers

    private func imageDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("type-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".assets"), withIntermediateDirectories: true)
        let img = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        try ImageStore.pngData(img)!.write(to: dir.appendingPathComponent(".assets/shot.png"))
        return dir
    }

    func testImageAtTopOfDocumentCanHaveTextAbove() throws {
        let e = RegressionEditor("![shot](.assets/shot.png)\nafter", baseURL: try imageDir())
        defer { e.close() }
        e.tv.layoutImageViews()
        e.caret(e.index(of: "after"))
        e.command(#selector(Cmd.moveUp(_:)))
        e.command(#selector(Cmd.moveLeft(_:)))
        XCTAssertTrue(e.sel.location == 0 || e.sel.length > 0, "there is no way to reach above a top image")
    }

    func testTwoDividersInARow() {
        let e = RegressionEditor("---\n---\npara")
        defer { e.close() }
        e.caret(e.index(of: "para"))
        e.command(#selector(Cmd.moveUp(_:)))
        e.spin(0.05)
        XCTAssertNotNil(e.tv.caretFrame(), "caret is invisible on an atomic line (sel \(e.sel))")
    }

    func testDividerSelectedTypingGoesBelow() {
        let e = RegressionEditor("a\n---\nb")
        defer { e.close() }
        e.caret(e.index(of: "b"))
        e.command(#selector(Cmd.deleteBackward(_:)))
        e.type("Z")
        XCTAssertTrue(e.text.contains("---"), "typing over the selected divider removed it?")
    }

    // MARK: Batch 3: links, paste, caret geometry, visuals

    func testLinkFromSelectionThatIncludesBoldMarkers() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.caret(8)
        e.command(#selector(Cmd.moveToBeginningOfLineAndModifySelection(_:)))
        let target = e.tv.linkTarget()
        e.event { e.tv.applyLink(target, label: target.label, url: "example.com") }
        XCTAssertFalse(e.shown.contains("*"), "the bold markers became literal asterisks in the link label: \(e.text.debugDescription)")
    }

    func testLinkFromSelectionCuttingBold() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.select(NSRange(location: 3, length: 8))
        let target = e.tv.linkTarget()
        e.event { e.tv.applyLink(target, label: target.label, url: "example.com") }
        XCTAssertFalse(e.shown.contains("*"), "stray/literal markers: \(e.text.debugDescription)")
    }

    func testPasteTypeHeadingMidLine() {
        let e = RegressionEditor("# Head\n\nabcd")
        defer { e.close() }
        e.select(NSRange(location: 0, length: 6))
        let pb = e.copySelection()
        e.caret(e.index(of: "cd"))
        e.paste(pb)
        XCTAssertFalse(e.shown.contains("#"), "raw # shows: \(e.text.debugDescription)")
    }

    func testSoftWrapCaretGeometry() {
        let long = String(repeating: "word ", count: 60)
        let e = RegressionEditor(long, width: 600)
        defer { e.close() }
        let lm = e.tv.layoutManager!
        // Find the first wrap: the first character on the second line fragment.
        var r = NSRange()
        _ = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: &r)
        let wrap = lm.characterIndexForGlyph(at: NSMaxRange(r))
        let o = e.tv.textContainerOrigin
        let line2 = lm.lineFragmentRect(forGlyphAt: NSMaxRange(r), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
        let glyphX = lm.location(forGlyphAt: NSMaxRange(r)).x + line2.minX
        e.caret(wrap - 1)
        e.command(#selector(Cmd.moveRight(_:)))
        e.spin(0.05)
        let down = e.tv.caretFrame() ?? .zero
        XCTAssertEqual(down.midX, glyphX, accuracy: 2, "caret at the start of a wrapped line is drawn away from its first glyph")
        XCTAssertTrue(down.midY >= line2.minY && down.midY <= line2.maxY)
    }

    func testCaretXMatchesGlyphAtBlockStarts() {
        for (md, word) in [("para\n- item", "item"), ("para\n- [ ] task", "task"), ("para\n> quote", "quote"), ("para\n## Head", "Head"), ("para\n1. one", "one")] {
            let e = RegressionEditor(md)
            defer { e.close() }
            let i = e.index(of: word)
            e.caret(i)
            e.spin(0.05)
            let lm = e.tv.layoutManager!
            let g = lm.glyphIndexForCharacter(at: i)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let gx = frag.minX + lm.location(forGlyphAt: g).x + e.tv.textContainerOrigin.x
            let baseline = frag.minY + lm.location(forGlyphAt: g).y + e.tv.textContainerOrigin.y
            let caret = e.tv.caretFrame() ?? .zero
            let font = e.attr(.font, at: i) as! NSFont
            XCTAssertEqual(caret.midX, gx, accuracy: 1.5, "caret x off for \(md)")
            XCTAssertEqual(caret.maxY, baseline - font.descender, accuracy: 1.5, "caret bottom off for \(md)")
        }
    }

    // MARK: Words, links, lists and edges (round 2)

    func testShiftOptionArrowsSelectWholeTypedWords() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("snake_case end")
        e.caret(0)
        e.command(#selector(Cmd.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(e.tv.visibleText(in: e.sel), "snake_case")
        e.command(#selector(Cmd.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(e.tv.visibleText(in: e.sel), "snake_case end")
        e.command(#selector(Cmd.moveWordLeftAndModifySelection(_:)))
        XCTAssertEqual(e.tv.visibleText(in: e.sel), "snake_case ")
    }

    func testDoubleClickInLinkLabelSelectsTheWord() {
        let e = RegressionEditor("see [the docs](https://a.b) now")
        defer { e.close() }
        let word = e.tv.selectionRange(forProposedRange: NSRange(location: e.index(of: "docs") + 1, length: 0), granularity: .selectByWord)
        XCTAssertEqual((e.text as NSString).substring(with: word), "docs")
    }

    func testLinkWithTypedLabelOverPartOfBold() {
        let e = RegressionEditor("**bold** text")
        defer { e.close() }
        e.select(NSRange(location: 3, length: 8))
        let target = e.tv.linkTarget()
        e.event { e.tv.applyLink(target, label: "new", url: "example.com") }
        XCTAssertEqual(e.shown, "bnewxt")
        XCTAssertTrue(e.text.contains("[new](https://example.com)"), e.text)
        XCTAssertFalse(e.shown.contains("*"), e.text)
    }

    func testEditingALinksAddressKeepsItsFormattedLabel() {
        let e = RegressionEditor("see [**bold** docs](https://a.b) now")
        defer { e.close() }
        e.caret(e.index(of: "docs"))
        let target = e.tv.linkTarget()
        XCTAssertEqual(target.label, "bold docs", "the popover shows the label as drawn")
        e.event { e.tv.applyLink(target, label: target.label, url: "https://c.d") }
        XCTAssertEqual(e.text, "see [**bold** docs](https://c.d) now")
    }

    func testOutdentingNumberedItemRenumbers() {
        let e = RegressionEditor("1. a\n    1. b\n2. c")
        defer { e.close() }
        e.caret(e.index(of: "b") + 1)
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "1. a\n2. b\n3. c")
    }

    func testTypingAndReturnAboveATopImage() throws {
        let e = RegressionEditor("![shot](.assets/shot.png)\nafter", baseURL: try imageDir())
        defer { e.close() }
        e.tv.layoutImageViews()
        e.caret(e.index(of: "after"))
        e.command(#selector(Cmd.moveUp(_:)))
        XCTAssertEqual(e.sel.location, 0)
        XCTAssertNotNil(e.tv.caretFrame(), "the caret shows above the image")
        e.type("Title")
        XCTAssertEqual(e.text, "Title\n![shot](.assets/shot.png)\nafter")
        let f = RegressionEditor("![shot](.assets/shot.png)\nafter", baseURL: try imageDir())
        defer { f.close() }
        f.caret(0)
        f.type("\n")
        XCTAssertEqual(f.text, "\n![shot](.assets/shot.png)\nafter", "Return opens a line above")
        XCTAssertEqual(f.sel.location, 0, "with the caret on it")
    }

    func testArrowsLeaveLinkTargetInOnePress() {
        let e = RegressionEditor("[link](https://example.com/a/long/path) and more")
        defer { e.close() }
        e.caret(e.index(of: "k") + 1)
        e.command(#selector(Cmd.moveRight(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: " and") + 1, "one press steps past the hidden address and the space")
        e.command(#selector(Cmd.moveLeft(_:)))
        e.command(#selector(Cmd.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "k"), "and back into the label")
    }

    // MARK: Rendering

    /// Where `render` writes PNGs for visual review (only with TEST_RUNNER_TYPE_SNAPSHOT_DIR).
    private func snapshotDir() throws -> URL {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        return dir.appendingPathComponent("regressions")
    }

    private func render(_ e: RegressionEditor, name: String, height: CGFloat = 700) throws {
        let auditDir = try snapshotDir()
        e.spin(0.2)
        let tv = e.tv
        let rect = NSRect(x: 0, y: 0, width: tv.bounds.width, height: min(height, tv.bounds.height))
        let rep = tv.bitmapImageRepForCachingDisplay(in: rect)!
        tv.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        let caret = tv.caretFrame()
        let composed = NSImage(size: rect.size, flipped: true) { _ in
            NSColor.white.setFill(); rect.fill()
            image.draw(in: rect)
            if let caret { NSColor.systemRed.setFill(); caret.fill() }
            return true
        }
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        let out = NSBitmapImageRep(data: composed.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try out.write(to: auditDir.appendingPathComponent("\(name).png"))
    }

    private let mixed = """
    Intro paragraph with **bold** and a [link](https://example.com) here.

    ## A heading

    - first item
    - second item that is long enough to wrap onto another line in the column
    - [ ] a task
    - [x] done task

    > a quoted line

    ```
    let code = 1
    ```

    1. one
    2. two

    ---

    Last line.
    """

    func testRenderSelectAll() throws {
        let e = RegressionEditor(mixed, width: 700)
        defer { e.close() }
        e.select(NSRange(location: 0, length: (e.text as NSString).length))
        try render(e, name: "select-all", height: 900)
    }

    func testRenderPartialSelections() throws {
        let e = RegressionEditor(mixed, width: 700)
        defer { e.close() }
        let a = e.index(of: "bold")
        e.select(NSRange(location: a, length: e.index(of: "second") + 6 - a))
        try render(e, name: "select-bold-to-second", height: 500)
        e.select("link")
        try render(e, name: "select-link-label", height: 200)
        let t = e.index(of: "a task")
        e.select(NSRange(location: t, length: e.index(of: "quoted") - t))
        try render(e, name: "select-task-to-quote", height: 700)
        let q = e.index(of: "quoted")
        e.select(NSRange(location: q, length: e.index(of: "two") - q))
        try render(e, name: "select-quote-to-two", height: 900)
    }

    // MARK: Batch 4

    func testDeadKeyBacktickIsNotEscaped() {
        // On many keyboard layouts ` ~ ^ are dead keys: the character is committed over marked text.
        let e = RegressionEditor("")
        defer { e.close() }
        func deadKey(_ c: String) {
            e.event {
                e.tv.setMarkedText(c, selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                e.tv.insertText(c, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        e.type("run ")
        deadKey("`")
        e.type("ls")
        deadKey("`")
        e.type(" and ")
        deadKey("~"); deadKey("~")
        e.type("x")
        deadKey("~"); deadKey("~")
        XCTAssertEqual(e.shown, "run `ls` and ~~x~~", "dead-key punctuation became formatting: \(e.text.debugDescription)")
    }

    func testForwardDeleteBeforeTable() {
        let e = RegressionEditor("para\n| a | b |\n| --- | --- |\n| 1 | 2 |")
        defer { e.close() }
        e.caret(4)
        e.command(#selector(Cmd.deleteForward(_:)))
        XCTAssertFalse(e.shown.contains("---"), "the table's divider row shows as raw text: \(e.shown.debugDescription)")
    }

    func testBackspaceAtStartOfParagraphAfterTable() {
        let e = RegressionEditor("| a | b |\n| --- | --- |\n| 1 | 2 |\npara")
        defer { e.close() }
        e.caret(e.index(of: "para"))
        e.command(#selector(Cmd.deleteBackward(_:)))
        XCTAssertFalse(e.text.contains("|para"), "the paragraph was glued onto the table row: \(e.text.debugDescription)")
    }

    func testCaretVisibleWhenDocumentEndsWithCodeBlock() {
        let e = RegressionEditor("para\n\n```\ncode\n```")
        defer { e.close() }
        e.caret(e.index(of: "code") + 4)
        e.command(#selector(Cmd.moveDown(_:)))
        e.spin(0.05)
        XCTAssertNotNil(e.tv.caretFrame(), "caret invisible at end of doc after a code block (sel \(e.sel))")
        e.command(#selector(Cmd.moveToEndOfDocument(_:)))
        e.spin(0.05)
        XCTAssertNotNil(e.tv.caretFrame(), "caret invisible after Cmd-Down (sel \(e.sel))")
    }

    func testUndoRedoOfReturnInsideBold() {
        let e = RegressionEditor("**bold text** end")
        defer { e.close() }
        e.caret(e.index(of: " text"))
        e.type("\n")
        let after = e.text, afterSel = e.sel
        e.undo.undo()
        XCTAssertEqual(e.text, "**bold text** end")
        XCTAssertEqual(e.sel, NSRange(location: 6, length: 0), "caret back where Return was pressed")
        e.undo.redo()
        XCTAssertEqual(e.text, after)
        XCTAssertEqual(e.sel, afterSel)
    }

    func testUndoRedoOfOptionBackspace() {
        let e = RegressionEditor("one two three")
        defer { e.close() }
        e.caret((e.text as NSString).length)
        e.command(#selector(Cmd.deleteWordBackward(_:)))
        e.undo.undo()
        XCTAssertEqual(e.text, "one two three")
    }

    func testUndoOfListReturnRestoresInOneStep() {
        let e = RegressionEditor("1. a\n2. b")
        defer { e.close() }
        e.caret(4)
        e.type("\n")
        e.undo.undo()
        XCTAssertEqual(e.text, "1. a\n2. b")
        XCTAssertEqual(e.sel, NSRange(location: 4, length: 0))
    }

    func testUndoAfterToggleTaskAndTyping() {
        let e = RegressionEditor("**hi**")
        defer { e.close() }
        e.caret(6)
        e.type(" x")
        e.undo.undo()
        e.undo.undo()
        XCTAssertEqual(e.text, "**hi**")
    }

    func testReturnInMiddleOfLinkLabel() {
        let e = RegressionEditor("see [the docs](https://a.b) now")
        defer { e.close() }
        e.caret(e.index(of: " docs"))
        e.type("\n")
        XCTAssertFalse(e.shown.contains("[") || e.shown.contains("]("), "raw link syntax shows: \(e.shown.debugDescription)")
    }

    func testRetypeSelectedBulletLine() {
        let e = RegressionEditor("para\n- item")
        defer { e.close() }
        e.caret((e.text as NSString).length)
        e.command(#selector(Cmd.moveToBeginningOfLineAndModifySelection(_:)))
        e.type("new")
        XCTAssertTrue(e.text.hasSuffix("- new"), "retyping a selected list item drops the bullet: \(e.text.debugDescription)")
    }

    func testDoubleClickSelectsWholeTypedWord() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("rename snake_case now")
        let c = e.index(of: "case")
        let word = e.tv.selectionRange(forProposedRange: NSRange(location: c + 1, length: 0), granularity: .selectByWord)
        e.select(word)
        XCTAssertEqual(e.tv.visibleText(in: e.sel), "snake_case", "double-click selects only part of the word")
        let d = e.tv.selectionRange(forProposedRange: NSRange(location: 2, length: 0), granularity: .selectByWord)
    }

    func testOptionRightOverTypedWord() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("snake_case end")
        e.caret(0)
        e.command(#selector(Cmd.moveWordRight(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: " end"), "Option-Right stops inside the word")
    }

    // MARK: Batch 5: undo then keep writing

    func testUndoReturnInBoldThenType() {
        let e = RegressionEditor("Some **bold text** end")
        defer { e.close() }
        e.caret(e.index(of: " text"))
        e.type("\n")
        e.undo.undo()
        e.type("X")
        XCTAssertEqual(e.text, "Some **boldX text** end", "after undoing Return the next key replaced the paragraph")
    }

    func testUndoSpaceAfterBoldThenType() {
        let e = RegressionEditor("**hi**")
        defer { e.close() }
        e.caret(6)
        e.type(" x")
        e.undo.undo()
        e.type("Y")
        XCTAssertEqual(InlineFormatter.strayMarkers(in: e.text), 0, "stray markers: \(e.text.debugDescription)")
    }

    func testUndoHealedLineThenType() {
        let e = RegressionEditor("a **b** c")
        defer { e.close() }
        e.caret(e.index(of: "b**") + 1)
        e.command(#selector(Cmd.deleteBackward(_:)))
        e.undo.undo()
        e.type("Z")
        XCTAssertEqual(InlineFormatter.strayMarkers(in: e.text), 0, "stray markers: \(e.text.debugDescription)")
    }

    // MARK: Batch 6

    func testBoldAtCaretInTypedSnakeCase() {
        let e = RegressionEditor("")
        defer { e.close() }
        e.type("use snake_case here")
        e.caret(e.index(of: "nake"))
        e.event { e.controller.bold() }
        XCTAssertTrue(e.text.contains("**snake\\_case**"), "only part of the word was bolded: \(e.text.debugDescription)")
    }

    func testCmdUpOnDocumentStartingWithBullet() {
        let e = RegressionEditor("- first\n- second")
        defer { e.close() }
        e.caret(e.index(of: "second"))
        e.command(#selector(Cmd.moveToBeginningOfDocument(_:)))
        e.type("A")
        XCTAssertTrue(e.text.hasPrefix("- A"), "typed in front of the bullet: \(e.text.debugDescription)")
    }

    func testReturnAtStartOfTitleOfNewPage() {
        let e = RegressionEditor("# My title\n\nBody")
        defer { e.close() }
        e.caret(e.index(of: "Body"))
        e.command(#selector(Cmd.moveToBeginningOfDocument(_:)))
        e.type("\n")
        XCTAssertTrue(e.text.contains("# My title"), "the title was demoted to body text: \(e.text.debugDescription)")
    }

    func testRenderSoftWrapCmdRight() throws {
        let e = RegressionEditor(String(repeating: "word ", count: 60), width: 600)
        defer { e.close() }
        e.caret(3)
        e.command(#selector(Cmd.moveToEndOfLine(_:)))
        try render(e, name: "softwrap-cmd-right", height: 250)
    }

    func testRenderTaskSelected() throws {
        let e = RegressionEditor("- [ ] open task\n- [x] done task\n\n> quote\n\n---\n\nend", width: 600)
        defer { e.close() }
        try render(e, name: "tasks-unselected", height: 400)
        e.select(NSRange(location: 0, length: (e.text as NSString).length))
        try render(e, name: "tasks-selected", height: 400)
    }

    func testRenderNewCarets() throws {
        let dir = try imageDir()
        let top = RegressionEditor("![shot](.assets/shot.png)\nafter the image", baseURL: dir, width: 600)
        defer { top.close() }
        top.tv.layoutImageViews()
        top.caret(top.index(of: "after"))
        top.command(#selector(Cmd.moveUp(_:)))
        try render(top, name: "caret-above-top-image", height: 400)
        let rule = RegressionEditor("para\n---", width: 600)
        defer { rule.close() }
        rule.caret(4)
        rule.command(#selector(Cmd.moveDown(_:)))
        try render(rule, name: "caret-below-trailing-divider", height: 250)
        let code = RegressionEditor("para\n\n```\ncode\n```", width: 600)
        defer { code.close() }
        code.command(#selector(Cmd.moveToEndOfDocument(_:)))
        try render(code, name: "caret-below-trailing-code", height: 300)
        let link = RegressionEditor("see [the docs](https://a.b) now and **bold** x", width: 600)
        defer { link.close() }
        let start = link.index(of: "docs")
        link.select(NSRange(location: start, length: link.index(of: "now") + 3 - start))
        link.event { link.controller.bold() }
        try render(link, name: "bold-over-part-of-link", height: 200)
    }

    func testRenderCarets() throws {
        let e = RegressionEditor(mixed, width: 700)
        defer { e.close() }
        for (name, word) in [("caret-heading", "A heading"), ("caret-task", "a task"), ("caret-done", "done task"), ("caret-item", "first item"), ("caret-quote", "a quoted"), ("caret-code", "let code"), ("caret-one", "one")] {
            e.caret(e.index(of: word))
            try render(e, name: name, height: 700)
        }
    }
}

/// Getting rid of code blocks and tables, and typing in them at the end of a page.
@MainActor
final class BlockRemovalTests: XCTestCase {
    func testBackspaceInEmptyCodeBlockRemovesIt() {
        let e = RegressionEditor("Intro\n```\n\n```\nMore")
        defer { e.close() }
        e.caret(e.index(of: "```") + 4)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\n\nMore", "the block becomes an empty line")
        XCTAssertEqual(e.sel, NSRange(location: 6, length: 0))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\nMore")
        e.undo.undo(); e.undo.undo()
        XCTAssertEqual(e.text, "Intro\n```\n\n```\nMore")
    }

    func testBackspaceInEmptyCodeBlockAtTheEndOfTheDocument() {
        let e = RegressionEditor("Intro\n\n```swift\n\n```")
        defer { e.close() }
        e.caret(e.index(of: "swift") + 6)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\n\n")
        XCTAssertEqual(e.sel.location, 7)
    }

    func testBackspaceAtStartOfCodeSelectsThenDeletesTheBlock() {
        let doc = "Intro\n```\nlet a = 1\nlet b = 2\n```\nMore"
        let e = RegressionEditor(doc)
        defer { e.close() }
        let block = NSRange(location: 6, length: (doc as NSString).length - 6 - 5)
        e.caret(e.index(of: "let a"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, doc, "the first Backspace only selects")
        XCTAssertEqual(e.sel, block)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\n\nMore")
        XCTAssertEqual(e.sel, NSRange(location: 6, length: 0))
    }

    func testSelectedCodeBlockIsTintedWhole() {
        let e = RegressionEditor("Intro\n```\nab\n```\nMore")
        defer { e.close() }
        let whole = e.tv.selectionPath(for: NSRange(location: 6, length: 10)).bounds
        let text = e.tv.selectionPath(for: NSRange(location: e.index(of: "ab"), length: 2)).bounds
        XCTAssertGreaterThan(whole.width, text.width * 5, "the block's full width, not just its text")
        XCTAssertGreaterThan(whole.height, text.height, "fences included")
    }

    func testBackspaceElsewhereInCodeStillDeletesCharacters() {
        let e = RegressionEditor("```\nab\n\ncd\n```")
        defer { e.close() }
        e.caret(e.index(of: "cd"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "```\nab\ncd\n```")
        e.caret(e.index(of: "ab") + 2)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "```\na\ncd\n```")
    }

    func testEmptyFirstLineAboveCodeStillJustGoes() {
        let e = RegressionEditor("```\n\ncode\n```")
        defer { e.close() }
        e.caret(4)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "```\ncode\n```")
    }

    func testBackspaceAfterABlockWithNoLinesSelectsIt() {
        let e = RegressionEditor("```\n```\nMore")
        defer { e.close() }
        e.caret(e.index(of: "More"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.sel, NSRange(location: 0, length: 7))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "\nMore")
    }

    func testBackspaceInEmptyTableRemovesIt() {
        let doc = "Intro\n" + EditorController.tableSnippet + "\nMore"
        let e = RegressionEditor(doc)
        defer { e.close() }
        e.caret(6 + 2)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\n\nMore")
        XCTAssertEqual(e.sel, NSRange(location: 6, length: 0))
    }

    func testBackspaceAtTableStartSelectsThenDeletesIt() {
        let table = "| Name | Notes |\n| --- | --- |\n| kdf |   |"
        let e = RegressionEditor("Intro\n" + table + "\nMore")
        defer { e.close() }
        e.caret(e.index(of: "Name"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.sel, NSRange(location: 6, length: (table as NSString).length))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "Intro\n\nMore")
        e.undo.undo()
        XCTAssertEqual(e.text, "Intro\n" + table + "\nMore")
    }

    /// Backspace at the start of any other cell deletes nothing: it steps back to the end of the
    /// cell before (from a row's first cell, the end of the row above).
    func testBackspaceAtOtherCellStartsStepsBack() {
        let doc = "| Name | Notes |\n| --- | --- |\n| kdf |   |"
        let e = RegressionEditor(doc)
        defer { e.close() }
        for (word, back) in [("Notes", "Name"), ("kdf", "Notes")] {
            e.caret(e.index(of: word))
            e.command(#selector(NSResponder.deleteBackward(_:)))
            XCTAssertEqual(e.text, doc)
            XCTAssertEqual(e.sel, NSRange(location: e.index(of: back) + back.count, length: 0), word)
        }
    }

    func testContextMenuOffersCodeBlockActions() throws {
        let doc = "Intro\n```\nlet a = 1\n```\nMore"
        let e = RegressionEditor(doc)
        defer { e.close() }
        let at = e.index(of: "let a")
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let coordinator = try XCTUnwrap(e.tv.delegate as? EditorTextView.Coordinator)
        let menu = try XCTUnwrap(coordinator.textView(e.tv, menu: NSMenu(), for: event, at: at))
        let code = try XCTUnwrap(menu.items.first { $0.title == "Code Block" }?.submenu)
        XCTAssertEqual(code.items.filter { !$0.isSeparatorItem }.map(\.title), ["Copy Code", "Delete Code Block"])
        XCTAssertNil(coordinator.textView(e.tv, menu: NSMenu(), for: event, at: 2)?.items.first { $0.title == "Code Block" })

        let pb = NSPasteboard(name: NSPasteboard.Name("TypeRegression-\(UUID().uuidString)"))
        e.tv.copyCodeBlock(at: at, to: pb)
        XCTAssertEqual(pb.string(forType: .string), "let a = 1")
        pb.releaseGlobally()
        e.event { e.tv.deleteCodeBlock(at: at) }
        XCTAssertEqual(e.text, "Intro\nMore")
    }

    /// Typing in a code block or comment at the end of a long page: the page keeps its height
    /// and scroll position on every keystroke (it used to restyle and re-lay out the whole page).
    func testTypingAtTheEndOfThePageNeverMovesIt() {
        var doc = (1...60).map { "Paragraph \($0) with some words that wrap across the column a little bit maybe." }.joined(separator: "\n\n")
        doc += "\n\n```\nHey there buddy\n```"
        let comment = doc.replacingOccurrences(of: "```\nHey there buddy\n```", with: "<!-- Hey there buddy -->")
        for text in [doc, comment] {
            let e = RegressionEditor(text)
            defer { e.close() }
            let clip = e.tv.enclosingScrollView!.contentView
            clip.postsBoundsChangedNotifications = true
            e.tv.postsFrameChangedNotifications = true
            e.caret(e.index(of: "buddy") + 5)
            e.tv.scrollRangeToVisible(NSRange(location: (e.text as NSString).length, length: 0))
            e.spin(0.2)
            var changes: [String] = []
            let observers = [
                NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
                    MainActor.assumeIsolated { changes.append("scrolled to \(clip.bounds.origin.y)") }
                },
                NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: e.tv, queue: nil) { _ in
                    MainActor.assumeIsolated { changes.append("height \(e.tv.frame.height)") }
                },
            ]
            defer { observers.forEach(NotificationCenter.default.removeObserver) }
            for ch in ["x", " ", "y", " ", "z"] {
                e.type(ch)
                e.spin(0.05)
            }
            XCTAssertEqual(changes, [], text == doc ? "code" : "comment")
            XCTAssertTrue(e.text.contains("buddyx y z"))
            XCTAssertNotNil(e.attr(.typeCode, at: e.index(of: "buddyx")) ?? e.attr(.typeComment, at: e.index(of: "buddyx")))
        }
    }

    func testThePageStillGetsShorterWhenLinesGo() {
        var doc = (1...40).map { "Paragraph \($0) with words." }.joined(separator: "\n\n")
        doc += "\n\n```\ncode\n```"
        let e = RegressionEditor(doc)
        defer { e.close() }
        e.caret(e.index(of: "code") + 4)
        e.type("\n\n\n\n")
        e.spin(0.05)
        let tall = e.tv.frame.height
        e.command(#selector(NSResponder.deleteBackward(_:)), times: 4)
        e.spin(0.05)
        XCTAssertLessThan(e.tv.frame.height, tall - 40)
    }
}
