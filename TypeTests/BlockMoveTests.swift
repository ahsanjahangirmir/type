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
        // The heading moves its whole section, what shows below the fold too, past the next section. (The folded
        // line and what it hid passed "written later" alone before; a heading now always carries its section, so
        // the line written below its fold stays in it rather than being left to the section above.)
        let sections = "# B\n\nbeta\n\n# A\n\nalpha\n\nwritten later\n"
        XCTAssertEqual(moved(md, NSRange(location: 0, length: 0), .down, folded: [0], hidden: hidden)?.text, sections,
                       "the folded heading carries its section, what it hides and what shows below it")
        // A line that shows below the fold still passes the folded heading and what it hides as one block.
        XCTAssertEqual(moved(md, NSRange(location: 14, length: 0), .up, folded: [0], hidden: hidden)?.text,
                       "written later\n\n# A\n\nalpha\n\n# B\n\nbeta\n", "and that line passes them as one block")
        // A fold hiding its whole section carries all of it, past the whole next section. (It passed only the
        // heading line "# B" before; the user's decision: a heading passes sections of its level whole.)
        XCTAssertEqual(moved(md, NSRange(location: 0, length: 0), .down, folded: [0], hidden: [0: NSRange(location: 4, length: 22)])?.text,
                       sections)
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

        // A paragraph moved up past the heading of its section joins the folded section above: it opens too.
        // (This was a heading moved up past the folded section, leaving its lines to it; a heading now carries
        // its lines, so the case is a paragraph leaving its heading instead.)
        let two = "# A\n\nalpha\n\n# B\n\nbeta\n"
        let f = LiveEditor(two)
        defer { f.close() }
        f.tv.fold(0, animated: false)
        f.caret(at: at("beta", in: f))
        XCTAssertTrue(step(f) { f.tv.moveBlocks(.up) })
        XCTAssertEqual(f.text, "# A\n\nalpha\n\nbeta\n\n# B\n")
        XCTAssertFalse(f.tv.isCollapsed(at("beta", in: f)))
        XCTAssertFalse(f.tv.isCollapsed(at("alpha", in: f)))
        XCTAssertTrue(f.tv.outlining.folds.isEmpty)

        // A heading moved up past the folded section takes its own lines with it: the fold stays as it was.
        let g = LiveEditor(two)
        defer { g.close() }
        g.tv.fold(0, animated: false)
        g.caret(at: at("# B", in: g))
        XCTAssertTrue(step(g) { g.tv.moveBlocks(.up) })
        XCTAssertEqual(g.text, "# B\n\nbeta\n\n# A\n\nalpha\n")
        XCTAssertTrue(g.tv.isFolded(at("# A", in: g)), "the section it passed stays folded")
        XCTAssertEqual(g.tv.outlining.hidden[at("# A", in: g)].map { (g.text as NSString).substring(with: $0) }, "\nalpha\n",
                       "hiding what it hid")
        XCTAssertFalse(g.tv.isCollapsed(at("beta", in: g)))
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
        // As the stage draws it: a frame at a time, and cut short where a long move is (see `MoveStage.plan`).
        let scale = tv.window?.backingScaleFactor ?? 2
        return (spring.drawn(MoveSpring.frame(start + t, since: spring.start)).offset * scale).rounded() / scale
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

// MARK: - Sections

/// The user's decision: a heading, folded or not, carries its section (everything under it up to the next
/// heading of its level or higher) and passes the whole section beside it at its level, under the same
/// heading; where none is, it nudges.
extension BlockMoveModelTests {
    private func span(_ md: String, _ from: String, _ to: String) -> NSRange {
        let ns = md as NSString
        let a = ns.range(of: from), b = ns.range(of: to)
        precondition(a.location != NSNotFound && b.location != NSNotFound, "\(from) \(to)")
        return NSRange(location: a.location, length: NSMaxRange(b) - a.location)
    }

    private func selection(_ md: String, _ at: String) -> NSRange {
        let r = (md as NSString).range(of: at)
        precondition(r.location != NSNotFound, at)
        return NSRange(location: r.location, length: 0)
    }

    /// The move inside `limit` (a zoomed section's text), applied.
    private func moved(_ md: String, _ selection: NSRange, _ direction: BlockMover.Direction, limit: NSRange) -> String? {
        BlockMover.move(in: md, selection: selection, direction: direction, limit: limit)
            .map { (md as NSString).replacingCharacters(in: $0.range, with: $0.text) }
    }

    /// What a press would move and pass, as text (nil neighbour: it nudges).
    private func planned(_ md: String, _ selection: NSRange, _ direction: BlockMover.Direction,
                         limit: NSRange? = nil) -> (units: String, neighbour: String?)? {
        let ns = md as NSString
        guard let p = BlockMover.plan(BlockMap(ns), selection: selection, direction: direction, limit: limit) else { return nil }
        return (ns.substring(with: p.units), p.neighbour.map { ns.substring(with: $0) })
    }

    func testAHeadingCarriesItsSectionPastTheSectionBesideIt() {
        let md = "# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n"
        let swapped = "# B\n\nbeta\n\n# A\n\nalpha\n\n## A1\n\ndeep\n"
        let up = moved(md, "# B", .up)
        XCTAssertEqual(up?.text, swapped, "B passes all of A, its subsection too")
        XCTAssertEqual(up?.move.selection, NSRange(location: 0, length: 0), "the caret stays on the heading")
        XCTAssertEqual(up?.move.oldMoved, NSRange(location: 25, length: 9), "the moved blocks are all of B")
        XCTAssertEqual(up?.move.oldNeighbour, NSRange(location: 0, length: 23), "and the passed block all of A")
        XCTAssertEqual(moved(md, "# A", .down)?.text, swapped, "A passes all of B")
        // Deeper down, sections trade places the same way under their parent.
        let deep = "# P\n\nintro\n\n## One\n\n1\n\n### One.a\n\n1a\n\n## Two\n\n2\n\n# Q\n"
        let traded = "# P\n\nintro\n\n## Two\n\n2\n\n## One\n\n1\n\n### One.a\n\n1a\n\n# Q\n"
        XCTAssertEqual(moved(deep, "## Two", .up)?.text, traded)
        XCTAssertEqual(moved(deep, "## One", .down)?.text, traded)
        // A caret anywhere on the heading's line moves it; anything else still passes a heading as its line.
        XCTAssertEqual(moved(md, NSRange(location: 27, length: 0), .up)?.text, swapped)
        XCTAssertEqual(moved(md, "beta", .up)?.text, "# A\n\nalpha\n\n## A1\n\ndeep\n\nbeta\n\n# B\n", "a paragraph steps out of its section")
    }

