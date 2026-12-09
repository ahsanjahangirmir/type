import XCTest
@testable import TypeApp

/// Edits the outline makes itself (moving blocks, Tab on folded items) and their undo, inside a zoom
/// and around folds: the zoom keeps all it shows, undo shows what it changes, folds made since stay,
/// a fold hiding less than its section moves right, and notes under a zoomed item move.
@MainActor
final class OutlineEditTests: XCTestCase {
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

    /// An editor settled after it is made (an edit before SwiftUI's first update would be put back).
    private func editor(_ md: String) -> RegressionEditor {
        let e = RegressionEditor(md)
        e.spin(0.4)
        return e
    }

    private func zoom(_ e: RegressionEditor, into s: String) {
        XCTAssertTrue(e.tv.zoom(into: lineStart(s, e), animated: false), "zooms into \(s)")
        e.spin(0.4)
    }

    private func fold(_ e: RegressionEditor, _ s: String) {
        let anchor = lineStart(s, e)
        e.tv.fold(anchor, animated: false)
        settle(e)
        XCTAssertTrue(e.tv.isFolded(anchor), "\(s) folds")
    }

    private func isFolded(_ s: String, _ e: RegressionEditor) -> Bool { e.tv.isFolded(lineStart(s, e)) }

    /// What the fold on the line holding `s` hides, or nil when that line isn't folded.
    private func hidden(_ s: String, _ e: RegressionEditor) -> String? {
        let anchor = lineStart(s, e)
        guard e.tv.isFolded(anchor), let h = e.tv.foldedRange(at: anchor) else { return nil }
        return (e.text as NSString).substring(with: h)
    }

    private func shown(_ s: String, _ e: RegressionEditor) -> Bool { !e.tv.isCollapsed(at(s, e)) }

    /// What the zoom shows, as text.
    private func zoomed(_ e: RegressionEditor) -> String? {
        e.tv.zoomedRange.map { (e.text as NSString).substring(with: $0) }
    }

    /// Lets the editor catch up with the last edit (see FoldingTests).
    private func settle(_ e: RegressionEditor) {
        e.tv.finishOutlineMotion()
        let deadline = Date().addingTimeInterval(2)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        while e.tv.outlining.refreshScheduled && Date() < deadline
        RunLoop.main.run(mode: .default, before: Date())
    }

    @discardableResult
    private func move(_ e: RegressionEditor, _ direction: BlockMover.Direction) -> Bool {
        var moved = false
        e.event { moved = e.tv.moveBlocks(direction) }
        if !moved {
            // A press that moves nothing registers nothing (with real events, no undo step is made); the group
            // made for it here would be an empty undo step, so it goes.
            let text = e.text
            e.undo.undo()
            XCTAssertEqual(e.text, text, "the press left nothing to undo")
        }
        settle(e)
        return moved
    }

    private func undo(_ e: RegressionEditor) { e.undo.undo(); settle(e) }
    private func redo(_ e: RegressionEditor) { e.undo.redo(); settle(e) }

    // MARK: The zoom through the outline's own edits

    /// Tab on a folded item in a zoomed item adds to the zoom's length: the zoom keeps its last lines,
    /// through undo and redo.
    func testTabOnAFoldedItemInAZoomedItemKeepsAllOfTheZoom() {
        let md = "- Parent\n    - a\n    - b\n        - b1\n    - c\n- Other\n"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "- Parent")
        fold(e, "    - b")
        e.caret(lineEnd("    - b", e))
        e.command(#selector(NSResponder.insertTab(_:)))
        settle(e)
        let tabbed = "- Parent\n    - a\n        - b\n            - b1\n    - c\n- Other\n"
        XCTAssertEqual(e.text, tabbed)
        XCTAssertEqual(zoomed(e), "- Parent\n    - a\n        - b\n            - b1\n    - c\n", "the zoom still ends after its last line")
        XCTAssertTrue(shown("    - c", e))
        XCTAssertFalse(shown("- Other", e))
        XCTAssertEqual(hidden("        - b", e), "            - b1\n", "and b stays folded")
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(zoomed(e), "- Parent\n    - a\n    - b\n        - b1\n    - c\n")
        XCTAssertTrue(shown("    - c", e))
        redo(e)
        XCTAssertEqual(e.text, tabbed)
        XCTAssertEqual(zoomed(e), "- Parent\n    - a\n        - b\n            - b1\n    - c\n")
        XCTAssertTrue(shown("    - c", e))
    }

