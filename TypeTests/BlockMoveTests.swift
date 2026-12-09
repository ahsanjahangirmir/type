import XCTest
@testable import TypeApp

/// Moving blocks (⌥⌘↑ / ⌥⌘↓): what moves, past what, and where the caret and selection go.
final class BlockMoveModelTests: XCTestCase {
    /// Applies a move to `md` with the caret (or a selection `length` long) at `at`.
    private func moved(_ md: String, _ at: String, length: Int = 0, _ direction: BlockMover.Direction,
                       folded: Set<Int> = []) -> (text: String, move: BlockMover.Move)? {
        let r = (md as NSString).range(of: at)
        precondition(r.location != NSNotFound, at)
        return moved(md, NSRange(location: r.location, length: length), direction, folded: folded)
    }

    private func moved(_ md: String, _ selection: NSRange, _ direction: BlockMover.Direction,
                       folded: Set<Int> = [], hidden: [Int: NSRange] = [:]) -> (text: String, move: BlockMover.Move)? {
        guard let move = BlockMover.move(in: md, selection: selection, direction: direction, folded: folded, hidden: hidden) else { return nil }
        return ((md as NSString).replacingCharacters(in: move.range, with: move.text), move)
    }

    func testAListOfOneItemMovesLikeAParagraph() {
        let md = "para one\n\n- lonely\n\npara two\n"
        XCTAssertEqual(moved(md, "lonely", .up)?.text, "- lonely\n\npara one\n\npara two\n")
        XCTAssertEqual(moved(md, "lonely", .down)?.text, "para one\n\npara two\n\n- lonely\n")
    }

    func testABlockPassesAWholeListNotItemByItem() {
        let md = "intro\n\n- a\n- b\n\nafter\n"
        XCTAssertEqual(moved(md, "after", .up)?.text, "intro\n\nafter\n\n- a\n- b\n")
        XCTAssertEqual(moved(md, "intro", .down)?.text, "- a\n- b\n\nintro\n\nafter\n")
        // A whole list (every item selected) is one block too.
        XCTAssertEqual(moved(md, "- a", length: 7, .up)?.text, "- a\n- b\n\nintro\n\nafter\n")
    }

    func testBulletsAndNumbersNextToEachOtherAreTwoLists() {
        let md = "- a\n- b\n\n1. one\n2. two\n"
        XCTAssertNil(moved(md, "- b", .down), "the last bullet stays in its list")
        XCTAssertNil(moved(md, "1. one", .up), "the first number stays in its list")
        let whole = moved(md, "- a", length: 7, .down)
        XCTAssertEqual(whole?.text, "1. one\n2. two\n\n- a\n- b\n", "the whole bullet list passes the numbered one")
        XCTAssertEqual(whole?.move.selection, NSRange(location: 15, length: 7), "and stays selected")
    }

    func testTheEmptyLineAtTheEndMovesNothing() {
        let md = "one\n\ntwo\n"
        XCTAssertNil(moved(md, NSRange(location: 9, length: 0), .up), "the caret after the last newline is on no block")
        XCTAssertNil(moved(md, NSRange(location: 9, length: 0), .down))
        XCTAssertEqual(moved(md, NSRange(location: 8, length: 0), .up)?.text, "two\n\none\n", "at the end of the last line it moves")
    }

    func testALineSelectedWithItsNewlineStaysSelectedAlone() {
        let md = "one\n\ntwo\n\nthree\n"
        let up = moved(md, "two\n", length: 4, .up)
        XCTAssertEqual(up?.text, "two\n\none\n\nthree\n")
        XCTAssertEqual(up?.move.selection, NSRange(location: 0, length: 4), "the moved line and its newline, not the line passed")
        let down = moved(md, "two\n", length: 4, .down)
        XCTAssertEqual(down?.text, "one\n\nthree\n\ntwo\n")
        XCTAssertEqual(down?.move.selection, NSRange(location: 12, length: 4))
        // Two blocks, from inside the first to the start of the line after the second.
        let both = moved(md, NSRange(location: 6, length: 10), .up)
        XCTAssertEqual(both?.text, "two\n\nthree\n\none\n")
        XCTAssertEqual(both?.move.selection, NSRange(location: 1, length: 10), "the same text stays selected")
    }