    func testASectionNudgesWhereNoSectionOfItsLevelIsBesideIt() {
        let md = "intro\n\n# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n"
        // Its parent's own text above it (it never passes that alone), and no section before its parent to cross
        // into: A is the first on the page. (Since the user chose crossing, the parent's text alone doesn't stop it.)
        XCTAssertNil(moved(md, "## A1", .up))
        XCTAssertEqual(planned(md, selection(md, "## A1"), .up)?.units, "## A1\n\ndeep", "it nudges whole")
        XCTAssertNotNil(planned(md, selection(md, "## A1"), .up))
        XCTAssertNil(planned(md, selection(md, "## A1"), .up)?.neighbour)
        // Below it, its parent's next sibling: it crosses into B, after B's own text. (It nudged here before; the
        // user chose crossing into the neighbouring parent, as Workflowy does.)
        XCTAssertEqual(moved(md, "## A1", .down)?.text, "intro\n\n# A\n\nalpha\n\n# B\n\nbeta\n\n## A1\n\ndeep\n")
        // A heading above its parent's level below it: no sibling of the parent there, so it nudges (it would leave Part).
        XCTAssertNil(moved("# Part\n\n## A\n\n### A1\n\n# Next\n", "### A1", .down))
        // The page's own text before its first heading, and the page's end.
        XCTAssertNil(moved(md, "# A", .up))
        XCTAssertEqual(planned(md, selection(md, "# A"), .up)?.units, "# A\n\nalpha\n\n## A1\n\ndeep")
        XCTAssertNil(moved(md, "# B", .down))
        // A deeper section before the first of its level (a skipped level) is no sibling: both nudge.
        let skipped = "# P\n\n### X\n\nx\n\n## Y\n\ny\n"
        XCTAssertNil(moved(skipped, "## Y", .up))
        XCTAssertNil(moved(skipped, "### X", .down))
        // The page's text still passes a heading as its line, stepping into its section.
        XCTAssertEqual(moved(md, "intro", .down)?.text, "# A\n\nintro\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n")
    }

    func testASelectionMovesTheSectionsItTouchesOnce() {
        let md = "# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n\n# C\n\ngamma\n"
        let ab = "# C\n\ngamma\n\n# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n"
        XCTAssertEqual(moved(md, span(md, "alpha", "# B"), .down)?.text, ab, "A's text and B's heading: A and B move, past C")
        XCTAssertEqual(moved(md, span(md, "## A1", "# B"), .down)?.text, ab, "a subsection and the next section: A and B")
        XCTAssertEqual(moved(md, span(md, "# B", "# C"), .up)?.text, "# B\n\nbeta\n\n# C\n\ngamma\n\n# A\n\nalpha\n\n## A1\n\ndeep\n",
                       "two headings: their sections pass A")
        XCTAssertEqual(moved(md, span(md, "alpha", "## A1"), .down)?.text, "# B\n\nbeta\n\n# A\n\nalpha\n\n## A1\n\ndeep\n\n# C\n\ngamma\n",
                       "a section's own text and its subsection: the section moves")
        XCTAssertEqual(moved(md, span(md, "beta", "gamma"), .up)?.text, "# B\n\nbeta\n\n# C\n\ngamma\n\n# A\n\nalpha\n\n## A1\n\ndeep\n",
                       "B's text and C's: B and C")
        // Only the page holds its own text and a section: they nudge.
        let intro = "intro\n\n# A\n\nalpha\n\n# B\n\nbeta\n"
        XCTAssertNil(moved(intro, span(intro, "intro", "# A"), .down))
        XCTAssertEqual(planned(intro, span(intro, "intro", "# A"), .down)?.units, "intro\n\n# A\n\nalpha")
        // Sections at two levels under one parent (a skipped level) nudge.
        let mixed = "# P\n\n### X\n\nx\n\n## Y\n\ny\n\n## Z\n\nz\n"
        XCTAssertNil(moved(mixed, span(mixed, "### X", "## Y"), .down))
    }

    func testSectionsKeepTheBlankLinesWhereTheyAre() {
        XCTAssertEqual(moved("## A\ntext\n## B\nbee\n", "## A", .down)?.text, "## B\nbee\n## A\ntext\n", "none are added")
        XCTAssertEqual(moved("Intro\n## A\ntext\n## B\nbee", "## B", .up)?.text, "Intro\n## B\nbee\n## A\ntext")
        XCTAssertEqual(moved("# A\n\nalpha\n\n\n# B\nbeta\n\n", "# B", .up)?.text, "# B\nbeta\n\n\n# A\n\nalpha\n\n")
    }

    func testAFoldedHeadingMovesItsSectionLikeAnUnfoldedOne() {
        let md = "# A\n\nalpha\n\n## A1\n\ndeep\n\n# B\n\nbeta\n"
        let a1 = 12
        let swapped = "# B\n\nbeta\n\n# A\n\nalpha\n\n## A1\n\ndeep\n"
        XCTAssertEqual(moved(md, "# B", .up, folded: [a1])?.text, swapped, "past a section with a folded subsection")
        let down = moved(md, "# A", .down, folded: [0, a1])
        XCTAssertEqual(down?.text, swapped, "a folded section and its folded subsection")
        XCTAssertEqual(down?.move.map(a1), 23, "the subsection's fold follows it")
        XCTAssertNil(moved(md, "## A1", .up, folded: [a1]), "a folded subsection nudges where an unfolded one does")
    }

    func testInAZoomedSectionSectionsKeepInsideIt() {
        let md = "intro\n\n# A\n\nalpha\n\n## A1\n\none\n\n## A2\n\ntwo\n\n# B\n\nbeta\n"
        let ns = md as NSString
        let heading = ns.lineRange(for: NSRange(location: ns.range(of: "# A").location, length: 0))
        let limit = NSRange(location: NSMaxRange(heading), length: ns.range(of: "# B").location - NSMaxRange(heading))
        XCTAssertEqual(moved(md, selection(md, "## A2"), .up, limit: limit), "intro\n\n# A\n\nalpha\n\n## A2\n\ntwo\n\n## A1\n\none\n\n# B\n\nbeta\n")
        XCTAssertNil(moved(md, selection(md, "## A1"), .up, limit: limit))
        XCTAssertNil(moved(md, selection(md, "## A2"), .down, limit: limit))
        // On the page, A2 crosses into B (the user's rule since this test was written): the zoom is what stops it.
        XCTAssertEqual(moved(md, "## A2", .down)?.text, "intro\n\n# A\n\nalpha\n\n## A1\n\none\n\n# B\n\nbeta\n\n## A2\n\ntwo\n")
        // The section's own text and a subsection: on the page the section moves; zoomed into it, it nudges.
        let both = span(md, "alpha", "## A1")
        XCTAssertEqual(moved(md, both, .down)?.text, "intro\n\n# B\n\nbeta\n\n# A\n\nalpha\n\n## A1\n\none\n\n## A2\n\ntwo\n")
        XCTAssertNil(moved(md, both, .down, limit: limit))
        XCTAssertEqual(planned(md, both, .down, limit: limit)?.units, "alpha\n\n## A1\n\none")
        XCTAssertNil(planned(md, both, .down, limit: limit)?.neighbour)
        // The zoomed heading is outside what shows: nothing moves or nudges.
        XCTAssertNil(planned(md, selection(md, "# A"), .down, limit: limit))
    }

