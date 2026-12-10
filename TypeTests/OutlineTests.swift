import XCTest
import SwiftUI
@testable import TypeApp

/// The block map: sections, list items and the blocks a page is made of.
final class BlockMapTests: XCTestCase {
    private func text(_ map: BlockMap, _ r: NSRange) -> String { map.text.substring(with: r) }

    func testSectionsRunToTheNextHeadingOfTheSameOrHigherLevel() {
        let md = "# One\n\nintro\n\n## Two\n\nbody\n\n### Three\n\ndeep\n\n## Four\n\nlast\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.sections.map(\.level), [1, 2, 3, 2])
        XCTAssertEqual(text(map, map.sections[1].range), "## Two\n\nbody\n\n### Three\n\ndeep\n\n")
        XCTAssertEqual(text(map, map.sections[1].body), "\nbody\n\n### Three\n\ndeep\n", "the body leaves the blank lines at its end")
        XCTAssertEqual(text(map, map.sections[0].range), md, "a level-1 section runs to the end")
        XCTAssertEqual(text(map, map.sections[3].body), "\nlast\n")
        let three = map.sections[2]
        XCTAssertEqual(map.ancestors(of: three).map(\.level), [1, 2])
        XCTAssertEqual(map.section(containing: (md as NSString).range(of: "deep").location)?.level, 3)
    }

    func testHashLinesInsideCodeFencesAreNotHeadings() {
        let md = "# Real\n\n```sh\n# not a heading\n## nor this\n```\n\n## Also real\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.sections.count, 2)
        XCTAssertEqual(map.blocks.map(\.kind), [.heading(1), .code, .heading(2)])
        XCTAssertEqual(text(map, map.blocks[1].range), "```sh\n# not a heading\n## nor this\n```\n")
    }

    func testNestedListItemsOwnTheirChildren() {
        let md = "- a\n    - a1\n    - a2\n        - a2x\n- b\n\ntext\n"
        let map = BlockMap(md)
        XCTAssertEqual(map.items.count, 5)
        XCTAssertEqual(text(map, map.items[0].range), "- a\n    - a1\n    - a2\n        - a2x\n")
        XCTAssertEqual(text(map, map.items[0].children), "    - a1\n    - a2\n        - a2x\n")
        XCTAssertEqual(text(map, map.items[2].range), "    - a2\n        - a2x\n")
        XCTAssertEqual(map.items[3].parent, 2)
        XCTAssertEqual(map.items[1].parent, 0)
        XCTAssertNil(map.items[4].parent)
        XCTAssertEqual(map.siblings(of: 1), [1, 2])
        XCTAssertEqual(map.siblings(of: 0), [0, 4])
        XCTAssertEqual(map.items[1].children.length, 0)
        XCTAssertEqual(map.blocks.map(\.kind), [.listItem, .listItem, .paragraph])
    }

    func testEveryKindOfBlock() {
        let md = """
        Para one
        still para

        | a | b |
        | --- | --- |
        | 1 | 2 |

        ![pic](x.png)

        ---

        > quote
        > more

        <!-- note
        two lines -->

        ```mermaid
        graph TD
        A --> B
        ```

        <!-- board -->
        - Todo
            - card
        - Done

        last
        """
        let map = BlockMap(md)
        XCTAssertEqual(map.blocks.map(\.kind), [.paragraph, .table, .image, .divider, .quote, .comment, .code, .board, .paragraph])
        XCTAssertEqual(text(map, map.blocks[7].range), "<!-- board -->\n- Todo\n    - card\n- Done\n")
        XCTAssertEqual(text(map, map.blocks[6].range), "```mermaid\ngraph TD\nA --> B\n```\n")
        XCTAssertEqual(text(map, map.blocks[5].range), "<!-- note\ntwo lines -->\n")
        XCTAssertEqual(text(map, map.blocks[8].range), "last")
    }