    /// A move that adds a blank line in a zoomed section (the page ends with no newline) keeps the whole
    /// zoom: its last line shows, typing at the end of the page stays there, and undo and redo agree.
    func testAMoveThatAddsABlankLineInAZoomKeepsAllOfTheZoom() {
        let md = "# T\n\nintro\n\n## A\nText\n### Sub\nMore"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "## A")
        e.caret(at("Text", e) + 2)
        XCTAssertTrue(move(e, .down))
        let moved = "# T\n\nintro\n\n## A\n### Sub\nText\n\nMore"
        XCTAssertEqual(e.text, moved, "a blank line keeps Text from joining More")
        XCTAssertEqual(zoomed(e), "## A\n### Sub\nText\n\nMore", "the zoom runs to the end of the page")
        XCTAssertTrue(shown("More", e))
        e.caret((e.text as NSString).length)
        e.type("x")
        XCTAssertEqual(e.text, moved + "x", "typed at the end of the page")
        XCTAssertEqual(e.sel, NSRange(location: (e.text as NSString).length, length: 0))
        undo(e)
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(zoomed(e), "## A\nText\n### Sub\nMore")
        redo(e)
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(zoomed(e), "## A\n### Sub\nText\n\nMore", "redo keeps the whole zoom too")
        XCTAssertTrue(shown("More", e))
    }

    /// Undoing (or redoing) a move made outside the zoom zooms out, as undoing typing there does, so the
    /// change shows. One made inside the zoom is undone in it.
    func testUndoingAMoveMadeOutsideTheZoomZoomsOut() {
        let md = "one\n\ntwo\n\n## Z\n\nzed\n\nzap\n"
        let e = editor(md)
        defer { e.close() }
        e.caret(1)
        XCTAssertTrue(move(e, .down))
        let moved = "two\n\none\n\n## Z\n\nzed\n\nzap\n"
        XCTAssertEqual(e.text, moved)
        zoom(e, into: "## Z")
        XCTAssertFalse(shown("one", e))
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertNil(e.tv.zoomedRange, "zoomed out")
        XCTAssertTrue(shown("one", e))
        XCTAssertTrue(shown("two", e))
        XCTAssertEqual(e.sel, NSRange(location: 1, length: 0), "the caret is back on the moved line")
        zoom(e, into: "## Z")
        redo(e)
        XCTAssertEqual(e.text, moved)
        XCTAssertNil(e.tv.zoomedRange, "redo zooms out too")
        XCTAssertTrue(shown("one", e))

        // Inside the zoom: it stays.
        zoom(e, into: "## Z")
        e.caret(at("zap", e))
        XCTAssertTrue(move(e, .up))
        XCTAssertEqual(e.text, "two\n\none\n\n## Z\n\nzap\n\nzed\n")
        undo(e)
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(zoomed(e), "## Z\n\nzed\n\nzap\n", "undone in the zoom")
    }

    // MARK: Folds through undo

    /// A fold made after a move stays through the move's undo and redo (it hides the same lines).
    func testUndoingAMoveKeepsAFoldMadeSince() {
        let md = "- P\n    - a\n        - a1\n    - new\n- Other\n"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "- P")
        e.caret(at("new", e))
        XCTAssertTrue(move(e, .up))
        let moved = "- P\n    - new\n    - a\n        - a1\n- Other\n"
        XCTAssertEqual(e.text, moved)
        fold(e, "    - a")
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(hidden("    - a", e), "        - a1\n", "the fold made since stays")
        XCTAssertFalse(shown("a1", e))
        XCTAssertEqual(zoomed(e), "- P\n    - a\n        - a1\n    - new\n")
        redo(e)
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(hidden("    - a", e), "        - a1\n", "and through redo")
        XCTAssertFalse(shown("a1", e))

        // On the page, a section folded since.
        let page = "one\n\ntwo\n\n## A\ntext\n"
        let f = editor(page)
        defer { f.close() }
        f.caret(at("two", f))
        XCTAssertTrue(move(f, .up))
        fold(f, "## A")
        undo(f)
        XCTAssertEqual(f.text, page)
        XCTAssertEqual(hidden("## A", f), "text\n")
        redo(f)
        XCTAssertEqual(hidden("## A", f), "text\n")
    }

    /// A fold made since that hides what the undo rearranges opens, so the change shows; redo folds it
    /// again. A fold the move opened is folded again by undo, and opened again by redo.
    func testUndoShowsWhatItChangesUnderAFoldAndRedoFoldsItAgain() {
        let md = "## S\n\none\n\ntwo\n\n## T\n\nt\n"
        let e = editor(md)
        defer { e.close() }
        e.caret(at("two", e))
        XCTAssertTrue(move(e, .up))
        let moved = "## S\n\ntwo\n\none\n\n## T\n\nt\n"
        XCTAssertEqual(e.text, moved)
        fold(e, "## S")
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertFalse(isFolded("## S", e), "what the undo changed shows")
        XCTAssertTrue(shown("one", e))
        XCTAssertTrue(shown("two", e))
        redo(e)
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(hidden("## S", e), "\ntwo\n\none\n", "redo folds it again")

        let page = "intro\n\n# A\n\nalpha\n"
        let f = editor(page)
        defer { f.close() }
        fold(f, "# A")
        f.caret(2)
        XCTAssertTrue(move(f, .down))
        XCTAssertEqual(f.text, "# A\n\nalpha\n\nintro\n")
        XCTAssertFalse(isFolded("# A", f), "the move opens the fold it lands in")
        undo(f)
        XCTAssertEqual(hidden("# A", f), "\nalpha\n", "undo folds it again")
        redo(f)
        XCTAssertFalse(isFolded("# A", f), "redo opens it again")
        XCTAssertTrue(shown("intro", f))
    }

    /// Should the text an outline edit wrote have changed since without undo knowing, its undo still
    /// takes it back (as plain text), never doing nothing while saying it can undo; redo then works.
    func testUndoOfAnOutlineEditChangedUnseenStillPutsItBack() {
        let md = "- a\n- b\n    - x\n- c\n"
        let tabbed = "- a\n    - b\n        - x\n- c\n"
        let e = editor(md)
        defer { e.close() }
        fold(e, "- b")
        e.caret(lineEnd("- b", e))
        e.command(#selector(NSResponder.insertTab(_:)))
        settle(e)
        XCTAssertEqual(e.text, tabbed)
        e.undo.disableUndoRegistration()
        e.tv.insertText("B", replacementRange: NSRange(location: at("b\n", e), length: 1))
        e.undo.enableUndoRegistration()
        settle(e)
        XCTAssertEqual(e.text, "- a\n    - B\n        - x\n- c\n")
        XCTAssertTrue(e.undo.canUndo)
        undo(e)
        XCTAssertEqual(e.text, md, "undo puts back what the Tab replaced")
        XCTAssertTrue(e.undo.canRedo)
        redo(e)
        XCTAssertEqual(e.text, "- a\n    - B\n        - x\n- c\n", "and redo brings back the text as it was")
        undo(e)
        XCTAssertEqual(e.text, md, "back and forth")
    }

    /// The review: should the text have changed length since without undo knowing, undo refuses rather
    /// than write the old text over a span that may have shifted, cutting or repeating some of it.
    func testUndoOfAnOutlineEditAfterAnUnseenInsertLeavesTheTextWhole() {
        let md = "- a\n- b\n    - x\n- c\n"
        let e = editor(md)
        defer { e.close() }
        fold(e, "- b")
        e.caret(lineEnd("- b", e))
        e.command(#selector(NSResponder.insertTab(_:)))
        settle(e)
        XCTAssertEqual(e.text, "- a\n    - b\n        - x\n- c\n")
        e.undo.disableUndoRegistration()
        e.tv.insertText("XY", replacementRange: NSRange(location: at("b\n", e), length: 0))
        e.undo.enableUndoRegistration()
        settle(e)
        let edited = "- a\n    - XYb\n        - x\n- c\n"
        XCTAssertEqual(e.text, edited)
        undo(e)
        XCTAssertEqual(e.text, edited, "nothing cut or repeated")
    }

    // MARK: A fold hiding less than its section

    /// The report: a section folded, then a line written below its fold. The folded heading and what it
    /// hides are one block to what passes them; the line that shows below is its own. The heading itself
    /// moves its whole section. (It moved as what it hides before, passing "hi"; the user chose sections, so
    /// "hi" stays in A's section rather than being left behind under "one".)
    func testAFoldHidingLessThanItsSectionMovesAsWhatItHides() {
        let md = "one\n\n## A\ntext\nhi\n## B\nbee\n"
        let hiddenText = NSRange(location: 10, length: 5)
        let ns = md as NSString
        for (at, direction, moved) in [("## A", BlockMover.Direction.down, "one\n\n## B\nbee\n## A\ntext\nhi\n"),
                                       ("hi", .up, "one\n\nhi\n## A\ntext\n## B\nbee\n")] {
            let m = BlockMover.move(in: md, selection: NSRange(location: ns.range(of: at).location, length: 0), direction: direction,
                                    folded: [5], hidden: [5: hiddenText])
            XCTAssertEqual(m.map { ns.replacingCharacters(in: $0.range, with: $0.text) }, moved, "\(at) \(direction)")
        }
        // And what shows below a fold moves about there, leaving the fold closed.
        let below = "## A\ntext\n\nx\n\ny\n\n## B\n"
        let y = BlockMover.move(in: below, selection: NSRange(location: (below as NSString).range(of: "y").location, length: 0),
                                direction: .up, folded: [0], hidden: [0: NSRange(location: 5, length: 5)])
        XCTAssertEqual(y.map { (below as NSString).replacingCharacters(in: $0.range, with: $0.text) }, "## A\ntext\n\ny\n\nx\n\n## B\n")
    }

    func testAFoldHidingLessThanItsSectionMovesRightInTheEditor() {
        let e = editor("one\n\n## A\ntext\n\n## B\nbee\n")
        defer { e.close() }
        fold(e, "## A")
        e.caret(at("\n\n## B", e) + 1)
        e.type("hi")
        settle(e)
        let typed = "one\n\n## A\ntext\nhi\n## B\nbee\n"
        XCTAssertEqual(e.text, typed)
        XCTAssertEqual(hidden("## A", e), "text\n")
        // The folded heading carries its section, "hi" too, past B. (It passed "hi" alone before the user chose sections.)
        e.caret(lineStart("## A", e))
        XCTAssertTrue(move(e, .down))
        XCTAssertEqual(e.text, "one\n\n## B\nbee\n## A\ntext\nhi\n", "the folded heading carries its section past B")
        XCTAssertEqual(hidden("## A", e), "text\n", "it stays folded, hiding what it hid")
        XCTAssertTrue(shown("hi", e))
        undo(e)
        XCTAssertEqual(e.text, typed)
        XCTAssertEqual(hidden("## A", e), "text\n")
        let moved = "one\n\nhi\n## A\ntext\n## B\nbee\n"
        e.caret(at("hi", e) + 1)
        XCTAssertTrue(move(e, .up), "the line below the fold moves")
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(e.sel, NSRange(location: at("hi", e) + 1, length: 0))
        XCTAssertEqual(hidden("## A", e), "text\n")

        // Lines that show below a fold move about there and leave it folded.
        let f = editor("## A\ntext\n\nx\n\ny\n\n## B\n")
        defer { f.close() }
        f.tv.restoreOutline(OutlineViewState(folds: [0], hidden: [0: NSRange(location: 5, length: 5)]))
        settle(f)
        XCTAssertEqual(hidden("## A", f), "text\n")
        f.caret(at("y", f))
        XCTAssertTrue(move(f, .up))
        XCTAssertEqual(f.text, "## A\ntext\n\ny\n\nx\n\n## B\n")
        XCTAssertEqual(hidden("## A", f), "text\n")
        XCTAssertFalse(f.tv.isCollapsed(at("\nx\n", f) + 1), "x (not the x in the hidden text) shows")
        XCTAssertTrue(shown("y", f))
    }

    // MARK: Notes under a zoomed item

    /// The report: plain lines written under a zoomed item move as blocks, and an item moves past one.
    func testNotesUnderAZoomedItemMove() {
        let md = "- Parent\n    First note\n\n    Second note\n- Other\n"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "- Parent")
        e.caret(at("First note", e) + 3)
        XCTAssertTrue(move(e, .down))
        let moved = "- Parent\n    Second note\n\n    First note\n- Other\n"
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(e.sel, NSRange(location: at("First note", e) + 3, length: 0), "the caret moves with its line")
        XCTAssertEqual(zoomed(e), "- Parent\n    Second note\n\n    First note\n")
        XCTAssertFalse(shown("- Other", e))
        XCTAssertFalse(move(e, .down), "the last line under the item nudges, never out of it")
        XCTAssertEqual(e.text, moved)
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(zoomed(e), "- Parent\n    First note\n\n    Second note\n")
        // The caret at the start of a note's text (after the indentation the zoom hides) stays there.
        e.caret(at("Second note", e))
        XCTAssertTrue(move(e, .up))
        XCTAssertEqual(e.text, moved)
        XCTAssertEqual(e.sel, NSRange(location: at("Second note", e), length: 0))
        // The title stays: nothing moves from it.
        e.caret(at("Parent", e))
        XCTAssertFalse(move(e, .down))
        XCTAssertEqual(e.text, moved)

        let items = "- Parent\n    - child\n        - grandchild\n\n    A note\n- Other\n"
        let f = editor(items)
        defer { f.close() }
        zoom(f, into: "- Parent")
        f.caret(at("child", f))
        XCTAssertTrue(move(f, .down), "an item passes a note beside it, its children along")
        XCTAssertEqual(f.text, "- Parent\n    A note\n\n    - child\n        - grandchild\n- Other\n")
        XCTAssertTrue(move(f, .up))
        XCTAssertEqual(f.text, items)
    }

    /// A folded item under the zoomed item moves among its siblings with what it hides, and stays folded;
    /// the last one nudges, never out of the zoom.
    func testAFoldedItemUnderAZoomedItemMovesFolded() {
        let md = "- Parent\n    - a\n    - b\n        - b1\n    - c\n- Other\n"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "- Parent")
        fold(e, "- b")
        e.caret(at("- b", e) + 2)
        XCTAssertTrue(move(e, .up))
        XCTAssertEqual(e.text, "- Parent\n    - b\n        - b1\n    - a\n    - c\n- Other\n")
        XCTAssertEqual(e.sel, NSRange(location: at("- b", e) + 2, length: 0))
        XCTAssertEqual(hidden("- b", e), "        - b1\n")
        XCTAssertEqual(zoomed(e), "- Parent\n    - b\n        - b1\n    - a\n    - c\n")
        XCTAssertTrue(move(e, .down))
        XCTAssertTrue(move(e, .down))
        let last = "- Parent\n    - a\n    - c\n    - b\n        - b1\n- Other\n"
        XCTAssertEqual(e.text, last)
        XCTAssertEqual(hidden("- b", e), "        - b1\n")
        XCTAssertFalse(move(e, .down))
        XCTAssertEqual(e.text, last)
        XCTAssertEqual(zoomed(e), "- Parent\n    - a\n    - c\n    - b\n        - b1\n")
        XCTAssertFalse(shown("- Other", e))
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(hidden("- b", e), "        - b1\n")
        XCTAssertEqual(zoomed(e), "- Parent\n    - a\n    - b\n        - b1\n    - c\n")
    }

    /// The lines under an item read as a page: tabs, two-space nesting and a tab past the item's
    /// indentation each keep their indentation through a move.
    func testNestedLinesKeepTheirIndentation() {
        func moved(_ md: String, item: String, columns: Int, caret: String, _ direction: BlockMover.Direction) -> String? {
            let ns = md as NSString
            let title = ns.lineRange(for: NSRange(location: ns.range(of: item).location, length: 0))
            let map = BlockMap(ns)
            guard let i = map.itemIndex(at: title.location) else { return nil }
            let lines = NSRange(location: NSMaxRange(title), length: NSMaxRange(map.items[i].range) - NSMaxRange(title))
            let nested = BlockMover.Nested(ns, lines: lines, columns: columns)
            guard let m = nested.move(selection: NSRange(location: ns.range(of: caret).location, length: 0), direction: direction) else { return nil }
            return ns.replacingCharacters(in: m.range, with: m.text)
        }
        XCTAssertEqual(moved("- P\n\t- a\n\t- b\n\tnote\n- Q\n", item: "- P", columns: 4, caret: "a", .down), "- P\n\t- b\n\t- a\n\tnote\n- Q\n")
        XCTAssertEqual(moved("- P\n\t- a\n\n\tnote\n- Q\n", item: "- P", columns: 4, caret: "note", .up), "- P\n\tnote\n\n\t- a\n- Q\n")
        XCTAssertEqual(moved("- P\n  - a\n\tdeep\n  - b\n", item: "- P", columns: 2, caret: "b", .up), "- P\n  - b\n  - a\n\tdeep\n")
        XCTAssertEqual(moved("- P\n    one\n    two\n\n    three", item: "- P", columns: 4, caret: "three", .up),
                       "- P\n    three\n\n    one\n    two", "the page's last line, with no newline")
        XCTAssertNil(moved("- P\n    - a\n    - b\n- Q\n", item: "- P", columns: 4, caret: "b", .down), "the last item stays in its list")
    }

    // MARK: The heading rail

    /// Headings a fold hides have no place on the page: the rail leaves them out until the fold opens.
    func testTheRailLeavesOutHeadingsAFoldHides() {
        let md = "# Top\n\nintro\n\n## A\n\ntext\n\n### Inner\n\nmore\n\n## B\n\nbee\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let rail = e.controller.rail
        let deadline = Date().addingTimeInterval(3)
        while rail.headings.count < 4 && Date() < deadline { e.spin(0.05) }
        XCTAssertEqual(rail.headings.map(\.title), ["Top", "A", "Inner", "B"])
        let a = (md as NSString).range(of: "## A").location
        e.tv.fold(a, animated: false)
        e.spin(0.1)
        XCTAssertEqual(rail.headings.map(\.title), ["Top", "A", "B"], "Inner is folded away")
        XCTAssertFalse(rail.headings.map(\.location).contains { e.tv.isCollapsed($0) })
        e.tv.unfold(a, animated: false)
        e.spin(0.1)
        XCTAssertEqual(rail.headings.map(\.title), ["Top", "A", "Inner", "B"])
    }
}