    /// Under a zoomed list item a `#` line is text on that page (no heading there): it moves as its line, as before.
    func testUnderAZoomedItemAHashLineMovesAsItsLine() {
        let md = "- item\n    # note\n\n    text\n\n    more\n- other\n"
        let ns = md as NSString
        let start = NSMaxRange(ns.lineRange(for: NSRange(location: 0, length: 0)))
        let nested = BlockMover.Nested(ns, lines: NSRange(location: start, length: ns.range(of: "- other").location - start), columns: 4)
        let m = nested.move(selection: selection(md, "# note"), direction: .down)
        XCTAssertEqual(m.map { ns.replacingCharacters(in: $0.range, with: $0.text) }, "- item\n    text\n\n    # note\n\n    more\n- other\n")
    }
}

extension BlockMoveEditorTests {
    /// Boards keep their views and what they had collapsed when they move, told apart by where their lines
    /// go when two are written alike (they were found by their text, so the first went to the first written so).
    func testTwoBoardsWrittenAlikeKeepTheirViewsWhenTheySwap() {
        let board = "<!-- board -->\n- Todo\n    - card\n- Doing\n    - x\n"
        let md = board + "\n" + board + "\nafter\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.6)
        let tv = e.tv
        guard let first = tv.boardViews.first, let b = first.controller.board, tv.boardViews.count == 2 else { return XCTFail("no boards") }
        first.controller.toggleCollapsed(b.columns[1].title.uid)
        e.spin(0.4)
        let views = tv.boardViews.map(ObjectIdentifier.init), memory = tv.boardMemory
        XCTAssertEqual(memory, [BoardMemory(collapsedColumns: ["Doing"]), BoardMemory()])
        tv.selectBoard(at: 0)
        XCTAssertTrue(step(e) { tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(tv.selectedRange().location, (board as NSString).length + 1, "the moved board is the second now")
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views.reversed(), "its view goes with it")
        XCTAssertEqual(tv.boardMemory, memory.reversed(), "with what it had collapsed")
        tv.undoManager!.undo()
        tv.finishOutlineMotion()
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views, "undo puts them back")
        XCTAssertEqual(tv.boardMemory, memory)
    }

    /// Boards inside a moved section go with it, two written alike too.
    func testBoardsInAMovedSectionKeepTheirViews() {
        let board = "<!-- board -->\n- Todo\n    - card\n- Doing\n    - x\n"
        let md = "# A\n\n" + board + "\n# B\n\n" + board
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.6)
        let tv = e.tv
        guard let first = tv.boardViews.first, let b = first.controller.board, tv.boardViews.count == 2 else { return XCTFail("no boards") }
        first.controller.toggleCollapsed(b.columns[1].title.uid)
        e.spin(0.4)
        let views = tv.boardViews.map(ObjectIdentifier.init), memory = tv.boardMemory
        XCTAssertEqual(memory, [BoardMemory(collapsedColumns: ["Doing"]), BoardMemory()])
        e.caret(at: at("# B", in: e))
        XCTAssertTrue(step(e) { tv.moveBlocks(.up) })
        XCTAssertEqual(e.text, "# B\n\n" + board + "\n# A\n\n" + board)
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views.reversed(), "each board goes with its section")
        XCTAssertEqual(tv.boardMemory, memory.reversed(), "with what it had collapsed")
        tv.undoManager!.undo()
        tv.finishOutlineMotion()
        XCTAssertEqual(e.text, md)
        XCTAssertEqual(tv.boardViews.map(ObjectIdentifier.init), views, "undo puts them back")
        XCTAssertEqual(tv.boardMemory, memory)
    }

    /// A block taller than the window stays where it is while its first line shows (it went to the top
    /// before, scrolling the page by what it passed); scrolled off above, its top comes to the top.
    func testATallBlockStaysPutWhileItsFirstLineShows() {
        let long = (1...40).map { "Line \($0) of a long stretch, with words enough to fill most of the line." }.joined(separator: "\n\n")
        let code = "```\n" + (1...90).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        for (md, caret) in [("intro\n\n# A\n\n" + long + "\n\n# B\n\nbeta\n", "# A"), ("intro\n\n" + code + "\n\nshort\n", "```")] {
            let e = LiveEditor(md)
            defer { e.close() }
            e.spin(0.3)
            let tv = e.tv
            e.caret(at: at(caret, in: e))
            let y = tv.visibleRect.minY
            XCTAssertTrue(step(e) { tv.moveBlocks(.down) })
            XCTAssertGreaterThan(tv.band(NSRange(location: at(caret, in: e), length: 1)).minY, 60, "\(caret) moved down")
            XCTAssertEqual(tv.visibleRect.minY, y, "\(caret): its first line still shows, so the page stays")
            // Scrolled so its first line is out of sight above, it comes to the top as it moves back up.
            let scroll = tv.enclosingScrollView!
            scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: tv.band(NSRange(location: at(caret, in: e), length: 1)).minY + 300))
            scroll.reflectScrolledClipView(scroll.contentView)
            e.spin(0.1)
            XCTAssertTrue(step(e) { tv.moveBlocks(.up) })
            let top = tv.band(NSRange(location: at(caret, in: e), length: 1)).minY
            XCTAssertTrue(tv.visibleRect.minY <= top && top < tv.visibleRect.minY + 60, "\(caret): its top shows at the top")
        }
    }
}

// MARK: Tall sections on film

extension BlockMoveFilmTests {
    /// Paragraphs, each a block of a line or so.
    static func paragraphs(_ word: String, _ n: Int) -> String {
        (1...n).map { "\(word) paragraph \($0), with words enough in it to run most of the way across." }.joined(separator: "\n\n")
    }

    /// One press on a long page, filmed (see `MoveFilm.tall`): its first frame is the page as it was and its
    /// last the page as it is, to the pixel, and no frame between shows a stretch of bare page taller than the
    /// page's own and the room a short section leaves behind it while the one it passes is on its way (200 pt:
    /// what a bitmap holding too little leaves is most of a window); `scrolls` says whether the page moves,
    /// `moves` whether the blocks do (or only nudge).
    func assertTallMoveFilms(_ md: String, caret: String, _ dir: BlockMover.Direction, scrollTo: String? = nil, above: CGFloat = 0,
                             scrolls: Bool, moves: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        let r = MoveFilm.tall(md, caret: caret, dir, scrollTo: scrollTo, above: above)
        let tag = "\(caret) \(dir)"
        XCTAssertEqual(r.moved, moves, "\(tag) moves, or nudges", file: file, line: line)
        XCTAssertEqual(r.start, 0, "\(tag): the first frame is the page as it was", file: file, line: line)
        XCTAssertEqual(r.end, 0, "\(tag): the last frame is the page as it is", file: file, line: line)
        XCTAssertLessThan(r.gap, r.page + 200, "\(tag): a frame shows \(r.gap) pt of bare page (the page's own: \(r.page) pt)", file: file, line: line)
        XCTAssertEqual(abs(r.scrolled) > 0.5, scrolls, "\(tag): scrolled \(r.scrolled)", file: file, line: line)
    }