    func testBlankLinesAtTheSelectionsEdgesAreLeftOut() {
        let md = "- a\n- b\n\nafter\n"
        // " b\n\n": the last item and the blank line after it.
        let up = moved(md, NSRange(location: 5, length: 4), .up)
        XCTAssertEqual(up?.text, "- b\n- a\n\nafter\n", "the item moves among its siblings, not its whole list")
        XCTAssertEqual(up?.move.selection, NSRange(location: 1, length: 3), "the blank line it took in stays behind")
        XCTAssertNil(moved(md, NSRange(location: 5, length: 4), .down), "the last item nudges, as with the caret on it")
        // "\nafter": the blank line before a paragraph and the paragraph.
        XCTAssertEqual(moved(md, NSRange(location: 8, length: 6), .up)?.text, "after\n\n- a\n- b\n")
        XCTAssertNil(moved(md, NSRange(location: 8, length: 1), .up), "a blank line alone holds no block")
    }

    func testAMoveNeverJoinsTwoParagraphs() {
        // Written without blank lines around headings: the paragraph passes the heading and stays its own.
        let down = moved("text A\n## H\nbody\n", "xt A", .down)
        XCTAssertEqual(down?.text, "## H\ntext A\n\nbody\n")
        XCTAssertEqual(down?.move.selection, NSRange(location: 7, length: 0))
        XCTAssertEqual(down?.move.moved, NSRange(location: 5, length: 6))
        XCTAssertEqual(moved("para\n## H\ntext\n\nend\n", "text", .up)?.text, "para\n\ntext\n## H\n\nend\n")
        // A list may follow a paragraph straight on; a paragraph moved into its place may not.
        XCTAssertEqual(moved("Intro:\n- a\n- b\n\nNext\n", "Next", .up)?.text, "Intro:\n\nNext\n\n- a\n- b\n")
        // Where blank lines are already there, nothing is added; lists of one kind join as Markdown has them.
        XCTAssertEqual(moved("- a\n\npara\n\n- b\n", "para", .down)?.text, "- a\n\n- b\n\npara\n")
        XCTAssertEqual(moved("## H\ntext\n\nother\n", "other", .up)?.text, "## H\nother\n\ntext\n")
    }

    func testAFoldedSectionCarriesWhatItHides() {
        // Folded when the section held "alpha"; "written later" was typed below the fold since, and shows.
        let md = "# A\n\nalpha\n\nwritten later\n\n# B\n\nbeta\n"
        let hidden = [0: NSRange(location: 4, length: 7)]
        let swapped = "written later\n\n# A\n\nalpha\n\n# B\n\nbeta\n"
        XCTAssertEqual(moved(md, NSRange(location: 0, length: 0), .down, folded: [0], hidden: hidden)?.text, swapped,
                       "the folded line and what it hides pass the line that shows below them")
        XCTAssertEqual(moved(md, NSRange(location: 14, length: 0), .up, folded: [0], hidden: hidden)?.text, swapped,
                       "and that line passes them as one block")
        // A fold hiding its whole section carries all of it.
        XCTAssertEqual(moved(md, NSRange(location: 0, length: 0), .down, folded: [0], hidden: [0: NSRange(location: 4, length: 22)])?.text,
                       "# B\n\n# A\n\nalpha\n\nwritten later\n\nbeta\n")
    }

    func testTheBlockPassedIsWhereItLandsBothWays() {
        let md = "one\n\ntwo\n"
        let up = moved(md, "two", .up)!.move
        XCTAssertEqual(up.oldMoved, NSRange(location: 5, length: 3))
        XCTAssertEqual(up.moved, NSRange(location: 0, length: 3))
        XCTAssertEqual(up.oldNeighbour, NSRange(location: 0, length: 3))
        XCTAssertEqual(up.neighbour, NSRange(location: 5, length: 3))
        let down = moved(md, "one", .down)!.move
        XCTAssertEqual(down.oldNeighbour, NSRange(location: 5, length: 3))
        XCTAssertEqual(down.neighbour, NSRange(location: 0, length: 3))
        XCTAssertEqual(down.moved, NSRange(location: 5, length: 3))
    }

    func testListEdgesNudgeAndNeverLeakOut() {
        let md = "## Tasks\n- [ ] first\n    - child\n      continued\n- [x] second\n- [ ] third\n\n## Notes\n1. one\n2. two\n3. three"
        XCTAssertNil(moved(md, "first", .up), "the first item doesn't go under the heading above")
        XCTAssertNil(moved(md, "third", .down), "the last item doesn't leave its list")
        XCTAssertNil(moved(md, "child", .up), "a nested item stays under its parent")
        XCTAssertNil(moved(md, "child", .down))
        XCTAssertNil(moved(md, "1. one", .up))
        XCTAssertEqual(moved(md, "second", .up)?.text,
                       "## Tasks\n- [x] second\n- [ ] first\n    - child\n      continued\n- [ ] third\n\n## Notes\n1. one\n2. two\n3. three",
                       "a check item moves with its children and continuation lines")
        XCTAssertEqual(moved(md, "3. three", .up)?.text,
                       "## Tasks\n- [ ] first\n    - child\n      continued\n- [x] second\n- [ ] third\n\n## Notes\n1. one\n2. three\n3. two",
                       "the last line, without a newline, moves without gluing onto another")
    }