    func testAFoldedSectionIsOneBlock() {
        let md = "# A\n\none\n\ntwo\n\n# B\n\nthree\n"
        let map = BlockMap(md)
        let blocks = map.blocks(folded: [0])
        XCTAssertEqual(blocks.map(\.kind), [.section, .heading(1), .paragraph])
        XCTAssertEqual(text(map, blocks[0].range), "# A\n\none\n\ntwo\n")
        XCTAssertEqual(map.foldRange(at: 0).map { text(map, $0) }, "\none\n\ntwo\n")
        XCTAssertNil(map.foldRange(at: (md as NSString).range(of: "one").location), "a paragraph doesn't fold")
    }
}

/// Moving blocks past their neighbours, as pure edits of the text.
final class BlockMoverTests: XCTestCase {
    /// Applies a move to `md` with the caret (or selection) on `at`.
    private func moved(_ md: String, _ at: String, length: Int? = nil, _ direction: BlockMover.Direction, folded: Set<Int> = []) -> (String, BlockMover.Move)? {
        let r = (md as NSString).range(of: at)
        precondition(r.location != NSNotFound)
        let sel = NSRange(location: r.location, length: length ?? 0)
        guard let move = BlockMover.move(in: md, selection: sel, direction: direction, folded: folded) else { return nil }
        let out = (md as NSString).replacingCharacters(in: move.range, with: move.text)
        return (out, move)
    }

    func testParagraphsSwapAndKeepTheirSpacing() {
        let md = "one\n\ntwo\n\n\nthree\n"
        XCTAssertEqual(moved(md, "two", .up)?.0, "two\n\none\n\n\nthree\n")
        XCTAssertEqual(moved(md, "two", .down)?.0, "one\n\nthree\n\n\ntwo\n")
        // The caret stays on the moved text.
        let (out, move) = moved(md, "wo", .down)!
        XCTAssertEqual((out as NSString).substring(with: NSRange(location: move.selection.location, length: 2)), "wo")
    }

    func testTheLastLineWithoutANewlineMoves() {
        XCTAssertEqual(moved("one\n\ntwo", "two", .up)?.0, "two\n\none")
        XCTAssertEqual(moved("one\n\ntwo", "one", .down)?.0, "two\n\none")
    }

    func testNothingMovesAtTheEdges() {
        XCTAssertNil(moved("one\n\ntwo\n", "one", .up))
        XCTAssertNil(moved("one\n\ntwo\n", "two", .down))
        XCTAssertNil(moved("\n\none\n", "\n", .up), "nothing on a blank line")
    }

    func testTablesAndCodeMoveWhole() {
        let md = "intro\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```\n# code\n```\n"
        XCTAssertEqual(moved(md, "| 1", .up)?.0, "| a | b |\n| --- | --- |\n| 1 | 2 |\n\nintro\n\n```\n# code\n```\n")
        XCTAssertEqual(moved(md, "# code", .up)?.0, "intro\n\n```\n# code\n```\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n")
    }

    func testAFoldedSectionMovesWhole() {
        let md = "# A\n\nalpha\n\n# B\n\nbeta\n"
        let b = (md as NSString).range(of: "# B").location
        let swapped = "# B\n\nbeta\n\n# A\n\nalpha\n"
        // A heading moves its section, past the whole section of its level above (it passed the paragraph
        // "alpha" before, landing inside A, until the user chose sections: a heading means its section, folded or not).
        XCTAssertEqual(moved(md, "# B", .up, folded: [b])?.0, swapped)
        // Two folded sections trade places whole.
        let (out, move) = moved(md, "# B", .up, folded: [0, b])!
        XCTAssertEqual(out, swapped)
        XCTAssertEqual(move.map(b), 0, "the fold's anchor follows the section")
        // Unfolded, it moves its section too (it moved as a line of its own before; the user's decision changed that).
        XCTAssertEqual(moved(md, "# B", .up)?.0, swapped)
        XCTAssertEqual(moved(md, "# A", .down)?.0, swapped)
    }