    /// A section taller than the window passes a short one, and the short one passes it, coming from out of
    /// sight; at the page's text above it, it nudges.
    func testATallSectionSlidesWithoutAJump() {
        let md = "Opening paragraph.\n\n# A\n\n" + Self.paragraphs("Long", 30) + "\n\n# B\n\nA short section.\n\n# C\n\n"
            + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(md, caret: "# A", .down, scrolls: false)
        assertTallMoveFilms(md, caret: "# B", .up, scrolls: false)
        assertTallMoveFilms(md, caret: "# A", .up, scrolls: false, moves: false)
    }

    /// A short section passing one screens tall glides the page the whole way (cut short once, where it goes
    /// fastest); a tall one partly scrolled off above comes to the top as it moves.
    func testAShortSectionPassingATallOneGlidesTheWholeWay() {
        let md = "Opening paragraph.\n\n# A\n\n" + Self.paragraphs("Long", 80) + "\n\n# B\n\nA short section.\n\n# C\n\n"
            + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(md, caret: "# B", .up, scrollTo: "# B", above: 300, scrolls: true)
        assertTallMoveFilms(md, caret: "# A", .down, scrollTo: "Long paragraph 5,", scrolls: true)
    }

    /// A paragraph passing code three windows tall: the page glides screens away. (The glide was cut to a
    /// window's height before, so the page jumped at the press.)
    func testAParagraphPassingTallCodeGlides() {
        let code = "```\n" + (1...150).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        let md = Self.paragraphs("Opening", 4) + "\n\nThe paragraph that moves.\n\n" + code + "\n\n" + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(md, caret: "The paragraph that moves", .down, scrolls: true)
        let moved = Self.paragraphs("Opening", 4) + "\n\n" + code + "\n\nThe paragraph that moves.\n\n" + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(moved, caret: "The paragraph that moves", .up, scrollTo: "The paragraph that moves", above: 300, scrolls: true)
    }
}

extension MoveFilm {
    /// One press on a long page (the caret at `caret`, the line holding `scrollTo` scrolled to `above` below the
    /// top), filmed every other frame: the pixels its first frame differs by from the page before and its last
    /// from the page after; how far the page scrolled; and the tallest stretch of rows of nothing but page
    /// colour in any frame, and on the page before or after (points).
    static func tall(_ md: String, caret: String, _ dir: BlockMover.Direction, scrollTo: String?, above: CGFloat)
        -> (moved: Bool, start: Int, end: Int, scrolled: CGFloat, gap: CGFloat, page: CGFloat) {
        let e = LiveEditor(md)
        defer { e.close() }
        e.window.appearance = NSAppearance(named: .aqua)
        e.spin(0.3)
        let tv = e.tv
        let ns = md as NSString
        e.caret(at: ns.range(of: caret).location)
        e.spin(0.05)
        if let scrollTo, let scroll = tv.enclosingScrollView {
            let scale = tv.window?.backingScaleFactor ?? 2
            let y = ((tv.caretRect(at: ns.range(of: scrollTo).location).minY - above) * scale).rounded() / scale
            scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(0, y)))
            scroll.reflectScrolledClipView(scroll.contentView)
            e.spin(0.1)
        }
        let visB = tv.visibleRect
        let before = MoveFilm(tv).frame(at: 0, rect: visB)
        let moved = tv.moveBlocks(dir)
        let visA = tv.visibleRect
        let film = MoveFilm(tv)
        let first = film.frame(at: 0.001, rect: visA)
        var gap: CGFloat = 0
        for k in stride(from: 1, through: 150, by: 2) {
            gap = max(gap, bare(film.frame(at: Double(k) / MoveSpring.rate + 0.001, rect: visA, washes: false), tv))
        }
        let last = film.frame(at: 3, rect: visA)
        tv.finishOutlineMotion()
        e.spin(0.1)
        let after = MoveFilm(tv).frame(at: 0, rect: visA)
        return (moved, diff(first, before), diff(last, after), visA.minY - visB.minY, gap, max(bare(before, tv), bare(after, tv)))
    }

    /// The tallest stretch of rows of nothing but page colour in `image` (the page in the visible rect), in points.
    static func bare(_ image: CGImage, _ tv: TypeTextView) -> CGFloat {
        let ctx = context(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let paper = context(1, 1)
        paper.setFillColor(tv.pageColor)
        paper.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = paper.data!.assumingMemoryBound(to: UInt8.self)
        let (r, g, b) = (Int(p[0]), Int(p[1]), Int(p[2]))
        var run = 0, best = 0
        for y in 0..<image.height {
            var empty = true
            var x = 0
            while x < image.width {
                let i = (y * image.width + x) * 4
                if abs(Int(px[i]) - r) > 8 || abs(Int(px[i + 1]) - g) > 8 || abs(Int(px[i + 2]) - b) > 8 { empty = false; break }
                x += 2
            }
            run = empty ? run + 1 : 0
            best = max(best, run)
        }
        return CGFloat(best) * tv.visibleRect.width / CGFloat(image.width)
    }
}

// MARK: - Crossing into the parent's sibling

/// The user's decision after 8b6f80c (where a section nudged at the edge of its parent): at the first or last
/// subsection of its parent, a section crosses into the parent's sibling, as Workflowy moves an item. Down, it
/// becomes the first subsection of the parent's next sibling, after that one's own text; up, the last subsection
/// of the parent's previous sibling, after everything in it, passing its own parent's heading and text as one.
/// It keeps its level, and nudges where there is no such sibling or the crossing would skip a level.
extension BlockMoveModelTests {
    /// `md` moved with the caret at `at`, `direction`, is `expected`; the move back from there gives `md` again,
    /// byte for byte.
    private func assertCrosses(_ md: String, _ at: String, _ direction: BlockMover.Direction, _ expected: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        guard let there = moved(md, at, direction) else { return XCTFail("\(at) \(direction) nudged", file: file, line: line) }
        XCTAssertEqual(there.text, expected, "\(at) \(direction)", file: file, line: line)
        let back: BlockMover.Direction = direction == .up ? .down : .up
        let returned = BlockMover.move(in: there.text, selection: there.move.selection, direction: back)
            .map { (there.text as NSString).replacingCharacters(in: $0.range, with: $0.text) }
        XCTAssertEqual(returned, md, "\(at) \(back) puts it back exactly", file: file, line: line)
    }