    func testNumbersFollowAtEveryLevel() {
        let md = "1. a\n    1. a1\n        1. a1x\n        2. a1y\n    2. a2\n2. b\n"
        XCTAssertEqual(moved(md, "a1y", .up)?.text, "1. a\n    1. a1\n        1. a1y\n        2. a1x\n    2. a2\n2. b\n")
        XCTAssertEqual(moved(md, "a2", .up)?.text, "1. a\n    1. a2\n    2. a1\n        1. a1x\n        2. a1y\n2. b\n")
        XCTAssertEqual(moved(md, "2. b", .up)?.text, "1. b\n2. a\n    1. a1\n        1. a1x\n        2. a1y\n    2. a2\n")
    }

    func testPagesWithBlankEdgesAndOneLine() {
        XCTAssertNil(moved("only line", "only", .up))
        XCTAssertNil(moved("only line", "only", .down))
        let md = "\n\nfirst\n\nsecond\n\n\n"
        XCTAssertNil(moved(md, "first", .up), "blank lines at the top are not a block")
        XCTAssertNil(moved(md, "second", .down), "nor at the bottom")
        XCTAssertEqual(moved(md, "first", .down)?.text, "\n\nsecond\n\nfirst\n\n\n")
    }
}

/// Moving blocks in the editor: folds, zoom, undo, what the views keep, and the motion's state.
@MainActor
final class BlockMoveEditorTests: XCTestCase {
    private func at(_ substring: String, in e: LiveEditor) -> Int {
        let r = (e.text as NSString).range(of: substring)
        precondition(r.location != NSNotFound, substring)
        return r.location
    }

    /// Runs `body` as its own undo step, as one key press would be.
    @discardableResult
    private func step<T>(_ e: LiveEditor, settle: Bool = true, _ body: () -> T) -> T {
        let um = e.tv.undoManager!
        um.groupsByEvent = false
        um.beginUndoGrouping()
        let result = body()
        um.endUndoGrouping()
        if settle { e.tv.finishOutlineMotion(); e.spin(0.05) }
        return result
    }

    /// A fold that hides less than its section (lines were written below it since it closed) stays
    /// folded through moves elsewhere on the page and when it moves itself, hiding exactly its lines.
    func testAFoldKeepsToItsLinesThroughMoves() {
        let e = LiveEditor("one\n\ntwo\n\n## A\ntext\n\n## B\n")
        defer { e.close() }
        let a = at("## A", in: e)
        e.tv.fold(a, animated: false)
        e.caret(at: at("\n\n## B", in: e) + 1)
        e.type("hi")
        e.spin(0.05)
        XCTAssertEqual(e.text, "one\n\ntwo\n\n## A\ntext\nhi\n## B\n")
        XCTAssertEqual(e.tv.outlining.hidden[a], NSRange(location: a + 5, length: 5), "the fold keeps to what it hid")

        e.caret(at: 0)
        XCTAssertTrue(step(e) { e.tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, "two\n\none\n\n## A\ntext\nhi\n## B\n")
        XCTAssertTrue(e.tv.isFolded(a), "a move elsewhere leaves the fold closed")
        XCTAssertEqual(e.tv.outlining.hidden[a], NSRange(location: a + 5, length: 5), "hiding the same lines")
        XCTAssertTrue(e.tv.isCollapsed(a + 5))
        XCTAssertFalse(e.tv.isCollapsed(at("hi", in: e)), "and what was written below it still shows")

        e.tv.undoManager!.undo()
        e.tv.finishOutlineMotion()
        XCTAssertEqual(e.text, "one\n\ntwo\n\n## A\ntext\nhi\n## B\n")
        XCTAssertTrue(e.tv.isFolded(a))
        XCTAssertEqual(e.tv.outlining.hidden[a], NSRange(location: a + 5, length: 5))
    }

    func testAFoldOpensRatherThanHideABlockMovedIntoIt() {
        let md = "intro\n\n# A\n\nalpha\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(at("# A", in: e), animated: false)
        e.caret(at: 2)
        XCTAssertTrue(step(e) { e.tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, "# A\n\nalpha\n\nintro\n", "it passes the folded section whole")
        XCTAssertFalse(e.tv.isCollapsed(at("intro", in: e)), "and stays in sight: the fold it joined opens")
        XCTAssertTrue(e.tv.outlining.folds.isEmpty)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: at("intro", in: e) + 2, length: 0))
        e.tv.undoManager!.undo()
        e.tv.finishOutlineMotion()
        XCTAssertEqual(e.text, md)
        XCTAssertTrue(e.tv.isFolded(at("# A", in: e)), "undo folds it again")

        // A heading moved up past a folded section leaves its lines to that section: it opens too.
        let two = "# A\n\nalpha\n\n# B\n\nbeta\n"
        let f = LiveEditor(two)
        defer { f.close() }
        f.tv.fold(0, animated: false)
        f.caret(at: at("# B", in: f))
        XCTAssertTrue(step(f) { f.tv.moveBlocks(.up) })
        XCTAssertEqual(f.text, "# B\n\n# A\n\nalpha\n\nbeta\n")
        XCTAssertFalse(f.tv.isCollapsed(at("beta", in: f)))
        XCTAssertFalse(f.tv.isCollapsed(at("alpha", in: f)))
    }