    func testListItemsMoveWithTheirChildrenWithinTheirLevel() {
        let md = "- a\n    - a1\n    - a2\n- b\n    - b1\n\nafter\n"
        XCTAssertEqual(moved(md, "- b", .up)?.0, "- b\n    - b1\n- a\n    - a1\n    - a2\n\nafter\n")
        XCTAssertEqual(moved(md, "a2", .up)?.0, "- a\n    - a2\n    - a1\n- b\n    - b1\n\nafter\n")
        XCTAssertNil(moved(md, "a2", .down), "a nested item stays under its parent")
        XCTAssertNil(moved(md, "- b", .down), "an item stays inside its list")
        XCTAssertNil(moved(md, "- a", .up))
    }

    func testNumberedListsKeepCounting() {
        let md = "1. one\n2. two\n    1. inner\n    2. second\n3. three\n"
        XCTAssertEqual(moved(md, "three", .up)?.0, "1. one\n2. three\n3. two\n    1. inner\n    2. second\n")
        XCTAssertEqual(moved(md, "second", .up)?.0, "1. one\n2. two\n    1. second\n    2. inner\n3. three\n")
        let ten = (1...10).map { "\($0). item\($0)" }.joined(separator: "\n") + "\n"
        let (out, move) = moved(ten, "item10", .up)!
        XCTAssertTrue(out.hasSuffix("9. item10\n10. item9\n"), out)
        XCTAssertEqual((out as NSString).substring(with: NSRange(location: move.selection.location, length: 6)), "item10")
    }

    func testASelectionOfSeveralBlocksMovesTogether() {
        let md = "zero\n\none\n\ntwo\n\nthree\n"
        let start = (md as NSString).range(of: "one").location
        let end = NSMaxRange((md as NSString).range(of: "two"))
        let move = BlockMover.move(in: md, selection: NSRange(location: start, length: end - start), direction: .up)!
        let out = (md as NSString).replacingCharacters(in: move.range, with: move.text)
        XCTAssertEqual(out, "one\n\ntwo\n\nzero\n\nthree\n")
        XCTAssertEqual((out as NSString).substring(with: move.selection), "one\n\ntwo")
        // Several list items too.
        let list = "- a\n- b\n- c\n"
        let sel = NSRange(location: 4, length: 6) // "- b\n- c" touched
        let lm = BlockMover.move(in: list, selection: sel, direction: .up)!
        XCTAssertEqual((list as NSString).replacingCharacters(in: lm.range, with: lm.text), "- b\n- c\n- a\n")
    }

    func testMovesStayInsideALimit() {
        let md = "# A\n\nfirst\n\nsecond\n\n# B\n\nthird\n"
        let ns = md as NSString
        let limit = NSRange(location: NSMaxRange(ns.lineRange(for: NSRange(location: 0, length: 0))), length: ns.range(of: "# B").location - 4)
        XCTAssertNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "first").location, length: 0), direction: .up, limit: limit))
        XCTAssertNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "second").location, length: 0), direction: .down, limit: limit))
        XCTAssertNotNil(BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "second").location, length: 0), direction: .up, limit: limit))
    }
}

/// Folding, zooming and moving blocks in a live editor.
@MainActor
final class OutlineEditorTests: XCTestCase {
    private let page = """
    # Title

    intro

    ## Alpha

    one
    two

    ### Deep

    deeper

    ## Beta

    - item
        - child a
        - child b
    - other

    last line
    """

    private func at(_ substring: String, in e: LiveEditor) -> Int {
        let r = (e.text as NSString).range(of: substring)
        precondition(r.location != NSNotFound, substring)
        return r.location
    }

    private func shown(_ substring: String, in e: LiveEditor) -> Bool { !e.tv.isCollapsed(at(substring, in: e)) }

    /// Runs `body` as its own undo step, as one key press would be.
    @discardableResult
    private func step<T>(_ e: LiveEditor, _ body: () -> T) -> T {
        let um = e.tv.undoManager!
        um.groupsByEvent = false
        um.beginUndoGrouping()
        let result = body()
        um.endUndoGrouping()
        e.spin(0.45)
        return result
    }