    func testTheLastSubsectionCrossesIntoTheNextParentAndBack() {
        // The user's example: Chapter 2's own text stays with it, under its heading.
        let md = "# Chapter 1\n\n## First\n\n## Last\n\n# Chapter 2\n\nintro 2\n\n## Other\n"
        let crossed = "# Chapter 1\n\n## First\n\n# Chapter 2\n\nintro 2\n\n## Last\n\n## Other\n"
        assertCrosses(md, "## Last", .down, crossed)
        assertCrosses(crossed, "## Last", .up, md)
        let ns = md as NSString
        guard let down = moved(md, "## Last", .down)?.move, let up = moved(crossed, "## Last", .up)?.move else {
            return XCTFail("it nudged")
        }
        XCTAssertEqual(ns.substring(with: down.oldMoved), "## Last")
        XCTAssertEqual(ns.substring(with: down.oldNeighbour), "# Chapter 2\n\nintro 2", "it passes the next chapter's heading and text, as one")
        XCTAssertEqual(down.selection, NSRange(location: (crossed as NSString).range(of: "## Last").location, length: 0),
                       "the caret stays on its heading")
        XCTAssertEqual((crossed as NSString).substring(with: up.oldNeighbour), "# Chapter 2\n\nintro 2",
                       "up, it passes its own parent's heading and text, as one")
    }

    func testCrossingKeepsEveryBlankLineWhereItIs() {
        let cases: [(String, String, BlockMover.Direction, String)] = [
            // Written tight, as the user writes headings.
            ("# Chapter 1\n## First\n## Last\nlast\n# Chapter 2\nintro 2\n## Other\n", "## Last", .down,
             "# Chapter 1\n## First\n# Chapter 2\nintro 2\n## Last\nlast\n## Other\n"),
            // Runs of blank lines, each kept where it is.
            ("# Chapter 1\n\n\n## Last\n\nlast\n\n\n\n# Chapter 2\n\n\nintro 2\n\nmore\n\n\n## Other\n\n\n", "## Last", .down,
             "# Chapter 1\n\n\n# Chapter 2\n\n\nintro 2\n\nmore\n\n\n\n## Last\n\nlast\n\n\n## Other\n\n\n"),
            // At the page's end, without a last newline, into a chapter with no subsections.
            ("# A\n## A1\ntext\n# B\nbeta", "## A1", .down, "# A\n# B\nbeta\n## A1\ntext"),
            // A section carrying its own subsection, into a chapter with no text of its own.
            ("# Chapter 1\n\n## Last\n\n### Deep\n\ndeep\n\n# Chapter 2\n\n## Other\n", "## Last", .down,
             "# Chapter 1\n\n# Chapter 2\n\n## Last\n\n### Deep\n\ndeep\n\n## Other\n"),
            // One level deeper, under the same book.
            ("# Book\n\n## Part 1\n\n### a\n\n### b\n\n## Part 2\n\n### c\n", "### b", .down,
             "# Book\n\n## Part 1\n\n### a\n\n## Part 2\n\n### b\n\n### c\n"),
            // Up from a parent with no text of its own, into one with no subsections.
            ("# A\n\nalpha\n\n# B\n\n## B1\n\nb1\n", "## B1", .up, "# A\n\nalpha\n\n## B1\n\nb1\n\n# B\n"),
            // Up past the parent's heading and a long text of its own, after everything in the previous chapter.
            ("# A\n\n## A1\n\n### A1a\n\nx\n\n# B\n\nb one\n\n- b two\n- b three\n\n## B1\n\nb1\n\n## B2\n", "## B1", .up,
             "# A\n\n## A1\n\n### A1a\n\nx\n\n## B1\n\nb1\n\n# B\n\nb one\n\n- b two\n- b three\n\n## B2\n"),
        ]
        for (md, at, direction, expected) in cases { assertCrosses(md, at, direction, expected) }
    }

    func testSelectedSiblingSectionsCrossTogether() {
        let md = "# Chapter 1\n\n## One\n\n## Two\n\ntwo\n\n## Three\n\n# Chapter 2\n\nintro 2\n\n## Other\n"
        let crossed = "# Chapter 1\n\n## One\n\n# Chapter 2\n\nintro 2\n\n## Two\n\ntwo\n\n## Three\n\n## Other\n"
        let down = moved(md, span(md, "## Two", "## Three"), .down)
        XCTAssertEqual(down?.text, crossed, "Two and Three cross into Chapter 2 together")
        XCTAssertEqual(down.map { ($0.text as NSString).substring(with: $0.move.selection) }, "## Two\n\ntwo\n\n## Three", "and stay selected")
        let up = down.flatMap { moved($0.text, $0.move.selection, .up) }
        XCTAssertEqual(up?.text, md, "and back, byte for byte")
        // A selection from inside the first to inside the last lifts to both sections, as before.
        XCTAssertEqual(moved(md, span(md, "two", "## Three"), .down)?.text, crossed)
    }

    func testCrossingNudgesWhereThereIsNoParentBesideIt() {
        // The first chapter on the page (the page's own text above it) and the last.
        let md = "intro\n\n# A\n\nalpha\n\n## A1\n\n# B\n\n## B1\n\nend\n"
        XCTAssertNil(moved(md, "## A1", .up), "A is the first chapter: A1 nudges")
        XCTAssertNil(moved(md, "## B1", .down), "B is the last: B1 nudges")
        XCTAssertEqual(planned(md, selection(md, "## B1"), .down)?.units, "## B1\n\nend", "whole")
        XCTAssertNil(planned(md, selection(md, "## B1"), .down)?.neighbour)
        // A heading above the parent's level next to the parent: no sibling of it under the same heading.
        let parts = "# Part 1\n\n## A\n\n### A1\n\n# Part 2\n\n## B\n\n### B1\n"
        XCTAssertNil(moved(parts, "### A1", .down), "A is last in Part 1: A1 never leaves it")
        XCTAssertNil(moved(parts, "### B1", .up), "B is first in Part 2: B1 never leaves it")
        // A top-level section has no parent to cross out of.
        XCTAssertNil(moved(md, "# A", .up))
        XCTAssertNil(moved(md, "# B", .down))
    }

    /// A crossing with a skipped level at either end nudges. Where it lands, the section would sit beside a subsection
    /// at another level, and take it in, go into it or sit deeper than its next sibling; where it leaves one at
    /// another level, it couldn't cross back. Its level never changes.
    func testCrossingNudgesRatherThanSkipALevel() {
        XCTAssertNil(moved("# A\n\n## A1\n\n# B\n\nintro\n\n### odd\n\n## B1\n", "## A1", .down), "it would take in B's ### odd")
        XCTAssertNil(moved("# A\n\n### a\n\n# B\n\n## B1\n", "### a", .down), "it would sit deeper than B1, its next sibling")
        // A deeper section before it is passed as it is, there and back (the review: else a section could be held).
        assertCrosses("# A\n\n### odd\n\n# B\n\n## B1\n", "## B1", .up, "# A\n\n### odd\n\n## B1\n\n# B\n")
        XCTAssertNil(moved("# A\n\n## A1\n\n# B\n\n### b\n", "### b", .up), "it would go into A1")
        // Under its parent, a deeper section before its first sibling isn't its sibling (as before): it nudges.
        let skipped = "# P\n\n### X\n\nx\n\n## Y\n\ny\n\n# Q\n\n## Z\n"
        XCTAssertNil(moved(skipped, "### X", .down), "Y, not X, is P's last subsection")
        XCTAssertNil(moved(skipped, "## Y", .up), "X, not Y, is P's first")
        assertCrosses(skipped, "## Y", .down, "# P\n\n### X\n\nx\n\n# Q\n\n## Y\n\ny\n\n## Z\n")
        // Beside subsections at its own level, or where there are none, nothing skips that didn't before.
        assertCrosses("# A\n\n### a\n\n# B\n\n### b\n", "### a", .down, "# A\n\n# B\n\n### a\n\n### b\n")
        assertCrosses("# A\n\n### a\n\n# B\n\nbeta\n", "### a", .down, "# A\n\n# B\n\nbeta\n\n### a\n")
        assertCrosses(skipped, "## Z", .up, "# P\n\n### X\n\nx\n\n## Y\n\ny\n\n## Z\n\n# Q\n")
    }