    func testInsideAZoomedListItemMovesStayAmongItsChildren() {
        let md = "- parent\n    - c1\n    - c2\n- other\n"
        let e = LiveEditor(md)
        defer { e.close() }
        XCTAssertTrue(e.tv.zoom(into: 0, animated: false))
        e.caret(at: at("c1", in: e))
        XCTAssertFalse(step(e) { e.tv.moveBlocks(.up) }, "the first child nudges")
        e.caret(at: at("c2", in: e))
        XCTAssertFalse(step(e) { e.tv.moveBlocks(.down) }, "the last child nudges, never out of the zoom")
        XCTAssertEqual(e.text, md)
        e.caret(at: at("c1", in: e))
        XCTAssertTrue(step(e) { e.tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, "- parent\n    - c2\n    - c1\n- other\n")
        e.caret(at: at("parent", in: e))
        XCTAssertFalse(step(e) { e.tv.moveBlocks(.down) }, "the zoomed item's own line stays")
    }

    func testEveryMoveIsOneUndoStepAndRedoReplaysThem() {
        let md = "one\n\ntwo\n\nthree\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let um = e.tv.undoManager!
        e.caret(at: 1)
        var states: [(String, NSRange)] = [(e.text, e.tv.selectedRange())]
        for dir in [BlockMover.Direction.down, .down, .up] {
            XCTAssertTrue(step(e) { e.tv.moveBlocks(dir) })
            states.append((e.text, e.tv.selectedRange()))
        }
        XCTAssertEqual(states.map(\.0), [md, "two\n\none\n\nthree\n", "two\n\nthree\n\none\n", "two\n\none\n\nthree\n"])
        for state in states.dropLast().reversed() {
            um.undo(); e.tv.finishOutlineMotion()
            XCTAssertEqual(e.text, state.0)
            XCTAssertEqual(e.tv.selectedRange(), state.1)
        }
        for state in states.dropFirst() {
            um.redo(); e.tv.finishOutlineMotion()
            XCTAssertEqual(e.text, state.0)
            XCTAssertEqual(e.tv.selectedRange(), state.1)
        }
    }

    func testABumpNudgesEverySelectedBlock() {
        let e = LiveEditor("- a\n- b\n- c\n")
        defer { e.close() }
        e.tv.setSelectedRange(NSRange(location: 2, length: 5))
        XCTAssertFalse(e.tv.moveBlocks(.up))
        let tracks = e.tv.outlining.moveMotion?.tracks ?? []
        XCTAssertEqual(tracks.map(\.range), [NSRange(location: 0, length: 7)], "both items nudge, as one")
        e.tv.finishOutlineMotion()
    }

    func testPressesInARowLeaveOneOverlayAndTypingEndsIt() {
        let e = LiveEditor("one\n\ntwo\n\nthree\n\nfour\n")
        defer { e.close() }
        e.caret(at: 1)
        for _ in 0..<3 { XCTAssertTrue(step(e, settle: false) { e.tv.moveBlocks(.down) }) }
        XCTAssertEqual(e.tv.subviews.filter { $0 is OutlineMotionView }.count, 1, "each press takes over the last one's motion")
        XCTAssertNotNil(e.tv.outlining.motion)
        step(e, settle: false) { e.type("x") }
        XCTAssertNil(e.tv.outlining.motion, "typing shows the real text at once")
        XCTAssertEqual(e.text, "two\n\nthree\n\nfour\n\noxne\n")
        XCTAssertEqual(e.tv.subviews.filter { $0 is OutlineMotionView }.count, 0)
    }

    func testTheWashSitsEvenlyAroundTheText() {
        let e = LiveEditor("- apple\n- banana\n\nafter\n")
        defer { e.close() }
        let tv = e.tv
        let range = NSRange(location: 8, length: 8)
        let lm = tv.layoutManager!
        var used = NSRect.null
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { _, u, _, _, _ in
            used = used.union(u)
        }
        let wash = tv.washRect(range)
        XCTAssertEqual(wash.midY, used.midY + tv.textContainerOrigin.y, accuracy: 0.01, "centred on the lines, not on their room below")
    }

    func testBoardsKeepTheirOwnStateWhenTheySwap() {
        let md = "intro\n\n<!-- board -->\n- Todo\n    - card one\n- Doing\n    - x\n\n<!-- board -->\n- Ideas\n    - one\n    - two\n    - three\n- Later\n\nafter\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.6)
        let tv = e.tv
        guard let first = tv.boardViews.first, let board = first.controller.board, tv.boardViews.count == 2 else { return XCTFail("no boards") }
        first.controller.toggleCollapsed(board.columns[1].title.uid)
        e.spin(0.4)
        let views = tv.boardViews
        let heights = tv.boardHeights
        let memory = tv.boardMemory
        XCTAssertEqual(memory, [BoardMemory(collapsedColumns: ["Doing"]), BoardMemory()])
        // A board is one object for the caret: it moves selected, as a click or a Backspace after it selects it.
        tv.selectBoard(at: at("<!-- board -->", in: e))
        XCTAssertTrue(step(e) { tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, "intro\n\n<!-- board -->\n- Ideas\n    - one\n    - two\n    - three\n- Later\n\n<!-- board -->\n- Todo\n    - card one\n- Doing\n    - x\n\nafter\n")
        XCTAssertEqual((e.text as NSString).substring(with: tv.selectedRange()), "<!-- board -->\n- Todo\n    - card one\n- Doing\n    - x",
                       "the moved board stays selected")
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views.reversed().map(ObjectIdentifier.init), "each board keeps its view")
        XCTAssertEqual(tv.boardMemory, memory.reversed(), "and what it had collapsed")
        XCTAssertEqual(tv.boardHeights[0], heights[1])
        XCTAssertEqual(tv.boardHeights[1], heights[0])
        let frames = tv.boardViews.map(\.frame)
        e.spin(0.4)
        XCTAssertEqual(tv.boardViews.map(\.frame), frames, "nothing re-measures or glides after the move")
        tv.undoManager!.undo()
        tv.finishOutlineMotion()
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views.map(ObjectIdentifier.init), "undo puts them back")
        XCTAssertEqual(tv.boardMemory, memory)
    }
}