    // MARK: Folding

    func testFoldingHidesTheSectionAndLeavesTheTextAlone() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.caret(at: at("one", in: e))
        XCTAssertTrue(e.tv.foldAtCaret())
        e.spin(0.5)
        XCTAssertEqual(e.text, page, "folding never changes the text")
        XCTAssertTrue(shown("## Alpha", in: e))
        XCTAssertFalse(shown("one", in: e))
        XCTAssertFalse(shown("deeper", in: e), "the subsection is part of the fold")
        XCTAssertTrue(shown("## Beta", in: e))
        XCTAssertFalse(e.tv.isCollapsed(e.tv.selectedRange().location), "the caret leaves the fold")
        XCTAssertEqual(e.tv.foldCapsuleLabel(for: e.tv.foldedRange(at: self.at("## Alpha", in: e))!), "⋯  4 lines")

        XCTAssertTrue(e.tv.unfoldAtCaret())
        e.spin(0.5)
        XCTAssertEqual(e.text, page)
        XCTAssertTrue(shown("one", in: e))
        XCTAssertTrue(e.tv.collapsedSpans.isEmpty)
    }

    func testTheInnermostFoldFirstAListItemBeforeItsSection() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.caret(at: at("item", in: e) + 2)
        e.tv.foldAtCaret()
        e.spin(0.5)
        XCTAssertFalse(shown("child a", in: e))
        XCTAssertTrue(shown("- other", in: e))
        XCTAssertTrue(e.tv.isFolded(at("- item", in: e)))
        // Again: now the section around it.
        e.tv.foldAtCaret()
        e.spin(0.5)
        XCTAssertFalse(shown("- other", in: e))
        XCTAssertEqual(e.text, page)
    }

    func testFoldAllAndUnfoldAll() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.foldAll()
        e.spin(0.5)
        XCTAssertTrue(shown("# Title", in: e))
        XCTAssertFalse(shown("## Alpha", in: e), "inside the folded title")
        e.tv.unfoldAll()
        e.spin(0.5)
        XCTAssertTrue(e.tv.collapsedSpans.isEmpty)
        XCTAssertEqual(e.text, page)
    }

    func testFoldsFollowEditsElsewhereAndDropWhenAnEditReachesIn() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.fold(at("## Alpha", in: e), animated: false)
        e.spin()
        // Typing above the fold moves it along.
        e.caret(at: at("intro", in: e) + 5)
        e.type(" more")
        e.spin()
        XCTAssertTrue(e.tv.isFolded(at("## Alpha", in: e)))
        XCTAssertFalse(shown("one", in: e))
        // Typing on the folded line keeps it folded.
        e.caret(at: at("## Alpha", in: e) + 8)
        e.type("!")
        e.spin()
        XCTAssertTrue(e.tv.isFolded(at("## Alpha!", in: e)), "\(e.tv.outlining.folds) \(at("## Alpha!", in: e)) \(e.text.debugDescription)")
        // An edit reaching into the hidden lines drops the fold.
        e.tv.replace(NSRange(location: at("two", in: e), length: 3), with: "TWO", caret: nil)
        e.spin()
        XCTAssertFalse(e.tv.isFolded(at("## Alpha!", in: e)))
        XCTAssertTrue(shown("TWO", in: e))
    }

    func testCopyAcrossAFoldTakesTheHiddenTextAndUndoBringsItBack() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.fold(at("## Alpha", in: e), animated: false)
        e.spin()
        let from = at("intro", in: e), to = at("## Beta", in: e)
        e.tv.setSelectedRange(NSRange(location: from, length: to - from))
        e.tv.delete(nil)
        e.spin()
        XCTAssertFalse(e.text.contains("deeper"))
        e.tv.undoManager?.undo()
        e.spin()
        XCTAssertEqual(e.text, page)
    }

    func testFindAndRevealUnfold() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.fold(at("## Alpha", in: e), animated: false)
        e.spin()
        // Find selects a match through its client.
        _ = e.tv.drawnFinder
        let client = e.tv.drawnFinderClient!
        let deep = at("deeper", in: e)
        client.selectedRanges = [NSValue(range: client.drawnRange(for: NSRange(location: deep, length: 6)))]
        e.spin()
        XCTAssertTrue(shown("deeper", in: e))
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: deep, length: 6))

        // The outline card, the rail and search results reveal through the controller.
        e.tv.fold(at("## Alpha", in: e), animated: false)
        e.spin()
        e.controller.reveal(location: at("two", in: e), length: 3)
        e.spin()
        XCTAssertTrue(shown("two", in: e))
        XCTAssertEqual(e.tv.selectedRange().location, at("two", in: e))
    }

    func testFoldsAreKeptPerPage() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.fold(at("## Beta", in: e), animated: false)
        let state = e.tv.outlining.state
        e.tv.resetOutline()
        XCTAssertTrue(e.tv.collapsedSpans.isEmpty)
        e.tv.restoreOutline(state)
        e.spin()
        XCTAssertFalse(shown("- other", in: e))
        XCTAssertEqual(e.text, page)
    }

    func testBackAndForwardShowWhatAFoldOrZoomHides() {
        let e = LiveEditor(page)
        defer { e.close() }
        // Back to a spot folded away since: the fold opens and the caret lands there.
        e.tv.fold(at("## Beta", in: e), animated: false)
        e.spin()
        XCTAssertFalse(shown("- other", in: e))
        let other = at("other", in: e)
        e.controller.restorePosition(selection: NSRange(location: other, length: 0), scrollY: 0, animated: false)
        e.spin()
        XCTAssertTrue(shown("- other", in: e))
        XCTAssertEqual(e.tv.selectedRange().location, other)

        // Back to a spot outside the zoomed section: the whole page shows again.
        e.caret(at: at("deeper", in: e))
        XCTAssertTrue(e.tv.zoomIntoSectionAtCaret())
        e.spin(0.8)
        XCTAssertFalse(shown("intro", in: e))
        let intro = at("intro", in: e)
        e.controller.restorePosition(selection: NSRange(location: intro, length: 0), scrollY: 0, animated: false)
        e.spin(0.8)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertTrue(shown("intro", in: e))
        XCTAssertEqual(e.tv.selectedRange().location, intro)
        XCTAssertEqual(e.text, page)
    }

    // MARK: Zoom

    func testZoomShowsOnlyTheSectionAndEscStepsOut() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.caret(at: at("deeper", in: e))
        XCTAssertTrue(e.tv.zoomIntoSectionAtCaret())
        e.spin(0.8)
        XCTAssertEqual(e.text, page)
        XCTAssertTrue(shown("### Deep", in: e))
        XCTAssertTrue(shown("deeper", in: e))
        XCTAssertFalse(shown("one", in: e))
        XCTAssertFalse(shown("## Beta", in: e))
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Title", "Alpha", "Deep"])
        XCTAssertEqual(e.tv.zoomedRange, (e.text as NSString).range(of: "### Deep\n\ndeeper\n\n"))

        // Esc: out to Alpha, then Title, then the whole page.
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.8)
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Title", "Alpha"])
        XCTAssertTrue(shown("one", in: e))
        XCTAssertFalse(shown("## Beta", in: e))
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.8)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertTrue(e.controller.zoomTrail.isEmpty)
        XCTAssertTrue(e.tv.collapsedSpans.isEmpty)
        XCTAssertEqual(e.text, page)
    }

    func testCrumbsZoomOutAndTheOutlineFollowsTheZoom() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.zoom(into: at("### Deep", in: e), animated: false)
        e.spin(0.6)
        XCTAssertEqual(e.controller.outline.map(\.title), ["Deep"], "the outline shows only the section's headings")
        XCTAssertEqual(e.controller.stats.words, 2, "the counts cover only the section")
        e.controller.zoom(to: e.controller.zoomTrail[1])
        e.spin(0.8)
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Title", "Alpha"])
        XCTAssertEqual(e.controller.outline.map(\.title), ["Alpha", "Deep"])
        e.controller.zoom(to: nil)
        e.spin(0.8)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertEqual(e.controller.outline.count, 4)
    }

    func testRevealOutsideTheZoomZoomsOut() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.zoom(into: at("## Alpha", in: e), animated: false)
        e.spin()
        e.controller.reveal(location: at("last line", in: e), length: 4)
        e.spin(0.4)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertTrue(shown("last line", in: e))
    }

    // MARK: Moving blocks

    func testMovingAParagraphIsOneUndoStep() {
        let md = "first para\n\nsecond para\n\nthird para\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let um = e.tv.undoManager!
        e.caret(at: at("second", in: e) + 3)
        XCTAssertTrue(step(e) { e.tv.moveBlocks(.up) })
        XCTAssertEqual(e.text, "second para\n\nfirst para\n\nthird para\n")
        XCTAssertEqual(e.tv.selectedRange().location, 3, "the caret moves with its block")
        step(e) { e.tv.moveBlocks(.down) }
        step(e) { e.tv.moveBlocks(.down) }
        XCTAssertEqual(e.text, "first para\n\nthird para\n\nsecond para\n")
        XCTAssertEqual(e.tv.selectedRange().location, at("second", in: e) + 3)
        XCTAssertFalse(e.tv.moveBlocks(.down), "the bottom: nothing moves")
        e.spin(0.4)
        XCTAssertEqual(um.undoActionName, "Move", "a bump leaves nothing to undo")
        XCTAssertEqual(e.text, "first para\n\nthird para\n\nsecond para\n")
        um.undo()
        e.spin()
        XCTAssertEqual(e.text, "first para\n\nsecond para\n\nthird para\n", "one undo, one move")
        um.undo()
        e.spin()
        um.undo()
        e.spin()
        XCTAssertEqual(e.text, md, "undo restores the text exactly")
        um.redo()
        e.spin()
        XCTAssertEqual(e.text, "second para\n\nfirst para\n\nthird para\n")
    }

    func testAFoldedSectionMovesWholeAndStaysFolded() {
        let md = "# A\n\na text\n\n# B\n\nb text\nmore b\n\n# C\n\nc text\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(at("# A", in: e), animated: false)
        e.tv.fold(at("# B", in: e), animated: false)
        e.spin()
        e.caret(at: at("# B", in: e) + 3)
        XCTAssertTrue(step(e) { e.tv.moveBlocks(.up) })
        XCTAssertEqual(e.text, "# B\n\nb text\nmore b\n\n# A\n\na text\n\n# C\n\nc text\n", "two folded sections swap")
        XCTAssertTrue(e.tv.isFolded(at("# B", in: e)), "still folded after the move")
        XCTAssertTrue(e.tv.isFolded(at("# A", in: e)))
        XCTAssertFalse(shown("b text", in: e))
        XCTAssertFalse(shown("a text", in: e))
        XCTAssertEqual(e.tv.selectedRange().location, 3, "the caret stays on the moved heading")
        e.tv.undoManager?.undo()
        e.spin(0.5)
        XCTAssertEqual(e.text, md)
        XCTAssertTrue(e.tv.isFolded(at("# B", in: e)), "undo puts the folds back where they were")
        XCTAssertTrue(e.tv.isFolded(at("# A", in: e)))
    }

    func testNumberedItemsRenumberAndUndoExactly() {
        let md = "1. one\n2. two\n    - sub\n3. three\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.caret(at: at("three", in: e))
        step(e) { e.tv.moveBlocks(.up) }
        XCTAssertEqual(e.text, "1. one\n2. three\n3. two\n    - sub\n")
        e.tv.undoManager?.undo()
        e.spin()
        XCTAssertEqual(e.text, md)
    }

    func testMovesStayInsideTheZoomedSection() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.zoom(into: at("## Beta", in: e), animated: false)
        e.spin()
        e.caret(at: at("- item", in: e))
        XCTAssertFalse(e.tv.moveBlocks(.up), "nothing above the list inside the section")
        XCTAssertEqual(e.text, page)
    }

    func testABoardAndADiagramMoveWhole() {
        let md = "intro\n\n<!-- board -->\n- Todo\n    - card\n- Done\n\n```mermaid\ngraph TD\n```\n"
        let ns = md as NSString
        let up = BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "card").location, length: 0), direction: .down)
        XCTAssertNil(up, "inside the board's list a card moves within its column, not the board")
        let board = BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "<!--").location, length: 0), direction: .up)!
        XCTAssertEqual(ns.replacingCharacters(in: board.range, with: board.text),
                       "<!-- board -->\n- Todo\n    - card\n- Done\n\nintro\n\n```mermaid\ngraph TD\n```\n")
        let diagram = BlockMover.move(in: md, selection: NSRange(location: ns.range(of: "graph").location, length: 0), direction: .up)!
        XCTAssertEqual(ns.replacingCharacters(in: diagram.range, with: diagram.text),
                       "intro\n\n```mermaid\ngraph TD\n```\n\n<!-- board -->\n- Todo\n    - card\n- Done\n")
    }

    func testUnderReduceMotionEverythingStillWorks() {
        Motion.overrideReduced = true
        defer { Motion.overrideReduced = nil }
        let e = LiveEditor(page)
        defer { e.close() }
        e.caret(at: at("one", in: e))
        e.tv.foldAtCaret()
        e.spin(0.3)
        XCTAssertFalse(shown("two", in: e))
        e.caret(at: at("## Beta", in: e))
        e.tv.zoomIntoSectionAtCaret()
        e.spin(0.3)
        XCTAssertFalse(shown("intro", in: e))
        e.caret(at: at("- other", in: e))
        e.tv.moveBlocks(.up)
        e.spin(0.3)
        XCTAssertTrue(e.text.contains("## Beta\n\n- other\n- item\n    - child a\n    - child b\n\nlast line"), e.text)
        e.tv.stepOutOfZoom()
        e.spin(0.3)
        XCTAssertEqual(e.controller.zoomTrail.map(\.title), ["Title"], "out to the parent first")
        e.tv.stepOutOfZoom()
        e.spin(0.3)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertFalse(e.tv.stepOutOfZoom(), "Esc does its usual thing once out")
        XCTAssertTrue(e.tv.isFolded(at("## Alpha", in: e)), "the fold outlives the zoom")
    }
}