    /// The review: nothing trades places with code or a comment left open at the page's end. What went
    /// after it would become code (or hidden), and moved up it would take in what came after it: it nudges.
    func testNothingTradesPlacesWithAnUnclosedFenceAtThePagesEnd() {
        let open = "# A\n\na\n\n# T\n\n```\ncode\n"
        XCTAssertNil(moved("# P\n\n## B\n\nb\n\n# T\n\n```\ncode\n", "## B", .down), "crossing into it")
        XCTAssertNil(moved(open, "# A", .down), "passing it")
        XCTAssertNil(moved(open, "# T", .up), "taken up past a section, it would take that in")
        XCTAssertNil(moved("para\n\n```\ncode\n", "para", .down))
        XCTAssertNil(moved("para\n\n```\ncode\n", "code", .up))
        XCTAssertNil(moved("para\n\n<!-- open\nhidden\n", "para", .down))
        // Closed, they trade places as before.
        XCTAssertEqual(moved("para\n\n```\ncode\n```\n", "para", .down)?.text, "```\ncode\n```\n\npara\n")
        XCTAssertNotNil(moved("# A\n\na\n\n# T\n\n```\ncode\n```\n", "# A", .down))
        XCTAssertNotNil(moved("para\n\n<!-- closed -->\n", "para", .down))
    }

    func testAFoldedSectionCrossesLikeAnUnfoldedOne() {
        let md = "# Chapter 1\n\n## Last\n\nlast\n\n### Deep\n\ndeep\n\n# Chapter 2\n\nintro 2\n\n## Other\n"
        let crossed = "# Chapter 1\n\n# Chapter 2\n\nintro 2\n\n## Last\n\nlast\n\n### Deep\n\ndeep\n\n## Other\n"
        let ns = md as NSString, cs = crossed as NSString
        let last = ns.range(of: "## Last").location, deep = ns.range(of: "### Deep").location
        for folded in [Set([last]), [deep], [last, deep]] {
            guard let down = moved(md, "## Last", .down, folded: folded) else { XCTFail("folded \(folded) nudged"); continue }
            XCTAssertEqual(down.text, crossed, "folded \(folded)")
            XCTAssertEqual(down.move.map(last), cs.range(of: "## Last").location, "its fold follows it")
            XCTAssertEqual(down.move.map(deep), cs.range(of: "### Deep").location, "and the one inside it")
            let back = moved(crossed, NSRange(location: cs.range(of: "## Last").location, length: 0), .up,
                             folded: Set(folded.map { down.move.map($0) }))
            XCTAssertEqual(back?.text, md, "folded \(folded), back up")
        }
        // A folded parent beside it is passed as its heading and text all the same (its fold opens in the editor).
        let chapter2 = ns.range(of: "# Chapter 2").location
        XCTAssertEqual(moved(md, "## Last", .down, folded: [chapter2])?.text, crossed)
    }

    func testInAZoomedSectionCrossingKeepsInsideIt() {
        let md = "intro\n\n# Book\n\n## Part 1\n\n### a\n\n### b\n\n## Part 2\n\ntext 2\n\n### c\n\n# Other\n"
        let ns = md as NSString
        let heading = ns.lineRange(for: NSRange(location: ns.range(of: "# Book").location, length: 0))
        let limit = NSRange(location: NSMaxRange(heading), length: ns.range(of: "# Other").location - NSMaxRange(heading))
        // Inside the zoom, a sub-subsection crosses between its subsections.
        let crossed = "intro\n\n# Book\n\n## Part 1\n\n### a\n\n## Part 2\n\ntext 2\n\n### b\n\n### c\n\n# Other\n"
        XCTAssertEqual(moved(md, selection(md, "### b"), .down, limit: limit), crossed)
        XCTAssertEqual(moved(crossed, selection(crossed, "### b"), .up, limit: limit), md)
        // A subsection never crosses out of the zoomed section; on the page, Part 2 crosses into Other.
        XCTAssertNil(moved(md, selection(md, "## Part 2"), .down, limit: limit))
        XCTAssertEqual(moved(md, "## Part 2", .down)?.text, "intro\n\n# Book\n\n## Part 1\n\n### a\n\n### b\n\n# Other\n\n## Part 2\n\ntext 2\n\n### c\n")
        XCTAssertNil(moved(md, selection(md, "## Part 1"), .up, limit: limit))
        XCTAssertEqual(planned(md, selection(md, "## Part 1"), .up, limit: limit)?.units, "## Part 1\n\n### a\n\n### b", "it nudges whole")
    }

    /// Paragraphs and list items still pass a heading as its line, stepping into or out of its section.
    func testParagraphsAndListsStillPassHeadingsAsLines() {
        let md = "# Chapter 1\n\n## Last\n\nlast text\n\n- a\n- b\n\n# Chapter 2\n\nintro 2\n\n## Other\n"
        XCTAssertEqual(moved(md, "- a", length: 7, .down)?.text, "# Chapter 1\n\n## Last\n\nlast text\n\n# Chapter 2\n\n- a\n- b\n\nintro 2\n\n## Other\n",
                       "the whole list passes Chapter 2's heading line")
        XCTAssertEqual(moved(md, "intro 2", .up)?.text, "# Chapter 1\n\n## Last\n\nlast text\n\n- a\n- b\n\nintro 2\n\n# Chapter 2\n\n## Other\n",
                       "a chapter's text passes its heading line")
        XCTAssertEqual(moved(md, "last text", .down)?.text, "# Chapter 1\n\n## Last\n\n- a\n- b\n\nlast text\n\n# Chapter 2\n\nintro 2\n\n## Other\n")
        XCTAssertNil(moved(md, "- b", .down), "the last item stays in its list")
        XCTAssertNil(moved(md, "- a", .up), "and the first")
    }
}

// MARK: Crossing in the editor

extension BlockMoveEditorTests {
    private func settled(_ md: String) -> LiveEditor {
        let e = LiveEditor(md)
        e.spin(0.5)   // LiveEditor binds `.constant(text)`: an edit before its first update would be put back
        return e
    }