// MARK: - Sections moving whole

extension OutlineEditTests {
    /// The user's decision in the editor: a heading carries its section; folds inside it (a subsection, a list
    /// item) go along closed, hiding exactly what they hid; undo and redo are one step each.
    func testASectionMovesWithItsFoldsAsOneStep() {
        let md = "# A\n\nalpha\n\n- item\n    - child\n\n## A1\n\nsub text\n\n# B\n\nbeta\n"
        let e = editor(md)
        defer { e.close() }
        fold(e, "- item")
        fold(e, "## A1")
        let folds = e.tv.outlining.folds
        let ranges = folds.reduce(into: [Int: NSRange]()) { $0[$1] = e.tv.foldedRange(at: $1) }
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(hidden("- item", e), "    - child\n")
        XCTAssertEqual(hidden("## A1", e), "\nsub text\n")
        e.caret(at("# B", e))
        let caret = e.sel.location - at("# B", e)
        XCTAssertTrue(move(e, .up))
        let swapped = "# B\n\nbeta\n\n# A\n\nalpha\n\n- item\n    - child\n\n## A1\n\nsub text\n"
        XCTAssertEqual(e.text, swapped)
        XCTAssertEqual(e.sel, NSRange(location: caret, length: 0), "the caret stays where it was on the heading")
        // Every line of A moved down by B's length ("# B\n\nbeta\n\n"): so does each fold, hiding the same lines.
        let shift = 11
        XCTAssertEqual(e.tv.outlining.folds, Set(folds.map { $0 + shift }), "both folds stay closed")
        for (anchor, r) in ranges {
            XCTAssertEqual(e.tv.foldedRange(at: anchor + shift), NSRange(location: r.location + shift, length: r.length),
                           "the fold at \(anchor) hides exactly what it hid")
        }
        XCTAssertTrue(shown("beta", e))
        XCTAssertTrue(shown("alpha", e))
        undo(e)
        XCTAssertEqual(e.text, md, "one undo puts it all back")
        XCTAssertEqual(e.tv.outlining.folds, folds)
        for (anchor, r) in ranges { XCTAssertEqual(e.tv.foldedRange(at: anchor), r) }
        redo(e)
        XCTAssertEqual(e.text, swapped, "one redo moves it all again")
        XCTAssertEqual(hidden("- item", e), "    - child\n")
        XCTAssertEqual(hidden("## A1", e), "\nsub text\n")
    }