/// The motion, frame by frame: the overlay's animations are paused and drawn at chosen times, and
/// compared pixel for pixel with the page before and after.
@MainActor
final class BlockMoveFilmTests: XCTestCase {
    override func tearDown() {
        MoveMotion.clock = { CACurrentMediaTime() }
        super.tearDown()
    }

    /// Every kind of block, moving down past the one below and up past the one above.
    static let kinds: [(String, String)] = [
        ("paragraph", "A paragraph long enough to wrap onto a second line at this width, with words and more words, still going on.\n\n"),
        ("heading", "## A heading\n\n"),
        ("list", "- bullet\n    - nested\n- second\n\n"),
        ("numbers", "1. one\n2. two\n\n"),
        ("checks", "- [ ] open\n- [x] done\n\n"),
        ("quote", "> a quote\n> more\n\n"),
        ("table", "| a | b |\n| --- | --- |\n| 1 | 2 |\n\n"),
        ("code", "```\nlet x = 1\n```\n\n"),
        ("divider", "---\n\n"),
        ("comment", "<!-- a note -->\n\n"),
        ("image", "![pic](missing.png)\n\n"),
        ("board", "<!-- board -->\n- Todo\n    - card\n- Done\n\n"),
    ]

    /// The first frame of every slide is the page as it was and the last the page as it is, to the pixel.
    func assertSlidesLandExactly(_ font: String, dark: [Bool], configure: (inout EditorConfig) -> Void) {
        var failures: [String] = []
        for dark in dark {
            for (name, block) in Self.kinds {
                let md = "Intro paragraph.\n\n" + block + "Closing paragraph.\n"
                for (caret, dir) in [("Intro", BlockMover.Direction.down), ("Closing", .up)] {
                    let tag = "\(font)\(dark ? "-dark" : "") \(name) \(caret) \(dir)"
                    let r = MoveFilm.run(md, caret: caret, dir, dark: dark, configure: configure)
                    if r.start != 0 || r.end != 0 { failures.append("\(tag): start \(r.start) end \(r.end)") }
                }
            }
        }
        XCTAssertEqual(failures, [], "the first frame is the page as it was and the last the page as it is")
    }