extension BlockMoverTests {
    /// The sections a press moves: the fewest side by side under one heading (or at the page's top) that hold
    /// the blocks it touches, a block in a section's own text counting as that section.
    func testSectionRunLiftsToSiblingsUnderOneHeading() {
        let md = "intro\n\n# A\n\nalpha\n\n## A1\n\ndeep\n\n## A2\n\nmore\n\n# B\n\nbeta\n"
        let map = BlockMap(md)
        let ns = md as NSString
        func at(_ s: String) -> Int { ns.range(of: s).location }
        func run(_ a: String, _ b: String) -> [Int]? {
            BlockMover.sectionRun(map, first: at(a), last: at(b)).map { [$0.first.range.location, $0.last.range.location] }
        }
        XCTAssertEqual(run("## A1", "## A1"), [at("## A1"), at("## A1")], "a heading: its section")
        XCTAssertEqual(run("deep", "deep"), [at("## A1"), at("## A1")], "its text: its section")
        XCTAssertEqual(run("## A1", "## A2"), [at("## A1"), at("## A2")], "siblings: both")
        XCTAssertEqual(run("alpha", "## A1"), [at("# A"), at("# A")], "a section's own text and its subsection: the section")
        XCTAssertEqual(run("deep", "beta"), [at("# A"), at("# B")], "a subsection's text and the next section: their sections side by side")
        XCTAssertNil(run("intro", "# A"), "the page's own text and a section: only the page holds them")
        XCTAssertNil(run("intro", "intro"))
    }
}