    /// What each fold hides, in order of the folds.
    private func hides(_ e: LiveEditor) -> [String] {
        e.tv.outlining.folds.sorted().map { a in e.tv.foldedRange(at: a).map { (e.text as NSString).substring(with: $0) } ?? "?" }
    }

    /// A crossing section carries its folds closed, hiding the same lines; undo and redo are one step each.
    func testASectionCrossesWithItsFoldsAndUndoesInOneStep() {
        let md = "# Chapter 1\n\n## First\n\none\n\n## Last\n\n- item\n    - child\n\n### Deep\n\ndeep text\n\n# Chapter 2\n\nintro 2\n\n## Other\n\nother\n"
        let crossed = "# Chapter 1\n\n## First\n\none\n\n# Chapter 2\n\nintro 2\n\n## Last\n\n- item\n    - child\n\n### Deep\n\ndeep text\n\n## Other\n\nother\n"
        let e = settled(md)
        defer { e.close() }
        let tv = e.tv, um = tv.undoManager!
        tv.fold(at("- item", in: e), animated: false)
        tv.fold(at("### Deep", in: e), animated: false)
        e.spin(0.1)
        let hidden = hides(e)
        XCTAssertEqual(hidden, ["    - child\n", "\ndeep text\n"])
        e.caret(at: at("## Last", in: e))
        let offset = tv.selectedRange().location - at("## Last", in: e)
        XCTAssertTrue(step(e) { tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, crossed)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: at("## Last", in: e) + offset, length: 0), "the caret stays on its heading")
        XCTAssertEqual(tv.outlining.folds, [at("- item", in: e), at("### Deep", in: e)], "both folds stay closed")
        XCTAssertEqual(hides(e), hidden, "hiding the same lines")
        XCTAssertFalse(tv.isCollapsed(at("intro 2", in: e)))
        XCTAssertFalse(tv.isCollapsed(at("## Last", in: e)))
        um.undo(); tv.finishOutlineMotion()
        XCTAssertEqual(e.text, md, "one undo")
        XCTAssertEqual(tv.outlining.folds, [at("- item", in: e), at("### Deep", in: e)])
        XCTAssertEqual(hides(e), hidden)
        um.redo(); tv.finishOutlineMotion()
        XCTAssertEqual(e.text, crossed, "one redo")
        XCTAssertEqual(hides(e), hidden)
        // Folded itself, it crosses back up, its folds inside it as they were.
        tv.fold(at("## Last", in: e), animated: false)
        e.spin(0.1)
        e.caret(at: at("## Last", in: e))
        XCTAssertTrue(step(e) { tv.moveBlocks(.up) })
        XCTAssertEqual(e.text, md, "back, byte for byte")
        XCTAssertTrue(tv.isFolded(at("## Last", in: e)), "still folded")
        XCTAssertEqual(tv.outlining.folds, [at("## Last", in: e), at("- item", in: e), at("### Deep", in: e)])
        XCTAssertTrue(tv.isCollapsed(at("deep text", in: e)))
        XCTAssertFalse(tv.isCollapsed(at("## First", in: e)))
        um.undo(); tv.finishOutlineMotion()
        XCTAssertEqual(e.text, crossed)
        XCTAssertTrue(tv.isFolded(at("## Last", in: e)))
    }

    /// Crossing into a folded chapter opens it, so the section stays in sight; undo folds it again.
    func testCrossingIntoAFoldedParentOpensIt() {
        for (md, caret, direction, crossed, folded) in [
            ("# Chapter 1\n\n## Last\n\nlast\n\n# Chapter 2\n\nintro 2\n\n## Other\n", "## Last", BlockMover.Direction.down,
             "# Chapter 1\n\n# Chapter 2\n\nintro 2\n\n## Last\n\nlast\n\n## Other\n", "# Chapter 2"),
            ("# Chapter 1\n\n## First\n\n# Chapter 2\n\nintro 2\n\n## Last\n\nlast\n\n## Other\n", "## Last", .up,
             "# Chapter 1\n\n## First\n\n## Last\n\nlast\n\n# Chapter 2\n\nintro 2\n\n## Other\n", "# Chapter 1"),
        ] {
            let e = settled(md)
            defer { e.close() }
            let tv = e.tv
            tv.fold(at(folded, in: e), animated: false)
            e.spin(0.1)
            e.caret(at: at(caret, in: e))
            XCTAssertTrue(step(e) { tv.moveBlocks(direction) }, "\(direction)")
            XCTAssertEqual(e.text, crossed)
            XCTAssertFalse(tv.isFolded(at(folded, in: e)), "\(folded) opens")
            XCTAssertFalse(tv.isCollapsed(at("last", in: e)), "the section stays in sight")
            tv.undoManager!.undo(); tv.finishOutlineMotion()
            XCTAssertEqual(e.text, md)
            XCTAssertTrue(tv.isFolded(at(folded, in: e)), "undo folds \(folded) again")
        }
    }

    /// Zoomed into a section, subsections never cross out of it, its sub-subsections cross between them, and the
    /// zoom keeps all of the section (a crossing that reaches the zoom's last line too), through undo.
    func testCrossingStaysInsideTheZoomAndTheZoomKeepsItsSection() {
        let md = "intro\n\n# Book\n\n## Part 1\n\n### a\n\n### b\n\n## Part 2\n\ntext 2\n\n### c\n\n# Other\n\nother\n"
        let e = settled(md)
        defer { e.close() }
        let tv = e.tv
        XCTAssertTrue(tv.zoom(into: at("# Book", in: e), animated: false))
        e.spin(0.5)
        /// The zoom holds all of Book, from its heading to the next chapter's.
        func holdsBook(_ message: String, line: UInt = #line) {
            let ns = e.text as NSString
            let book = NSRange(location: at("# Book", in: e), length: at("# Other", in: e) - at("# Book", in: e))
            XCTAssertEqual(tv.zoomedRange.map { ns.substring(with: $0) }, ns.substring(with: book), message, line: line)
        }
        holdsBook("zoomed")
        e.caret(at: at("### b", in: e))
        XCTAssertTrue(step(e) { tv.moveBlocks(.down) })
        XCTAssertEqual(e.text, "intro\n\n# Book\n\n## Part 1\n\n### a\n\n## Part 2\n\ntext 2\n\n### b\n\n### c\n\n# Other\n\nother\n")
        holdsBook("b crossed into Part 2")
        XCTAssertTrue(step(e) { tv.moveBlocks(.up) })
        XCTAssertEqual(e.text, md, "and back")
        holdsBook("b crossed back")
        // c is the zoom's last line: crossing up, the edit reaches the zoom's end.
        e.caret(at: at("### c", in: e))
        XCTAssertTrue(step(e) { tv.moveBlocks(.up) })
        let crossed = "intro\n\n# Book\n\n## Part 1\n\n### a\n\n### b\n\n### c\n\n## Part 2\n\ntext 2\n\n# Other\n\nother\n"
        XCTAssertEqual(e.text, crossed)
        holdsBook("c crossed into Part 1")
        // Book's subsections never cross out of it.
        e.caret(at: at("## Part 2", in: e))
        XCTAssertFalse(step(e) { tv.moveBlocks(.down) }, "Part 2 would leave the zoom: it nudges")
        e.caret(at: at("## Part 1", in: e))
        XCTAssertFalse(step(e) { tv.moveBlocks(.up) }, "Part 1 too")
        XCTAssertEqual(e.text, crossed)
        holdsBook("after the nudges")
        // (Each nudge left an empty group behind, from `step`: undo goes on until the text changes.)
        let um = tv.undoManager!
        while e.text == crossed && um.canUndo { um.undo(); tv.finishOutlineMotion() }
        XCTAssertEqual(e.text, md)
        holdsBook("undone")
        while um.canUndo { um.undo(); tv.finishOutlineMotion() }
        XCTAssertEqual(e.text, md)
        holdsBook("all undone")
    }
}