    /// The user's own setting: Founders Grotesk 14 at 1.2, Financier headings, Venice Mono code, light and dark.
    func testEverySlideLandsExactlyInFoundersGrotesk() {
        assertSlidesLandExactly("founders", dark: [false, true]) { c in
            c.fontChoice = .custom; c.customFontFamily = "Founders Grotesk"; c.fontSize = 14; c.lineHeight = 1.2
            c.headingFamily = "Financier Text VF"; c.codeFamily = "Venice Mono"; c.theme = .ink
        }
    }

    func testEverySlideLandsExactlyInTheSystemFont() {
        assertSlidesLandExactly("sf", dark: [false]) { c in c.fontChoice = .sans; c.fontSize = 16 }
    }

    func testEverySlideLandsExactlyInASerifInTheDark() {
        assertSlidesLandExactly("serif", dark: [true]) { c in c.fontChoice = .serif; c.fontSize = 17; c.theme = .sepia }
    }

    func testSlicesAreDrawnWhereTheirSpringsSay() {
        for (md, caret, dir) in [("- apple\n- banana\n- cherry\n", "cherry", BlockMover.Direction.up),
                                 ("one\n\ntwo lines\nof text\n\nthree\n", "one", .down)] {
            let e = LiveEditor(md)
            defer { e.close() }
            e.window.appearance = NSAppearance(named: .aqua)
            e.spin(0.2)
            e.caret(at: (md as NSString).range(of: caret).location)
            let vis = e.tv.visibleRect
            XCTAssertTrue(e.tv.moveBlocks(dir))
            let film = MoveFilm(e.tv)
            guard let state = e.tv.outlining.moveMotion, state.tracks.count == 2 else { return XCTFail("no slides") }
            let after = e.tv.motionSnapshot(vis)!
            for t in stride(from: 0.06, through: 0.3, by: 0.04) {
                let frame = film.frame(at: t + 0.001, rect: vis, washes: false)
                let lifted = state.tracks.first { $0.lifted }!
                let liftedRect = lifted.band.offsetBy(dx: 0, dy: film.offset(lifted.spring, at: t + 0.001))
                for track in state.tracks {
                    let shown = track.band.offsetBy(dx: 0, dy: film.offset(track.spring, at: t + 0.001))
                    // The lifted blocks cover what they pass: compare the passed block's rows outside them.
                    var rows = shown
                    if !track.lifted {
                        if liftedRect.maxY > rows.minY && liftedRect.maxY < rows.maxY { rows.size.height = rows.maxY - liftedRect.maxY; rows.origin.y = liftedRect.maxY }
                        else if liftedRect.minY < rows.maxY && liftedRect.minY > rows.minY { rows.size.height = liftedRect.minY - rows.minY }
                    }
                    let inset = rows.insetBy(dx: 0, dy: 1)
                    guard inset.height > 2 else { continue }
                    let got = MoveFilm.crop(frame, inset, in: vis)
                    let want = MoveFilm.crop(MoveFilm.onPage(after, e.tv), inset.offsetBy(dx: 0, dy: track.band.minY - shown.minY), in: vis)
                    XCTAssertEqual(MoveFilm.diff(got, want), 0, "\(caret) t=\(t) track \(track.range)")
                }
            }
        }
    }

    func testAHeldKeyCarriesEveryBlockOnWithoutASeam() {
        // Press times fall between frames, as real key repeats do.
        for (md, caret, dir, count, interval, select) in [
            ("- a\n- b\n- c\n- d\n- e\n- f\n\nafter\n", "a", BlockMover.Direction.down, 7, 0.052, 0),
            ("- a\n- b\n- c\n- d\n- e\n- f\n\nafter\n", "f", .up, 7, 0.033, 0),
            ("one\n\ntwo\n\nthree two lines\nmore\n\nfour\n", "one", .down, 4, 0.093, 0),
            ("- a\n- b\n- c\n- d\n- e\n", "a", .down, 4, 0.052, 6),
        ] {
            let r = MoveFilm.held(md, caret: caret, dir, count: count, interval: interval, select: select)
            XCTAssertEqual(r.seams, Array(repeating: 0, count: count), "\(caret) \(dir): the first frame of each press is the last of the one before")
            XCTAssertEqual(r.end, 0, "and the last lands on the text")
            XCTAssertTrue(r.applied, "every press moves once, in order")
        }
    }