    /// Zoomed into a section, its subsections trade places and the zoom keeps all of the section (the
    /// breadcrumbs stay); one moved with the section's own text would take the section out of it: it nudges.
    func testInAZoomedSectionSubsectionsMoveAndTheZoomStaysWhole() {
        let md = "intro\n\n# A\n\nalpha\n\n## A1\n\none\n\n## A2\n\ntwo\n\n# B\n\nbeta\n"
        let e = editor(md)
        defer { e.close() }
        zoom(e, into: "# A")
        let section = zoomed(e)!
        XCTAssertTrue(section.hasPrefix("# A\n") && section.contains("two"))
        let trail = e.controller.zoomTrail
        e.caret(at("## A2", e))
        XCTAssertTrue(move(e, .up))
        let swapped = "intro\n\n# A\n\nalpha\n\n## A2\n\ntwo\n\n## A1\n\none\n\n# B\n\nbeta\n"
        XCTAssertEqual(e.text, swapped)
        XCTAssertEqual(zoomed(e), (swapped as NSString).substring(with: NSRange(location: 7, length: (section as NSString).length)),
                       "the zoom holds all of A still")
        XCTAssertEqual(e.controller.zoomTrail, trail, "the breadcrumbs stay")
        // First under A, a subsection would cross into the section before A (the user's rule since 8b6f80c): A is
        // the zoom (and the first section on the page), so it nudges.
        XCTAssertFalse(move(e, .up), "A2 is first under A's text now: crossing would leave the zoom, so it nudges")
        e.tv.setSelectedRange(NSRange(location: at("alpha", e), length: at("## A2", e) + 5 - at("alpha", e)))
        XCTAssertFalse(move(e, .down), "A's own text with a subsection would take A along: it nudges")
        XCTAssertEqual(e.text, swapped)
        XCTAssertNotNil(e.tv.zoomedRange)
        e.caret(at("## A2", e))
        undo(e)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(zoomed(e), section)
    }