// MARK: Crossing on film

extension BlockMoveFilmTests {
    /// Crossing into the next chapter and back: the first frame is the page as it was and the last the page as it
    /// is, to the pixel, in the user's own setting and the system font, light and dark.
    func testEveryCrossingSlideLandsExactly() {
        let md = "Opening paragraph.\n\n# Chapter 1\n\n## First\n\nFirst text.\n\n## Last\n\n"
            + "A paragraph long enough to wrap onto a second line at this width, with words and more words, still going on.\n\n"
            + "- a list\n    - nested\n\n# Chapter 2\n\nIntro two.\n\n> a quote\n\n## Other\n\nOther text.\n"
        let crossed = "Opening paragraph.\n\n# Chapter 1\n\n## First\n\nFirst text.\n\n# Chapter 2\n\nIntro two.\n\n> a quote\n\n## Last\n\n"
            + "A paragraph long enough to wrap onto a second line at this width, with words and more words, still going on.\n\n"
            + "- a list\n    - nested\n\n## Other\n\nOther text.\n"
        XCTAssertEqual(BlockMover.move(in: md, selection: NSRange(location: (md as NSString).range(of: "## Last").location, length: 0),
                                       direction: .down).map { (md as NSString).replacingCharacters(in: $0.range, with: $0.text) }, crossed)
        let fonts: [(String, (inout EditorConfig) -> Void)] = [
            ("founders", { c in
                c.fontChoice = .custom; c.customFontFamily = "Founders Grotesk"; c.fontSize = 14; c.lineHeight = 1.2
                c.headingFamily = "Financier Text VF"; c.codeFamily = "Venice Mono"; c.theme = .ink
            }),
            ("sf", { c in c.fontChoice = .sans; c.fontSize = 16 }),
        ]
        var failures: [String] = []
        for (font, configure) in fonts {
            for dark in [false, true] {
                for (page, dir) in [(md, BlockMover.Direction.down), (crossed, .up)] {
                    let r = MoveFilm.run(page, caret: "## Last", dir, dark: dark, configure: configure)
                    if r.start != 0 || r.end != 0 { failures.append("\(font)\(dark ? "-dark" : "") \(dir): start \(r.start) end \(r.end)") }
                }
            }
        }
        XCTAssertEqual(failures, [], "the first frame is the page as it was and the last the page as it is")
    }

    /// A section taller than the window crosses into the next chapter and back without a jump.
    func testATallSectionCrossesWithoutAJump() {
        let head = "Opening paragraph.\n\n# Chapter 1\n\n## First\n\nFirst text.\n\n"
        let last = "## Last\n\n" + Self.paragraphs("Long", 30) + "\n\n"
        let next = "# Chapter 2\n\nIntro two.\n\n"
        let tail = "## Other\n\n" + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(head + last + next + tail, caret: "## Last", .down, scrolls: false)
        assertTallMoveFilms(head + next + last + tail, caret: "## Last", .up, scrolls: false)
    }

    /// A short section crossing past a chapter whose own text is screens tall: the page glides the whole way, both
    /// ways, and lands the section where the page shows it. Going down, the section was measured before the text it
    /// passed was laid out, at a place guessed 1741 pt short: the page scrolled to the guess and the section, landing
    /// there, then showed screens below (the same for a short section passing a tall sibling, since 8b6f80c).
    func testAShortSectionCrossingPastATallChapterGlides() {
        let head = "# Chapter 1\n\n## First\n\nFirst text.\n\n"
        let last = "## Last\n\nA short section.\n\n"
        let next = "# Chapter 2\n\n" + Self.paragraphs("Intro", 80) + "\n\n"
        let tail = "## Other\n\n" + Self.paragraphs("Closing", 12) + "\n"
        assertTallMoveFilms(head + last + next + tail, caret: "## Last", .down, scrolls: true)
        assertTallMoveFilms(head + next + last + tail, caret: "## Last", .up, scrollTo: "## Last", above: 300, scrolls: true)
        let sibling = "## Big\n\n" + Self.paragraphs("Big", 80) + "\n\n"
        assertTallMoveFilms(head + last + sibling + tail, caret: "## Last", .down, scrolls: true)
    }

    /// A held key carries a section across chapters and past their subsections with no seam between presses.
    func testAHeldKeyCarriesASectionAcrossChapters() {
        let md = "# One\n\n## Moving\n\nmoving text\n\n# Two\n\ntwo text\n\n## Two a\n\n# Three\n\nthree text\n\n## Three a\n\nend\n"
        // Four presses: into Two, past Two a, into Three, past Three a (and the same up, from Three a).
        for (caret, dir, landed) in [
            ("## Moving", BlockMover.Direction.down,
             "# One\n\n# Two\n\ntwo text\n\n## Two a\n\n# Three\n\nthree text\n\n## Three a\n\nend\n\n## Moving\n\nmoving text\n"),
            ("## Three a", .up,
             "# One\n\n## Three a\n\nend\n\n## Moving\n\nmoving text\n\n# Two\n\ntwo text\n\n## Two a\n\n# Three\n\nthree text\n"),
        ] {
            var text = md, selection = NSRange(location: (md as NSString).range(of: caret).location, length: 0)
            for _ in 0..<4 {
                guard let m = BlockMover.move(in: text, selection: selection, direction: dir) else { break }
                text = (text as NSString).replacingCharacters(in: m.range, with: m.text)
                selection = m.selection
            }
            XCTAssertEqual(text, landed, "\(caret) \(dir)")
        }
        for (caret, dir, interval) in [("## Moving", BlockMover.Direction.down, 0.052), ("## Three a", .up, 0.033)] {
            let r = MoveFilm.held(md, caret: caret, dir, count: 4, interval: interval, select: 0)
            XCTAssertEqual(r.seams, [0, 0, 0, 0], "\(caret): the first frame of each press is the last of the one before")
            XCTAssertEqual(r.end, 0, "\(caret): the last lands on the text")
            XCTAssertTrue(r.applied, "\(caret): every press moves once, in order")
        }
    }
}