    func testThePageGlidesWhenAMoveScrolls() {
        let lines = (1...40).map { "Paragraph number \($0)." }.joined(separator: "\n\n") + "\n"
        let e = LiveEditor(lines)
        defer { e.close() }
        e.window.appearance = NSAppearance(named: .aqua)
        e.spin(0.2)
        let tv = e.tv
        // The last paragraph in sight, moving down out of it.
        let vis0 = tv.visibleRect
        let lm = tv.layoutManager!
        let bottom = lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: 10, y: vis0.maxY - tv.textContainerOrigin.y - 40), in: tv.textContainer!))
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).lineRange(for: NSRange(location: bottom, length: 0)).location, length: 0))
        let before = MoveFilm(tv).frame(at: 0, rect: tv.visibleRect)
        let visB = tv.visibleRect
        XCTAssertTrue(tv.moveBlocks(.down))
        let visA = tv.visibleRect
        XCTAssertGreaterThan(visA.minY, visB.minY, "it scrolled to keep the block in sight")
        let film = MoveFilm(tv)
        let first = film.frame(at: 0.001, rect: visA)
        let last = film.frame(at: 1.5, rect: visA)
        tv.finishOutlineMotion()
        e.spin(0.1)
        let after = MoveFilm(tv).frame(at: 0, rect: visA)
        XCTAssertEqual(MoveFilm.diff(first, before), 0, "the first frame is the page where it was")
        XCTAssertEqual(MoveFilm.diff(last, after), 0, "the last is the page where it is")
    }
}

/// Draws a running move's overlay over the page at chosen times.
@MainActor
struct MoveFilm {
    let tv: TypeTextView
    let start: CFTimeInterval
    /// The overlay's own time at `start`; it stays paused from here on.
    let local: CFTimeInterval

    init(_ tv: TypeTextView) {
        self.tv = tv
        start = tv.outlining.moveMotion?.start ?? CACurrentMediaTime()
        if let root = tv.outlining.motion?.layer {
            if root.speed == 0, let l = root.value(forKey: "filmLocal") as? CFTimeInterval {
                local = l
            } else {
                local = root.convertTime(start, from: nil)
                root.setValue(local, forKey: "filmLocal")
                root.speed = 0
                root.timeOffset = local
            }
        } else {
            local = 0
        }
        CATransaction.flush()
    }

    /// Where a slide shows its blocks `t` seconds in (a frame at a time, on whole pixels).
    func offset(_ spring: MoveSpring, at t: CFTimeInterval) -> CGFloat {
        let frame = MoveSpring.frame(start + t, since: spring.start)
        guard frame < spring.frames else { return 0 }
        let scale = tv.window?.backingScaleFactor ?? 2
        return (spring.value(after: Double(max(0, frame)) / MoveSpring.rate).offset * scale).rounded() / scale
    }

    /// The page in `rect`, as the screen shows it `t` seconds after `start`.
    func frame(at t: CFTimeInterval, rect: NSRect? = nil, washes: Bool = true) -> CGImage {
        let vis = rect ?? tv.visibleRect
        let overlay = tv.outlining.motion
        let wasHidden = overlay?.isHidden ?? true
        overlay?.isHidden = true
        let caret = tv.caretOverlay.isHidden
        tv.caretOverlay.isHidden = true
        let rep = tv.bitmapImageRepForCachingDisplay(in: vis)!
        tv.cacheDisplay(in: vis, to: rep)
        tv.caretOverlay.isHidden = caret
        overlay?.isHidden = wasHidden
        let base = MoveFilm.onPage(rep.cgImage!, tv)
        let ctx = MoveFilm.context(base.width, base.height)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        ctx.scaleBy(x: CGFloat(base.width) / vis.width, y: CGFloat(base.width) / vis.width)
        if let overlay, !overlay.isHidden, let root = overlay.layer {
            CATransaction.begin()
            root.speed = 0
            root.timeOffset = local + t
            CATransaction.commit()
            CATransaction.flush()
            let o = CGRect(x: overlay.frame.minX - vis.minX, y: vis.maxY - overlay.frame.maxY, width: overlay.frame.width, height: overlay.frame.height)
            ctx.saveGState()
            ctx.clip(to: o)
            ctx.translateBy(x: o.minX, y: o.minY)
            for l in root.sublayers ?? [] { MoveFilm.draw(l, in: ctx, alpha: 1, washes: washes) }
            ctx.restoreGState()
        }
        return ctx.makeImage()!
    }