    /// The outline card, the heading rail and the current heading have a moved section's headings where they
    /// went at once, not only when the page is read again a moment later.
    func testTheOutlineFollowsAMovedSectionAtOnce() {
        let md = "# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n"
        let e = editor(md)
        defer { e.close() }
        let rail = e.controller.rail
        let deadline = Date().addingTimeInterval(3)
        while rail.headings.count < 3 && Date() < deadline { e.spin(0.05) }
        XCTAssertEqual(e.controller.outline.map(\.title), ["A", "A1", "B"])
        // A paragraph passing a heading moves that heading's line: the outline has it there at once.
        e.caret(at("beta", e))
        var stepped = false
        e.event { stepped = e.tv.moveBlocks(.up) }
        e.tv.finishOutlineMotion()
        XCTAssertTrue(stepped)
        XCTAssertEqual(e.text, "# A\n\nalpha\n\n## A1\n\ndeep\n\nbeta\n\n# B\n")
        XCTAssertEqual(e.controller.outline.map(\.location), [0, 12, 31], "B's line is where it went")
        XCTAssertEqual(rail.headings.map(\.location), [0, 12, 31])
        undo(e)
        e.spin(0.4)
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(e.controller.outline.map(\.location), [0, 12, 25])
        // A section carries its subheadings along.
        e.caret(at("# B", e))
        e.controller.updateCurrentHeading()
        XCTAssertEqual(e.controller.currentHeading?.title, "B")
        var moved = false
        e.event { moved = e.tv.moveBlocks(.up) }
        e.tv.finishOutlineMotion()
        XCTAssertTrue(moved)
        XCTAssertEqual(e.controller.outline.map(\.title), ["B", "A", "A1"], "the outline has them where they went")
        XCTAssertEqual(e.controller.outline.map(\.location), [0, 11, 23])
        XCTAssertEqual(rail.headings.map(\.title), ["B", "A", "A1"], "so does the rail")
        XCTAssertEqual(rail.headings.map(\.location), [0, 11, 23])
        XCTAssertEqual(e.controller.currentHeading?.title, "B", "the caret is under B still")
        settle(e)
        e.spin(0.4)
        XCTAssertEqual(e.controller.outline.map(\.location), [0, 11, 23], "reading the page again agrees")
        XCTAssertEqual(rail.headings.map(\.title), ["B", "A", "A1"])
    }
}
