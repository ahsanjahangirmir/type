import XCTest
import SwiftUI
@testable import TypeApp

/// Folding through edits, end to end in a live editor: Return and Tab on folded lines, undo
/// bringing folds back, selections meeting folded lines, writing below a fold, and the chevron.
@MainActor
final class FoldingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Motion.overrideReduced = true
    }

    override func tearDown() {
        Motion.overrideReduced = nil
        super.tearDown()
    }

    // MARK: Helpers

    private func at(_ s: String, _ e: RegressionEditor) -> Int {
        let r = (e.text as NSString).range(of: s)
        precondition(r.location != NSNotFound, "\(s) not in \(e.text.debugDescription)")
        return r.location
    }

    private func lineStart(_ s: String, _ e: RegressionEditor) -> Int {
        (e.text as NSString).lineRange(for: NSRange(location: at(s, e), length: 0)).location
    }

    private func lineEnd(_ s: String, _ e: RegressionEditor) -> Int {
        let ns = e.text as NSString
        let line = ns.lineRange(for: NSRange(location: at(s, e), length: 0))
        return NSMaxRange(line) > line.location && ns.character(at: NSMaxRange(line) - 1) == 10 ? NSMaxRange(line) - 1 : NSMaxRange(line)
    }

    private func fold(_ s: String, _ e: RegressionEditor) {
        let anchor = lineStart(s, e)
        e.tv.fold(anchor, animated: false)
        settle(e)
        XCTAssertTrue(e.tv.isFolded(anchor), "\(s) folds")
    }

    /// What the fold on the line holding `s` hides, or nil when that line isn't folded.
    private func hidden(_ s: String, _ e: RegressionEditor) -> String? {
        let anchor = lineStart(s, e)
        guard e.tv.isFolded(anchor), let h = e.tv.foldedRange(at: anchor) else { return nil }
        return (e.text as NSString).substring(with: h)
    }

    /// Lets the editor catch up: the run loop turns until the folds have followed the last edit (a
    /// fixed wait can pass without a turn on a busy machine).
    private func settle(_ e: RegressionEditor) {
        let deadline = Date().addingTimeInterval(2)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        while e.tv.outlining.refreshScheduled && Date() < deadline
        RunLoop.main.run(mode: .default, before: Date())
    }

    private func shown(_ s: String, _ e: RegressionEditor) -> Bool { !e.tv.isCollapsed(at(s, e)) }

    private func caretShows(_ e: RegressionEditor, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(e.tv.isCollapsed(e.sel.location), "the caret is on a line that shows", file: file, line: line)
    }

    // MARK: Return

    func testReturnAtTheEndOfAFoldedLineStartsTheNextLineAfterWhatItHides() {
        let cases: [(page: String, folded: String, after: String, hides: String, typed: String)] = [
            ("## A\ntext\nmore\n\n## B\n", "## A", "## A\ntext\nmore\n\n\n## B\n", "text\nmore\n", "## A\ntext\nmore\nZ\n\n## B\n"),
            ("- a\n    - child\n- b\n", "- a", "- a\n    - child\n- \n- b\n", "    - child\n", "- a\n    - child\n- Z\n- b\n"),
            ("1. a\n    1. child\n2. b\n", "1. a", "1. a\n    1. child\n2. \n3. b\n", "    1. child\n", "1. a\n    1. child\n2. Z\n3. b\n"),
            ("- [x] a\n    - child\n", "- [x] a", "- [x] a\n    - child\n- [ ] \n", "    - child\n", "- [x] a\n    - child\n- [ ] Z\n"),
            // The folded lines end the page, with no newline after them.
            ("- a\n    - child", "- a", "- a\n    - child\n- ", "    - child\n", "- a\n    - child\n- Z"),
            ("## A\ntext", "## A", "## A\ntext\n", "text\n", "## A\ntext\nZ"),
            // With one: the page's empty last line stays last.
            ("## A\ntext\n", "## A", "## A\ntext\n\n", "text\n", "## A\ntext\nZ\n"),
        ]
        for c in cases {
            let e = RegressionEditor(c.page)
            defer { e.close() }
            fold(c.folded, e)
            let before = hidden(c.folded, e)
            e.caret(lineEnd(c.folded, e))
            e.type("\n")
            settle(e)
            XCTAssertEqual(e.text, c.after, c.page)
            XCTAssertEqual(hidden(c.folded, e), c.hides, "\(c.page): the fold stays, with what it hid")
            caretShows(e)
            e.type("Z")
            settle(e)
            XCTAssertEqual(e.text, c.typed, c.page)
            XCTAssertTrue(shown("Z", e), "\(c.page): what's typed shows")
            XCTAssertEqual(hidden(c.folded, e), c.hides, c.page)
            // One undo step each.
            e.undo.undo()
            e.undo.undo()
            settle(e)
            XCTAssertEqual(e.text, c.page, c.page)
            XCTAssertEqual(hidden(c.folded, e), before, c.page)
            XCTAssertEqual(e.sel, NSRange(location: lineEnd(c.folded, e), length: 0), "\(c.page): undo puts the caret back on the folded line")
        }
    }

    func testReturnWithTheFoldedLineSelectedToItsEndReplacesTheSelectionFirst() {
        let e = RegressionEditor("- alpha\n    - child\n- b\n")
        defer { e.close() }
        fold("- alpha", e)
        e.select(NSRange(location: at("pha", e), length: 3))
        e.type("\n")
        settle(e)
        XCTAssertEqual(e.text, "- al\n    - child\n- \n- b\n")
        XCTAssertEqual(hidden("- al", e), "    - child\n")
        XCTAssertEqual(e.sel, NSRange(location: at("- \n- b", e) + 2, length: 0))
    }

    func testReturnElsewhereOnAFoldedItemKeepsTheFoldWithItsChildren() {
        // Just after the bullet: an empty item goes in above, and the fold moves down with its line.
        let e = RegressionEditor("- a\n    - child\n- b\n")
        defer { e.close() }
        fold("- a", e)
        e.caret(2)
        e.type("\n")
        settle(e)
        XCTAssertEqual(e.text, "- \n- a\n    - child\n- b\n")
        XCTAssertEqual(hidden("- a", e), "    - child\n")
        // Splitting the item: the children stay with the line just above them, still folded.
        let f = RegressionEditor("- ab\n    - child\n- c\n")
        defer { f.close() }
        fold("- ab", f)
        f.caret(3)
        f.type("\n")
        settle(f)
        XCTAssertEqual(f.text, "- a\n- b\n    - child\n- c\n")
        XCTAssertEqual(hidden("- b", f), "    - child\n")
        XCTAssertNil(hidden("- a", f))
        caretShows(f)
    }

    func testReturnBeforeAFoldedHeadingMovesTheFoldDownWithIt() {
        let e = RegressionEditor("intro\n## A\ntext\n")
        defer { e.close() }
        fold("## A", e)
        e.caret(lineStart("## A", e))
        e.type("\n")
        settle(e)
        XCTAssertEqual(e.text, "intro\n\n## A\ntext\n")
        XCTAssertEqual(hidden("## A", e), "text\n")
    }

    // MARK: Undo

    func testUndoBringsBackAFoldDeletedAcrossAndRedoTakesItAgain() {
        let page = "intro\n## A\none\ntwo\n\n## B\nend\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## A", e)
        let from = at("tro", e), to = at("B\nend", e)
        e.select(NSRange(location: from, length: to - from))
        e.event { e.tv.deleteBackward(nil) }
        settle(e)
        XCTAssertEqual(e.text, "inB\nend\n")
        XCTAssertTrue(e.tv.outlining.folds.isEmpty)
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## A", e), "one\ntwo\n", "the fold is back")
        XCTAssertFalse(shown("one", e))
        e.undo.redo()
        settle(e)
        XCTAssertEqual(e.text, "inB\nend\n")
        XCTAssertTrue(e.tv.outlining.folds.isEmpty)
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## A", e), "one\ntwo\n")
    }

    func testUndoBringsBackAFoldWhoseLineStoppedFolding() {
        // Backspace at the start of a heading's text takes its "## " away: the section shows, and
        // undo folds it again.
        let page = "## A\none\ntwo\n## B\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## A", e)
        e.caret(3)
        e.event { e.tv.deleteBackward(nil) }
        settle(e)
        XCTAssertEqual(e.text, "A\none\ntwo\n## B\n")
        XCTAssertTrue(shown("one", e))
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## A", e), "one\ntwo\n")
        caretShows(e)
        // A list item made a plain line the same way.
        let f = RegressionEditor("- a\n    - x\n- b\n")
        defer { f.close() }
        fold("- a", f)
        f.caret(2)
        f.event { f.tv.deleteBackward(nil) }
        settle(f)
        XCTAssertTrue(f.tv.outlining.folds.isEmpty)
        f.undo.undo()
        settle(f)
        XCTAssertEqual(f.text, "- a\n    - x\n- b\n")
        XCTAssertEqual(hidden("- a", f), "    - x\n")
    }

    func testUndoAfterSelectAllAndDeleteBringsBackEveryFold() {
        let page = "## A\none\n## B\ntwo\n- c\n    - three\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## A", e)
        fold("## B", e)
        fold("- c", e)
        e.event { e.tv.selectAll(nil) }
        e.event { e.tv.deleteBackward(nil) }
        settle(e)
        XCTAssertEqual(e.text, "")
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## A", e), "one\n")
        XCTAssertEqual(hidden("## B", e), "two\n- c\n    - three\n")
        XCTAssertEqual(hidden("- c", e), "    - three\n")
    }

    func testTypingOverAFoldIsOneUndoStepAfterTypingElsewhere() {
        let page = "top\n## A\none\n## B\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## A", e)
        e.caret(3)
        e.type("abc")
        let from = at("## A", e), to = at("## B", e)
        e.select(NSRange(location: from, length: to - from))
        e.type("x")
        settle(e)
        XCTAssertEqual(e.text, "topabc\nx## B\n")
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, "topabc\n## A\none\n## B\n", "the first undo takes back only what replaced the fold")
        XCTAssertEqual(hidden("## A", e), "one\n")
        while e.undo.canUndo { e.undo.undo() }
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## A", e), "one\n")
    }

    // MARK: Tab

    func testTabAndShiftTabOnAFoldedItemTakeItsHiddenLinesAlong() {
        let page = "- a\n- b\n    - x\n    - y\n- c\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("- b", e)
        e.caret(lineEnd("- b", e))
        e.type("\t")
        settle(e)
        XCTAssertEqual(e.text, "- a\n    - b\n        - x\n        - y\n- c\n")
        XCTAssertEqual(hidden("- b", e), "        - x\n        - y\n", "still folded, children and all")
        XCTAssertEqual(e.sel, NSRange(location: lineEnd("- b", e), length: 0))
        e.command(#selector(NSResponder.insertBacktab(_:)))
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("- b", e), "    - x\n    - y\n")
        e.undo.undo()
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("- b", e), "    - x\n    - y\n")
        // A top-level item can't go further out: nothing moves, the fold stays.
        e.command(#selector(NSResponder.insertBacktab(_:)))
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("- b", e), "    - x\n    - y\n")
    }

    /// The report: in a zoom, Shift-Tab on an item whose child is folded kept nothing (the list
    /// flattened, the fold gone) and ⌘Z did nothing. It goes one level out with its children, the
    /// fold kept, and undo and redo take it back and forth, fold and all.
    func testShiftTabInAZoomOverAFoldKeepsItAndUndoes() {
        let md = "- P\n  - a\n    - b\n      - c\n        - d\n- Q\n"
        let out = "- P\n  - a\n  - b\n    - c\n      - d\n- Q\n"
        let e = RegressionEditor(md)
        defer { e.close() }
        e.spin(0.3)
        e.tv.zoom(into: 0, animated: false)
        e.spin(0.4)
        fold("- c", e)
        e.caret(at("b\n", e))
        e.command(#selector(NSResponder.insertBacktab(_:)))
        settle(e)
        XCTAssertEqual(e.text, out)
        XCTAssertEqual(hidden("- c", e), "      - d\n", "c stays folded, hiding d at its new depth")
        XCTAssertEqual(e.tv.zoomedRange, NSRange(location: 0, length: (out as NSString).range(of: "- Q").location))
        XCTAssertTrue(e.undo.canUndo)
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(hidden("- c", e), "        - d\n", "undo brings it back as it was, folded")
        XCTAssertTrue(e.undo.canRedo)
        e.undo.redo()
        settle(e)
        XCTAssertEqual(e.text, out)
        XCTAssertEqual(hidden("- c", e), "      - d\n")
    }

    /// The same with the item itself folded, outside a zoom and in one.
    func testShiftTabOnAFoldedItemGoesOneLevelOutWithAllItHides() {
        let md = "- P\n  - a\n    - b\n      - c\n        - d\n- Q\n"
        let out = "- P\n  - a\n  - b\n    - c\n      - d\n- Q\n"
        for zoom in [false, true] {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.spin(0.3)
            if zoom {
                e.tv.zoom(into: 0, animated: false)
                e.spin(0.4)
            }
            fold("- b", e)
            e.caret(lineEnd("- b", e))
            e.command(#selector(NSResponder.insertBacktab(_:)))
            settle(e)
            XCTAssertEqual(e.text, out, "zoomed: \(zoom)")
            XCTAssertEqual(hidden("- b", e), "    - c\n      - d\n", "zoomed: \(zoom): still folded, its children with it")
            e.command(#selector(NSResponder.insertBacktab(_:)))
            settle(e)
            XCTAssertEqual(e.text, zoom ? out : "- P\n  - a\n- b\n  - c\n    - d\n- Q\n", "zoomed: \(zoom): \(zoom ? "no further out than the zoom" : "to the margin")")
            // Two steps either way (in the zoom, the second Shift-Tab is an empty group in this harness).
            e.undo.undo()
            e.undo.undo()
            settle(e)
            XCTAssertEqual(e.text, md, "zoomed: \(zoom)")
            XCTAssertEqual(hidden("- b", e), "      - c\n        - d\n", "zoomed: \(zoom)")
        }
    }

    func testTabOnAFoldedNumberedItemRenumbersAroundIt() {
        let e = RegressionEditor("1. a\n2. b\n    1. x\n3. c\n")
        defer { e.close() }
        fold("2. b", e)
        e.caret(lineEnd("2. b", e))
        e.type("\t")
        settle(e)
        XCTAssertEqual(e.text, "1. a\n    1. b\n        1. x\n2. c\n")
        XCTAssertEqual(hidden("1. b", e), "        1. x\n")
    }

    func testANewItemTabbedUnderAFoldedItemOpensIt() {
        let e = RegressionEditor("- a\n    - child\n- b\n")
        defer { e.close() }
        fold("- a", e)
        e.caret(lineEnd("- a", e))
        e.type("\nnew\t")
        e.spin(0.3)
        XCTAssertEqual(e.text, "- a\n    - child\n    - new\n- b\n")
        XCTAssertTrue(e.tv.outlining.folds.isEmpty, "it opens, so the item is seen going in")
        caretShows(e)
    }

    // MARK: Selections

    func testFoldingWithASelectionKeepsItToTheLinesShown() {
        let e = RegressionEditor("## A\none\ntwo\n## B\n")
        defer { e.close() }
        e.select(NSRange(location: 1, length: at("wo", e) - 1))
        e.tv.fold(0, animated: false)
        settle(e)
        XCTAssertEqual(e.sel, NSRange(location: 1, length: 3), "up to the end of the folded line")
        // A selection starting inside goes on from after the fold.
        e.tv.unfold(0, animated: false)
        e.select(NSRange(location: at("ne", e), length: at("B", e) - at("ne", e)))
        e.tv.fold(0, animated: false)
        settle(e)
        XCTAssertEqual(e.sel, NSRange(location: at("## B", e), length: 3))
    }

    func testShiftArrowsTakeAFoldedLinesHiddenLinesWhole() {
        let e = RegressionEditor("- a\n    - x\n    - y\nnext\n")
        defer { e.close() }
        e.tv.simulatesKeyboard = true
        fold("- a", e)
        let end = lineEnd("- a", e), after = at("next", e)
        e.caret(end)
        e.command(#selector(NSResponder.moveRightAndModifySelection(_:)))
        XCTAssertEqual(e.sel, NSRange(location: end, length: after - end), "the hidden lines, whole")
        e.command(#selector(NSResponder.moveRightAndModifySelection(_:)))
        XCTAssertEqual(e.sel, NSRange(location: end, length: after + 1 - end), "the next press goes on into the next line")
        e.command(#selector(NSResponder.moveLeftAndModifySelection(_:)))
        XCTAssertEqual(e.sel, NSRange(location: end, length: after - end))
        e.command(#selector(NSResponder.moveLeftAndModifySelection(_:)))
        XCTAssertEqual(e.sel, NSRange(location: end, length: 0))
        // From below, going back.
        e.caret(after)
        e.command(#selector(NSResponder.moveLeftAndModifySelection(_:)))
        XCTAssertEqual(e.sel, NSRange(location: end, length: after - end))
        // ⌥⇧↓ at the end of the folded line: to the end of the next paragraph shown.
        e.caret(end)
        e.command(#selector(NSResponder.moveParagraphForwardAndModifySelection(_:)))
        XCTAssertGreaterThanOrEqual(NSMaxRange(e.sel), after, "never ending inside the hidden lines")
    }

    // MARK: Writing below a fold

    func testWritingBelowAFoldedSectionStaysInSight() {
        let e = RegressionEditor("## A\ntext\n\n## B\n")
        defer { e.close() }
        fold("## A", e)
        e.caret(at("\n\n## B", e) + 1)
        caretShows(e)
        e.type("hi")
        settle(e)
        XCTAssertEqual(e.text, "## A\ntext\nhi\n## B\n")
        XCTAssertTrue(shown("hi", e), "what's written below the fold shows")
        XCTAssertEqual(hidden("## A", e), "text\n", "the fold keeps to what it hid")
        caretShows(e)
        // Folded again, it takes in what its section now holds.
        e.tv.unfold(0, animated: false)
        e.tv.fold(0, animated: false)
        settle(e)
        XCTAssertEqual(hidden("## A", e), "text\nhi\n")
    }

    /// A fold that hides less than its section (lines were written below it since) stays folded through
    /// a move elsewhere on the page and through that move's undo, hiding exactly its lines.
    func testAFoldKeepsToItsLinesThroughAMoveElsewhere() {
        let e = RegressionEditor("one\n\ntwo\n\n## A\ntext\n\n## B\n")
        defer { e.close() }
        fold("## A", e)
        e.caret(at("\n\n## B", e) + 1)
        e.type("hi")
        settle(e)
        XCTAssertEqual(e.text, "one\n\ntwo\n\n## A\ntext\nhi\n## B\n")
        XCTAssertEqual(hidden("## A", e), "text\n")

        e.caret(0)
        e.event { XCTAssertTrue(e.tv.moveBlocks(.down)) }
        e.tv.finishOutlineMotion()
        settle(e)
        XCTAssertEqual(e.text, "two\n\none\n\n## A\ntext\nhi\n## B\n")
        XCTAssertEqual(hidden("## A", e), "text\n", "a move elsewhere leaves the fold closed, hiding the same lines")
        XCTAssertTrue(shown("hi", e), "what was written below it still shows")

        e.undo.undo()
        e.tv.finishOutlineMotion()
        settle(e)
        XCTAssertEqual(e.text, "one\n\ntwo\n\n## A\ntext\nhi\n## B\n")
        XCTAssertEqual(hidden("## A", e), "text\n", "and so does its undo")
    }

    func testLeftArrowFromTheNextItemStopsAtTheEndOfTheFoldedLine() {
        for page in ["- a\n    - x\n- b\n", "## A\ntext\n## B\n", "- a\n    - x\n    - y\n- [ ] b\n"] {
            let e = RegressionEditor(page)
            defer { e.close() }
            e.tv.simulatesKeyboard = true
            fold(page.hasPrefix("##") ? "## A" : "- a", e)
            let below = page.hasPrefix("##") ? at("B", e) : at("b\n", e)
            e.caret(below)
            e.command(#selector(NSResponder.moveLeft(_:)))
            XCTAssertEqual(e.sel, NSRange(location: lineEnd(page.hasPrefix("##") ? "## A" : "- a", e), length: 0), page)
            caretShows(e)
        }
    }

    func testAPageShownAgainKeepsEachFoldToTheLinesItHid() {
        let e = RegressionEditor("## A\ntext\n\n## B\n")
        defer { e.close() }
        fold("## A", e)
        e.caret(at("\n\n## B", e) + 1)
        e.type("hi")
        settle(e)
        XCTAssertEqual(hidden("## A", e), "text\n")
        // Back to the page later (another page was shown in between): its view state comes back.
        let state = e.tv.outlining.state
        let f = RegressionEditor(e.text)
        defer { f.close() }
        f.tv.restoreOutline(state)
        settle(f)
        XCTAssertEqual(hidden("## A", f), "text\n", "what was written below stays in sight")
        XCTAssertTrue(shown("hi", f))
    }

    func testTheEmptyLastLineUnderAFoldedLastSectionTakesTheCaret() {
        let e = RegressionEditor("## A\ntext\n")
        defer { e.close() }
        fold("## A", e)
        e.caret(10)
        XCTAssertEqual(e.sel.location, 10, "the page's empty last line, under the fold")
        e.type("Z")
        settle(e)
        XCTAssertEqual(e.text, "## A\ntext\nZ")
        XCTAssertTrue(shown("Z", e))
        XCTAssertEqual(hidden("## A", e), "text\n")
        // ↓ from the folded line goes there too.
        e.caret(2)
        e.command(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(e.sel.location, at("Z", e))
    }

    // MARK: Following edits to the folded line

    func testAHeadingMadeDeeperKeepsItsFoldAndUndoBringsBackAllItHid() {
        let page = "## Alpha\none\ntwo\n\n### Deep\ndeeper\n## B\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## Alpha", e)
        XCTAssertEqual(hidden("## Alpha", e), "one\ntwo\n\n### Deep\ndeeper\n")
        e.caret(at("Alpha", e) + 2)
        e.event { e.controller.heading(3) }
        settle(e)
        XCTAssertEqual(e.text, "### Alpha\none\ntwo\n\n### Deep\ndeeper\n## B\n")
        XCTAssertEqual(hidden("### Alpha", e), "one\ntwo\n", "it keeps to its section, which now ends before Deep")
        XCTAssertTrue(shown("deeper", e))
        e.undo.undo()
        settle(e)
        XCTAssertEqual(e.text, page)
        XCTAssertEqual(hidden("## Alpha", e), "one\ntwo\n\n### Deep\ndeeper\n", "undo brings back all it hid")
        e.undo.redo()
        settle(e)
        XCTAssertEqual(hidden("### Alpha", e), "one\ntwo\n")
        // Made shallower, it keeps to the lines it hid.
        e.undo.undo()
        settle(e)
        e.event { e.controller.heading(1) }
        settle(e)
        XCTAssertEqual(hidden("# Alpha", e), "one\ntwo\n\n### Deep\ndeeper\n")
        XCTAssertTrue(shown("## B", e))
    }

    func testAFoldFollowsItsLineWhenItsStartIsRewritten() {
        let e = RegressionEditor("- a\n    - x\n- b\n")
        defer { e.close() }
        fold("- a", e)
        e.event { e.tv.replace(NSRange(location: 0, length: 2), with: "1. ", caret: nil) }
        settle(e)
        XCTAssertEqual(e.text, "1. a\n    - x\n- b\n")
        XCTAssertEqual(hidden("1. a", e), "    - x\n")
        // Indented (as by typing spaces before it), it still folds what's deeper.
        e.event { e.tv.replace(NSRange(location: 0, length: 0), with: "  ", caret: nil) }
        settle(e)
        XCTAssertEqual(hidden("1. a", e), "    - x\n")
    }

    // MARK: Chevron

    func testTheChevronSitsJustLeftOfEachListItemsBullet() {
        let e = RegressionEditor("# Head\n\n- one\n    - two\n        - three\n            - four\n            - kid\n        - k\n    - k\n- k\n\n1. n\n    - k\n- [ ] task\n    - k\n")
        defer { e.close() }
        let tv = e.tv
        for item in ["- one", "- two", "- three", "- four", "1. n", "- [ ] task"] {
            let anchor = lineStart(item, e)
            tv.setFoldHover(anchor)
            guard let ring = tv.foldedBulletRingRect(anchor) else { XCTFail(item); continue }
            let chevron = tv.outlining.chevron.frame
            let ink = NSRect(x: chevron.midX - FoldChevronView.inkWidth / 2, y: chevron.midY - 2.25, width: FoldChevronView.inkWidth, height: 4.5)
            let halo = ring.box ? ring.rect.width : BulletHaloView.haloDiameter(ring: ring.rect, room: tv.bulletHaloRoom(anchor, ink: ring.ink))
            let haloLeft = min(ring.rect.minX, ring.ink.midX - halo / 2)
            XCTAssertLessThanOrEqual(ink.maxX, haloLeft - 4, "\(item): clear of the bullet's halo")
            XCTAssertGreaterThanOrEqual(ink.maxX, haloLeft - 7, "\(item): right beside it")
            // Within half a device pixel: it sits on the pixel grid, not on whole points.
            let pixel = 1 / (tv.window?.backingScaleFactor ?? 2)
            XCTAssertEqual(chevron.midY, ring.rect.midY, accuracy: pixel / 2 + 0.01, "\(item): level with the bullet")
            XCTAssertEqual((chevron.minY / pixel).rounded() * pixel, chevron.minY, accuracy: 0.001, "\(item): on the pixel grid")
        }
        let heading = lineStart("# Head", e)
        tv.setFoldHover(heading)
        XCTAssertEqual(tv.outlining.chevron.frame.midX, tv.textContainerOrigin.x - 20, accuracy: 0.51, "a heading's sits in the margin")
    }

    func testAClickOnAFoldedLineNeverTicksABoxItHides() {
        let page = "## A\n- [ ] hidden\n## B\ntext\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        fold("## A", e)
        // The hidden box's rect lies over the folded line.
        let box = e.tv.checkboxRect(forCharacterAt: at("hidden", e) - 3)
        let w = e.tv.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        let t = ProcessInfo.processInfo.systemUptime
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: w, modifierFlags: [], timestamp: t + 0.01, windowNumber: e.window.windowNumber,
                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: w, modifierFlags: [], timestamp: t, windowNumber: e.window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        NSApp.postEvent(up, atStart: false)
        e.event { e.tv.mouseDown(with: down) }
        settle(e)
        XCTAssertEqual(e.text, page, "the hidden task stays as it was")
        XCTAssertEqual(hidden("## A", e), "- [ ] hidden\n")
    }

    func testTheChevronNeverStaysBehindWhenTheColumnMoves() {
        let e = RegressionEditor("intro\n- item\n    - child\n## H\nbody\n")
        defer { e.close() }
        guard let scroll = e.tv.enclosingScrollView else { return XCTFail("no scroll view") }
        for anchor in [lineStart("- item", e), lineStart("## H", e)] {
            e.tv.setFoldHover(anchor)
            XCTAssertTrue(e.tv.outlining.chevron.isShown)
            let width = scroll.frame.width
            scroll.setFrameSize(NSSize(width: width + 300, height: scroll.frame.height))
            e.spin(0.05)
            // Gone, or (back under the pointer) beside its line in the new column.
            let chevron = e.tv.outlining.chevron
            if chevron.isShown, let shown = e.tv.outlining.hoverAnchor, let mid = e.tv.lineMidY(shown) {
                XCTAssertEqual(chevron.frame, e.tv.foldChevronFrame(shown, lineMid: mid))
            }
            scroll.setFrameSize(NSSize(width: width, height: scroll.frame.height))
            e.spin(0.05)
        }
    }

    func testTheChevronTurnsWhenItsLineFoldsFromTheKeyboard() {
        let e = RegressionEditor("## A\none\n## B\n")
        defer { e.close() }
        e.tv.setFoldHover(0)
        XCTAssertFalse(e.tv.outlining.chevron.isFolded)
        e.caret(2)
        XCTAssertTrue(e.tv.foldAtCaret())
        settle(e)
        XCTAssertTrue(e.tv.outlining.chevron.isFolded, "turned to say folded")
        XCTAssertTrue(e.tv.unfoldAtCaret())
        settle(e)
        XCTAssertFalse(e.tv.outlining.chevron.isFolded)
    }

    func testTheChevronStaysOverItsLineWhileItFoldsAndOthersHide() {
        Motion.overrideReduced = false
        let e = RegressionEditor("## A\none\ntwo\n## B\nthree\n")
        defer { e.close() }
        let tv = e.tv
        tv.setFoldHover(0)
        tv.toggleFold(0)
        guard let motion = tv.outlining.motion else { return XCTFail("the drawer animation runs") }
        XCTAssertTrue(tv.outlining.chevron.isShown, "the folding line's chevron stays")
        let views = tv.subviews
        XCTAssertGreaterThan(views.firstIndex(of: tv.outlining.chevron) ?? -1, views.firstIndex(of: motion) ?? Int.max, "over the motion")
        // The pointer moving meanwhile leaves it be.
        tv.updateFoldHover(at: NSPoint(x: tv.textContainerOrigin.x + 10, y: 2000))
        XCTAssertTrue(tv.outlining.chevron.isShown)
        XCTAssertEqual(tv.outlining.hoverAnchor, 0)
        tv.finishOutlineMotion()
        // Folding another line hides it (its line would slide away from it).
        let b = lineStart("## B", e)
        tv.unfold(0, animated: false)
        settle(e)
        tv.setFoldHover(b)
        tv.toggleFold(0)
        XCTAssertNotNil(tv.outlining.motion)
        XCTAssertFalse(tv.outlining.chevron.isShown)
        tv.finishOutlineMotion()
    }

    // MARK: Fuzz

    func testEditsAroundFoldsKeepTheLayoutWhole() {
        let page = "# T\n\nintro\n\n## A\none\n- a\n    - b\n        - c\n    - d\n- e\n\n## B\ntwo\n1. x\n    1. y\n2. z\n"
        let e = RegressionEditor(page)
        defer { e.close() }
        // As in the app: an edit made after the key (a renumbering, a fold opening) gets a group of its own.
        e.undo.groupsByEvent = true
        var rng = SystemRandomNumberGenerator()
        let commands: [Selector] = [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                                    #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.deleteBackward(_:)),
                                    #selector(NSResponder.deleteForward(_:))]
        for round in 0..<120 {
            let ns = e.text as NSString
            if round % 7 == 0 {
                // Fold or unfold something.
                let map = BlockMap(ns)
                let anchors = map.sections.map(\.heading.location) + map.items.map(\.line.location)
                if let a = anchors.randomElement(using: &rng) { e.tv.toggleFold(a, animated: false) }
            }
            e.caret(Int.random(in: 0...ns.length, using: &rng))
            if Bool.random(using: &rng) { e.type(["x", "## ", "- ", "  "].randomElement(using: &rng)!) }
            else { e.command(commands.randomElement(using: &rng)!) }
            if round % 11 == 0 { e.undo.undo() }
            settle(e)
            let length = (e.text as NSString).length
            if let lm = e.tv.layoutManager, let count = glyphTreeCharacterCount(lm) {
                XCTAssertEqual(count, length, "round \(round): \(e.text.debugDescription)")
            }
            for (anchor, h) in e.tv.outlining.hidden {
                XCTAssertLessThanOrEqual(NSMaxRange(h), length, "round \(round)")
                XCTAssertEqual(NSMaxRange((e.text as NSString).lineRange(for: NSRange(location: anchor, length: 0))), h.location, "round \(round): a fold hides from the line after its own")
            }
            if e.sel.length == 0 { caretShows(e) }
        }
        e.tv.layoutManager?.ensureLayout(for: e.tv.textContainer!)
    }

    // MARK: The drawer

    /// A page in a window, its motion held and stepped by hand, and the window's pixels as they show.
    @MainActor
    private final class Drawer {
        let window: NSWindow
        let controller = EditorController()
        var tv: TypeTextView { controller.textView! }
        private var held: (root: CALayer, start: CFTimeInterval)?

        init(_ page: String) {
            var config = EditorConfig(
                fontChoice: .sans, customFontFamily: "Charter", fontSize: 16, lineHeight: 1.5, paragraphSpacing: true,
                textWidth: .medium, direction: .natural, caretColor: .accent, hideCaret: true, selectionColor: .system,
                selectionCustomHex: "#FF9F0A59", focusMode: false, focusOpacity: 0.25, typewriterScrolling: false,
                smartQuotes: false, smartDashes: false, smartEllipses: false, smartArrows: false, autoCapitalize: false,
                continueLists: true, typingSounds: false, commentTint: .green, smoothTyping: false)
            config.bodyWeight = .regular
            let host = NSHostingView(rootView: EditorTextView(text: .constant(page), config: config, controller: controller, baseURL: nil)
                .frame(width: 760, height: 700).background(Color(nsColor: config.theme.nsColor)))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.layoutIfNeeded()
            for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }

        func close() { window.close() }

        func line(_ s: String) -> Int {
            let ns = tv.string as NSString
            return ns.lineRange(for: NSRange(location: ns.range(of: s).location, length: 0)).location
        }

        func scroll(to y: CGFloat) {
            guard let scroll = tv.enclosingScrollView else { return }
            scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        /// Holds the motion that just started at its first frame.
        func hold() {
            guard let root = tv.outlining.motion?.layer else { held = nil; return }
            let start = root.convertTime(CACurrentMediaTime(), from: nil)
            root.speed = 0
            root.timeOffset = start
            held = (root, start)
            CATransaction.flush()
        }

        /// Moves the held motion to `t` seconds in.
        func step(to t: CFTimeInterval) {
            guard let held else { return }
            held.root.timeOffset = held.start + t
            CATransaction.flush()
        }

        /// What shows: the text on the page colour, with the motion's layers as they are now.
        func shot() -> [UInt8] {
            let vis = tv.visibleRect
            let rep = tv.bitmapImageRepForCachingDisplay(in: vis)!
            tv.outlining.motion?.isHidden = true
            tv.cacheDisplay(in: vis, to: rep)
            tv.outlining.motion?.isHidden = false
            let image = rep.cgImage!
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let ctx = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            var page = tv.palette.page.cgColor
            tv.effectiveAppearance.performAsCurrentDrawingAppearance { page = tv.palette.page.cgColor }
            ctx.setFillColor(page)
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if let motion = tv.outlining.motion, let root = motion.layer {
                ctx.scaleBy(x: CGFloat(image.width) / vis.width, y: CGFloat(image.height) / vis.height)
                ctx.translateBy(x: motion.frame.minX - vis.minX, y: vis.maxY - motion.frame.maxY)
                (root.presentation() ?? root).render(in: ctx)
            }
            return bytes
        }

        /// How many pixels of two shots differ.
        static func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
            guard a.count == b.count else { return -1 }
            var n = 0
            for o in stride(from: 0, to: a.count, by: 4)
            where abs(Int(a[o]) - Int(b[o])) > 8 || abs(Int(a[o + 1]) - Int(b[o + 1])) > 8 || abs(Int(a[o + 2]) - Int(b[o + 2])) > 8 { n += 1 }
            return n
        }
    }

    /// The drawer's first frame is the page as it was and its last the page as it settles, pixel for
    /// pixel, wherever the folding line falls between device pixels (here, scrolled by a fraction).
    func testTheDrawerStartsAndEndsExactlyOnThePage() {
        Motion.overrideReduced = false
        defer { Motion.overrideReduced = true }
        let d = Drawer("""
        - top bullet
            - second level
                - third level
        - another
        1. numbered
            1. child
        10. tenth
            - child
        - [ ] task open
            - [ ] sub task
        - [x] task done
            - [ ] sub task
        end paragraph
        # Heading one
        under one
        ## Heading two
        under two
        ### Heading three
        under three
        # End
        """)
        defer { d.close() }
        d.scroll(to: 37.25)
        for (closing, anchor) in [(true, d.line("# Heading one")), (false, d.line("# Heading one")), (true, d.line("## Heading two")),
                                  (false, d.line("## Heading two")), (true, d.line("- [ ] task open")), (false, d.line("- [ ] task open"))] {
            let before = d.shot()
            if closing { d.tv.fold(anchor, animated: true) } else { d.tv.unfold(anchor, animated: true) }
            XCTAssertNotNil(d.tv.outlining.motion, "the drawer runs")
            d.hold()
            XCTAssertEqual(Drawer.differing(d.shot(), before), 0, "closing \(closing): the first frame is the page as it was")
            d.step(to: 0.6)
            let last = d.shot()
            d.tv.finishOutlineMotion()
            XCTAssertEqual(Drawer.differing(last, d.shot()), 0, "closing \(closing): the last frame is the page as it settles")
        }
    }

    /// ⌥⌘← held down folds level after level, each press while the last drawer still slides: the
    /// next drawer takes over from what shows, with no snap, and the last settles on the page.
    func testHeldFoldKeysSlideOnWithoutASnap() {
        Motion.overrideReduced = false
        defer { Motion.overrideReduced = true }
        let d = Drawer("intro\n- a\n    - b\n        - c\n            - d\n                - e\n- after\nmore\n## H\nbody\n")
        defer { d.close() }
        d.tv.window?.makeFirstResponder(d.tv)
        d.tv.setSelectedRange(NSRange(location: (d.tv.string as NSString).range(of: "e\n").location, length: 0))
        var showing = d.shot()
        for press in 0..<4 {
            XCTAssertTrue(d.tv.foldAtCaret(), "press \(press) folds")
            d.hold()
            XCTAssertLessThanOrEqual(Drawer.differing(d.shot(), showing), 16, "press \(press): it goes on from what showed")
            XCTAssertEqual(d.tv.subviews.filter { $0 is OutlineMotionView }.count, 1, "one drawer at a time")
            d.step(to: 0.04)   // the next repeat comes in 40 ms
            showing = d.shot()
        }
        d.step(to: 0.6)
        let last = d.shot()
        d.tv.finishOutlineMotion()
        XCTAssertEqual(Drawer.differing(last, d.shot()), 0, "the last frame is the page as it settles")
        XCTAssertFalse(d.tv.isCollapsed(d.tv.selectedRange().location))
    }
}