    private static func draw(_ l: CALayer, in ctx: CGContext, alpha: CGFloat, washes: Bool) {
        let p = l.presentation() ?? l
        let a = alpha * CGFloat(p.opacity)
        guard a > 0.001, !p.isHidden, washes || l.cornerRadius == 0 else { return }
        let f = p.frame
        ctx.saveGState()
        ctx.setAlpha(a)
        if let bg = p.backgroundColor {
            ctx.setFillColor(bg)
            if p.cornerRadius > 0 {
                ctx.addPath(CGPath(roundedRect: f, cornerWidth: p.cornerRadius, cornerHeight: p.cornerRadius, transform: nil))
                ctx.fillPath()
            } else {
                ctx.fill(f)
            }
        }
        if let c = l.contents { ctx.draw(c as! CGImage, in: f) }
        ctx.translateBy(x: f.minX, y: f.minY)
        for s in l.sublayers ?? [] { draw(s, in: ctx, alpha: a, washes: washes) }
        ctx.restoreGState()
    }

    static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// A bitmap of the text view (drawn without its page) on the page's colour.
    static func onPage(_ image: CGImage, _ tv: TypeTextView) -> CGImage {
        let ctx = context(image.width, image.height)
        ctx.setFillColor(tv.pageColor)
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()!
    }

    /// The part of `image` (the page in `rect`) under `band`, on whole pixels.
    static func crop(_ image: CGImage, _ band: NSRect, in rect: NSRect) -> CGImage {
        let px = CGFloat(image.height) / rect.height
        let y0 = ((band.minY - rect.minY) * px).rounded(), y1 = ((band.maxY - rect.minY) * px).rounded()
        return image.cropping(to: CGRect(x: 0, y: y0, width: CGFloat(image.width), height: y1 - y0))!
    }

    /// Pixels that differ by more than `tolerance` in any channel.
    static func diff(_ a: CGImage, _ b: CGImage, tolerance: Int = 8) -> Int {
        func bytes(_ i: CGImage) -> [UInt8] {
            let ctx = context(i.width, i.height)
            ctx.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: i.width * i.height * 4))
        }
        guard a.width == b.width, a.height == b.height else { return Int.max }
        let x = bytes(a), y = bytes(b)
        var n = 0
        for i in stride(from: 0, to: x.count, by: 4) where (0..<3).contains(where: { abs(Int(x[i + $0]) - Int(y[i + $0])) > tolerance }) { n += 1 }
        return n
    }

    /// One press: how far its first frame is from the page before and its last from the page after.
    static func run(_ md: String, caret: String, _ dir: BlockMover.Direction, dark: Bool,
                    configure: (inout EditorConfig) -> Void) -> (start: Int, end: Int) {
        let e = LiveEditor(md, configure: configure)
        defer { e.close() }
        e.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        e.spin(0.3)
        e.caret(at: (md as NSString).range(of: caret).location)
        e.spin(0.05)
        let vis = e.tv.visibleRect
        let before = MoveFilm(e.tv).frame(at: 0, rect: vis)
        guard e.tv.moveBlocks(dir) else { return (-1, -1) }
        let film = MoveFilm(e.tv)
        let first = film.frame(at: 0.001, rect: vis)
        let last = film.frame(at: 3, rect: vis)
        e.tv.finishOutlineMotion()
        e.spin(0.1)
        let after = MoveFilm(e.tv).frame(at: 0, rect: vis)
        return (diff(first, before), diff(last, after))
    }

    /// A held key on a fake clock: each press's first frame against the frame before it, and the end.
    static func held(_ md: String, caret: String, _ dir: BlockMover.Direction, count: Int, interval: CFTimeInterval,
                     select: Int) -> (seams: [Int], end: Int, applied: Bool) {
        let e = LiveEditor(md)
        defer { e.close() }
        e.window.appearance = NSAppearance(named: .aqua)
        e.spin(0.3)
        e.tv.setSelectedRange(NSRange(location: (md as NSString).range(of: caret).location, length: select))
        e.spin(0.05)
        let vis = e.tv.visibleRect
        let base = CACurrentMediaTime()
        var now = base
        MoveMotion.clock = { now }
        var last = MoveFilm(e.tv).frame(at: 0, rect: vis)
        var seams: [Int] = []
        var expected = e.text, selection = e.tv.selectedRange()
        var applied = true
        for i in 0..<count {
            now = base + Double(i) * interval
            if let m = BlockMover.move(in: expected, selection: selection, direction: dir) {
                expected = (expected as NSString).replacingCharacters(in: m.range, with: m.text)
                selection = m.selection
            }
            e.tv.moveBlocks(dir)
            applied = applied && e.text == expected && e.tv.selectedRange() == selection
            let film = MoveFilm(e.tv)
            seams.append(diff(last, film.frame(at: 0, rect: vis)))
            last = film.frame(at: interval, rect: vis)
        }
        let tail = MoveFilm(e.tv).frame(at: 3, rect: vis)
        e.tv.finishOutlineMotion()
        e.spin(0.1)
        return (seams, diff(tail, MoveFilm(e.tv).frame(at: 0, rect: vis)), applied)
    }
}
