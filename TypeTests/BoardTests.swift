import XCTest
import SwiftUI
@testable import TypeApp

/// Boards: a list under `<!-- board -->` drawn as columns of cards. Drawing never changes the
/// text, and each edit changes only the lines it must.
@MainActor
final class BoardTests: XCTestCase {
    /// Four-space indents, `*` and `+` markers, a checkbox, inline Markdown and trailing spaces.
    private let sample = """
    <!-- board -->
    * To do
        * [ ] Pick a **title**\("  ")
        * Draft intro
            + check the opening quote
    * Doing
        * Chapter 2
    * Done
    """

    private var lines: [String] { sample.components(separatedBy: "\n") }
    private var board: Board { Board(source: sample)! }

    /// What changed from `old` to `new`: the lines removed (by old index) and inserted (by new index).
    private func diff(_ old: [String], _ new: [String]) -> (removed: [Int], inserted: [Int]) {
        var removed: [Int] = [], inserted: [Int] = []
        for change in new.difference(from: old) {
            switch change {
            case let .remove(offset, _, _): removed.append(offset)
            case let .insert(offset, _, _): inserted.append(offset)
            }
        }
        return (removed.sorted(), inserted.sorted())
    }

    // MARK: Model

    func testRoundTripKeepsEveryByte() {
        for source in [sample,
                       "<!-- board -->\n- A\n  - one\n- B",
                       "<!--board-->\n+ A\n\t+ [x] done  \n\t\t- detail\n+ B\n\t+ `code` and [link](x)",
                       "<!-- board -->\n1. A\n   1. first\n2. B"] {
            let board = Board(source: source)
            XCTAssertNotNil(board, source)
            XCTAssertEqual(board?.source, source)
        }
    }

    func testStructure() {
        let b = board
        XCTAssertEqual(b.columns.map(\.title.text), ["To do", "Doing", "Done"])
        XCTAssertEqual(b.columns[0].cards.map(\.item.text), ["Pick a **title**  ", "Draft intro"])
        XCTAssertEqual(b.columns[0].cards[0].item.checked, false)
        XCTAssertEqual(b.columns[0].cards[1].details.map(\.text), ["check the opening quote"])
        XCTAssertEqual(b.columns[2].cards.count, 0)
        XCTAssertEqual(b.unit, "    ")
        XCTAssertEqual(Board(source: "<!-- board -->\n- A\n\t- one")?.unit, "\t")
        XCTAssertNil(Board(source: "<!-- board -->\nnot a list"))
    }

    func testEditingACardChangesOnlyItsText() {
        let change = board.settingText("Pick a *new* title", ofLine: 2)
        XCTAssertEqual(diff(lines, change.lines).removed, [2])
        XCTAssertEqual(change.lines[2], "    * [ ] Pick a *new* title")
        XCTAssertEqual(board.settingText("Pick a **title**  ", ofLine: 2).lines, lines, "unchanged text writes nothing")
    }

    func testAddingCardsWritesLikeTheirNeighbours() {
        // Return after a card with details: the new card comes after them, written like the card.
        let after = board.insertingSibling(after: 3)
        XCTAssertEqual(diff(lines, after.lines).removed, [])
        XCTAssertEqual(diff(lines, after.lines).inserted, [5])
        XCTAssertEqual(after.lines[5], "    * ")
        XCTAssertEqual(after.focus, 5)
        // A checkbox card's sibling gets an empty checkbox.
        XCTAssertEqual(board.insertingSibling(after: 2).lines[3], "    * [ ] ")
        // Into an empty column: one indentation unit under its title.
        let empty = board.insertingCard(inColumn: 2, at: 0)
        XCTAssertEqual(diff(lines, empty.lines).inserted, [8])
        XCTAssertEqual(empty.lines[8], "    * ")
        // Return at the end of a column title: a new first card.
        let first = board.insertingCard(inColumn: 0, at: 0)
        XCTAssertEqual(diff(lines, first.lines).inserted, [2])
        XCTAssertEqual(first.lines[2], "    * [ ] ")
    }

    func testDeletingACardTakesItsDetails() {
        let change = board.deleting(line: 3)
        XCTAssertEqual(diff(lines, change.lines).removed, [3, 4])
        XCTAssertEqual(diff(lines, change.lines).inserted, [])
        XCTAssertEqual(change.focus, 2, "the card above takes the caret")
    }

    func testTabAndShiftTab() {
        let indented = board.indenting(line: 3)!
        XCTAssertEqual(diff(lines, indented.lines).removed, [3, 4])
        XCTAssertEqual(indented.lines[3], "        * Draft intro")
        XCTAssertEqual(indented.lines[4], "            + check the opening quote")
        XCTAssertNil(board.indenting(line: 2), "nothing above to nest under")
        XCTAssertNil(board.indenting(line: 1), "columns stay columns")

        let out = board.outdenting(line: 4)!
        XCTAssertEqual(diff(lines, out.lines).removed, [4])
        XCTAssertEqual(out.lines[4], "    + check the opening quote")
        XCTAssertNil(board.outdenting(line: 3), "a card is already as far out as it goes")
        // And back in again gives the original.
        XCTAssertEqual(Board(lines: out.lines)!.indenting(line: 4)!.lines, lines)
    }

    func testMovingCardsWithinAndAcrossColumns() {
        let down = board.movingSibling(line: 2, by: 1)!
        XCTAssertEqual(down.lines, [lines[0], lines[1], lines[3], lines[4], lines[2], lines[5], lines[6], lines[7]])
        XCTAssertEqual(down.focus, 4)
        XCTAssertNil(board.movingSibling(line: 2, by: -1), "already first")

        let across = board.movingCard(line: 6, toColumn: 0, index: 0)!
        XCTAssertEqual(across.lines, [lines[0], lines[1], lines[6], lines[2], lines[3], lines[4], lines[5], lines[7]])
        XCTAssertEqual(across.focus, 2)
        let toEnd = board.movingCard(line: 3, toColumn: 2, index: 0)!
        XCTAssertEqual(toEnd.lines, [lines[0], lines[1], lines[2], lines[5], lines[6], lines[7], lines[3], lines[4]])
        XCTAssertEqual(Set(toEnd.lines), Set(lines), "every line keeps its exact text")
    }

    func testMovingACardReindentsOnlyWhenColumnsDiffer() {
        let mixed = "<!-- board -->\n- A\n  - one\n    - note\n- B\n    - two"
        let b = Board(source: mixed)!
        let moved = b.movingCard(line: 2, toColumn: 1, index: 1)!
        XCTAssertEqual(moved.source, "<!-- board -->\n- A\n- B\n    - two\n    - one\n      - note")
    }

    func testColumns() {
        let added = board.addingColumn(title: "Later")
        XCTAssertEqual(diff(lines, added.lines).inserted, [8])
        XCTAssertEqual(added.lines[8], "* Later")

        let renamed = board.settingText("Next", ofLine: 1)
        XCTAssertEqual(diff(lines, renamed.lines).removed, [1])
        XCTAssertEqual(renamed.lines[1], "* Next")

        let moved = board.movingColumn(from: 0, to: 2)!
        XCTAssertEqual(moved.lines, [lines[0], lines[5], lines[6], lines[7], lines[1], lines[2], lines[3], lines[4]])
        let left = board.movingSibling(line: 5, by: -1)!
        XCTAssertEqual(left.lines, [lines[0], lines[5], lines[6], lines[1], lines[2], lines[3], lines[4], lines[7]])

        let deleted = board.deleting(line: 1)
        XCTAssertEqual(diff(lines, deleted.lines).removed, [1, 2, 3, 4])
    }

    func testNumberedColumnsContinueTheirNumbers() {
        let b = Board(source: "<!-- board -->\n1. A\n2. B")!
        XCTAssertEqual(b.addingColumn().lines.last, "3. ")
    }

    func testTogglingACheckboxChangesOneCharacter() {
        let on = board.togglingCheckbox(line: 2)!
        XCTAssertEqual(on.lines[2], "    * [x] Pick a **title**  ")
        XCTAssertEqual(diff(lines, on.lines).removed, [2])
        XCTAssertEqual(Board(lines: on.lines)!.togglingCheckbox(line: 2)!.lines, lines)
        let upper = Board(source: "<!-- board -->\n- A\n  - [X] done")!
        XCTAssertEqual(upper.togglingCheckbox(line: 2)!.lines[2], "  - [ ] done")
        XCTAssertNil(board.togglingCheckbox(line: 3), "no checkbox to toggle")
    }

    func testScannerFindsOnlyAListUnderTheMarker() {
        let text = "Intro\n\n" + sample + "\n\nAfter\n<!-- board -->\n\n- not attached\n"
        let blocks = BoardScanner.blocks(in: text)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual((text as NSString).substring(with: blocks[0]), sample)
    }

    func testLineMapKeepsIdentityAcrossEdits() {
        let new = board.movingSibling(line: 2, by: 1)!.lines
        let origins = BoardLineMap.origins(old: lines, new: new)
        for (j, origin) in origins.enumerated() { XCTAssertEqual(lines[origin!], new[j]) }
        let edited = board.settingText("Draft the intro", ofLine: 3).lines
        XCTAssertEqual(BoardLineMap.origins(old: lines, new: edited)[3], 3, "an edited line stays itself")
    }

    // MARK: In the page

    private func page(_ before: String = "Intro\n\n", _ after: String = "\n\nAfter\n") -> String { before + sample + after }

    private func boardView(_ e: LiveEditor) -> BoardBlockView {
        e.spin(0.3)
        return e.tv.boardViews.first!
    }

    func testTheClickThatBringsTheWindowForwardDoesNothingOnABoard() {
        let e = LiveEditor(page())
        defer { e.close() }
        let view = boardView(e)
        // Like the text around it: a click on an inactive window only activates it, so it can't tick a box.
        let hit = view.hitTest(NSPoint(x: view.frame.midX, y: view.frame.midY))
        XCTAssertNotNil(hit)
        XCTAssertFalse(hit!.acceptsFirstMouse(for: nil))
        XCTAssertFalse(e.tv.acceptsFirstMouse(for: nil))
    }

    func testStylingMarksTheBlockAndLeavesTheText() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let view = boardView(e)
        XCTAssertEqual(e.text, text, "drawing the board changes nothing")
        let ns = text as NSString
        let marker = ns.range(of: "<!-- board -->")
        let s = e.tv.textStorage!
        XCTAssertEqual(s.attribute(.typeAtomic, at: marker.location, effectiveRange: nil) as? String, AtomicKind.board.rawValue)
        XCTAssertNotNil(s.attribute(.typeHidden, at: marker.location, effectiveRange: nil))
        let p = s.attribute(.paragraphStyle, at: marker.location, effectiveRange: nil) as! NSParagraphStyle
        XCTAssertGreaterThan(p.minimumLineHeight, 100, "the marker line keeps the board's room")
        for word in ["To do", "Draft intro", "check the opening", "Done"] {
            XCTAssertTrue(e.tv.isCollapsed(ns.range(of: word).location), "\(word) takes no room")
        }
        XCTAssertFalse(e.tv.isCollapsed(ns.range(of: "After").location))
        XCTAssertFalse(e.tv.isCollapsed(ns.range(of: "Intro").location))
        XCTAssertEqual(view.sourceRange, ns.range(of: sample))
        XCTAssertGreaterThan(view.frame.height, 80)
        XCTAssertEqual(view.controller.board?.columns.count, 3)
        XCTAssertEqual(e.text, text)
    }

    func testReturnAndBackspaceThroughThePageAreUndoable() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let c = boardView(e).controller
        // Return at the end of "Draft intro": a new card after its details.
        c.beginEditing(line: 3)
        c.returnKey(text: "Draft intro", line: 3)
        XCTAssertEqual(e.text, page("Intro\n\n", "\n\nAfter\n").replacingOccurrences(of: "opening quote\n", with: "opening quote\n    * \n"))
        XCTAssertEqual(c.line(ofID: c.editingID!), 5, "the new card is being edited")
        // Backspace in the empty card deletes it and focuses the card above.
        XCTAssertTrue(c.deleteEmpty(line: 5))
        XCTAssertEqual(e.text, text)
        XCTAssertEqual(c.line(ofID: c.editingID!), 3)
        // Typing commits once, as one undoable edit.
        c.commitText("Draft the intro", forLine: 3)
        XCTAssertTrue(e.text.contains("    * Draft the intro\n"))
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
        e.tv.undoManager!.undo()
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text, "undo walks back through each board edit")
    }

    func testKeyMovesAndTabThroughThePage() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let c = boardView(e).controller
        c.moveCard(text: "Chapter 2", line: 6, dx: -1, dy: 0)
        // It lands at the top of the next column.
        XCTAssertTrue(e.text.contains("* To do\n    * Chapter 2\n    * [ ] Pick a **title**  \n"), e.text)
        XCTAssertTrue(e.text.contains("* Doing\n* Done"))
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
        e.spin(0.4)
        // The field the move left focused (now another line's) writes nothing as the board redraws.
        XCTAssertEqual(e.text, text)
        XCTAssertTrue(e.tv.undoManager!.canRedo, "nothing wrote to the page after the undo")
        // The second card of a column goes to the top of the next one too, its details with it.
        c.moveCard(text: "Draft intro", line: 3, dx: 1, dy: 0)
        XCTAssertTrue(e.text.contains("* Doing\n    * Draft intro\n        + check the opening quote\n    * Chapter 2\n"), e.text)
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
        e.spin(0.4)
        XCTAssertEqual(e.text, text)
        XCTAssertTrue(e.tv.undoManager!.canRedo, "nothing wrote to the page after the undo")
        c.tab(text: "Draft intro", line: 3, out: false)
        XCTAssertTrue(e.text.contains("\n        * Draft intro\n            + check"))
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
        e.spin(0.4)
        XCTAssertEqual(e.text, text)
        XCTAssertTrue(e.tv.undoManager!.canRedo, "nothing wrote to the page after the undo")
    }

    func testDropThroughTheDragModel() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let c = boardView(e).controller
        let id = c.id(ofLine: 2)
        c.drag = BoardDrag(kind: .card, id: id, origin: CGRect(x: 0, y: 0, width: 256, height: 40), grab: .zero,
                           column: 2, index: 0)
        c.endDrag()
        e.spin(0.6)
        XCTAssertEqual(e.text, text.replacingOccurrences(of: "    * [ ] Pick a **title**  \n", with: "")
            .replacingOccurrences(of: "* Done", with: "* Done\n    * [ ] Pick a **title**  "))
        XCTAssertNil(c.drag)
        // A cancelled drag changes nothing.
        let before = e.text
        c.drag = BoardDrag(kind: .card, id: c.id(ofLine: 3), origin: .zero, grab: .zero, column: 1, index: 0)
        c.cancelDrag()
        e.spin(0.6)
        XCTAssertEqual(e.text, before)
    }

    func testADropNeverUndoesAnEditMadeWhileItSettles() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let c = boardView(e).controller
        c.drag = BoardDrag(kind: .card, id: c.id(ofLine: 2), origin: CGRect(x: 0, y: 0, width: 256, height: 40), grab: .zero,
                           column: 2, index: 0)
        c.endDrag()
        XCTAssertNil(c.drag, "the page changes at the release")
        // While the copy glides home, the board changes (the same page in another window, say).
        let r = (e.text as NSString).range(of: "Chapter 2")
        e.tv.replace(r, with: "Chapter Two", caret: nil)
        let changed = e.text
        e.spin(0.6)
        XCTAssertEqual(e.text, changed, "the drop worked out from the old board doesn't overwrite the new one")
        XCTAssertNil(c.drag)
    }

    func testTheBoardFollowsTextAddedFarAboveIt() {
        let board = "<!-- board -->\n* To do\n    * a\n* Done"
        let e = LiveEditor("# Title\n\nFirst paragraph.\n\nSecond paragraph.\n\n" + board + "\n\nAfter\n")
        defer { e.close() }
        let view = boardView(e)
        func check(_ why: String) {
            e.spin(0.3)
            XCTAssertEqual(view.sourceRange, (e.text as NSString).range(of: board), why)
            XCTAssertEqual(view.controller.source, board, why)
            XCTAssertNotNil(view.controller.board, why)
        }
        e.caret(at: 2)
        e.type("My ")
        check("typing in the title")
        e.tv.replace(NSRange(location: 0, length: 0), with: "A line added by an edit that isn't typing\n\n", caret: nil)
        check("an edit made some other way (Update Links, Move, Undo)")
        e.tv.undoManager?.undo()
        check("undone")
    }

    func testDeleteBoardOnlyDeletesTheBoardItShows() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let view = boardView(e)
        // The page changes before the board is laid out again: its old range now holds other lines.
        e.tv.replace(NSRange(location: 0, length: 0), with: "A new first line\n", caret: nil)
        let changed = e.text
        view.deleteWholeBoard()
        XCTAssertEqual(e.text, changed, "nothing else is deleted")
        e.spin(0.3)
        e.tv.boardViews.first?.deleteWholeBoard()
        XCTAssertEqual(e.text, "A new first line\nIntro\n\n\nAfter\n")
    }

    func testCollapsingAColumnIsViewStateOnly() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        let c = boardView(e).controller
        c.toggleCollapsed(c.board!.columns[0].title.uid)
        e.spin()
        XCTAssertEqual(c.collapsedColumns.count, 1)
        XCTAssertEqual(e.text, text)
    }

    func testEachPageRemembersItsCollapsedColumnsAndFoldedCards() {
        let controller = EditorController()
        let config = AppSettings.shared.editorConfig
        func view(_ text: String, _ id: Int) -> some View {
            EditorTextView(text: .constant(text), config: config, controller: controller, documentID: id).frame(width: 900, height: 700)
        }
        // Two pages holding the same board: what one page collapses must not show on the other.
        let a = page("# A\n\n"), b = page("# B\n\n")
        let host = NSHostingView(rootView: AnyView(view(a, 1)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        func show(_ root: some View) { host.rootView = AnyView(root); host.layoutSubtreeIfNeeded(); spin() }
        host.layoutSubtreeIfNeeded(); spin()
        guard let tv = controller.textView, let first = tv.boardViews.first?.controller, let board = first.board else {
            return XCTFail("no board")
        }
        first.toggleCollapsed(board.columns[1].title.uid)
        first.toggleFolded(board.columns[0].cards[1].item.uid)
        spin()
        XCTAssertEqual(tv.boardMemory, [BoardMemory(collapsedColumns: ["Doing"], foldedCards: ["Draft intro"])])

        show(view(b, 2))
        XCTAssertEqual(tv.string, b)
        XCTAssertEqual(tv.boardMemory, [BoardMemory()], "another page's board starts with nothing collapsed")

        show(view(a, 1))
        XCTAssertEqual(tv.string, a)
        XCTAssertEqual(tv.boardMemory, [BoardMemory(collapsedColumns: ["Doing"], foldedCards: ["Draft intro"])])
        XCTAssertEqual(tv.boardViews.first?.controller.collapsedColumns.count, 1)
        XCTAssertEqual(tv.boardViews.first?.controller.foldedCards.count, 1)
    }

    func testTurnIntoListRemovesOnlyTheMarker() {
        let text = page()
        let e = LiveEditor(text)
        defer { e.close() }
        e.tv.turnBoardIntoList(boardView(e))
        XCTAssertEqual(e.text, text.replacingOccurrences(of: "<!-- board -->\n", with: ""))
        e.spin(0.3)
        XCTAssertTrue(e.tv.boardViews.isEmpty)
        XCTAssertFalse(e.tv.isCollapsed((e.text as NSString).range(of: "Draft intro").location), "the list shows as written")
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
    }

    func testBackspaceAfterTheBoardSelectsThenDeletesIt() {
        let text = sample + "\nAfter\n"
        let e = LiveEditor(text)
        defer { e.close() }
        _ = boardView(e)
        e.caret(at: (text as NSString).range(of: "After").location)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.tv.selectedRange(), (text as NSString).range(of: sample), "the first Backspace selects the board")
        XCTAssertEqual(e.text, text)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "After\n", "the second deletes it whole")
        e.tv.undoManager!.undo()
        XCTAssertEqual(e.text, text)
    }

    func testSlashBoardInsertsTheTemplateAndFocusesTheFirstCard() {
        let e = LiveEditor("Plan\n/")
        defer { e.close() }
        e.controller.insertBoard(NSRange(location: 5, length: 1))
        XCTAssertEqual(e.text, "Plan\n" + Board.template + "\n\n", "with a blank line under it, then one to write on")
        e.spin(0.4)
        let c = e.tv.boardViews.first!.controller
        XCTAssertEqual(c.editingID.flatMap(c.line(ofID:)), Board.templateFirstCard)
        XCTAssertTrue(EditorController.slashCommands.contains { $0.id == "board" && $0.keywords.contains("kanban") })
    }

    // MARK: Export

    func testExport() {
        let text = page()
        let html = MarkdownHTML.render(text, boards: true)
        XCTAssertTrue(html.contains("<div class=\"board\">"))
        XCTAssertEqual(html.components(separatedBy: "class=\"board-column\"").count - 1, 3)
        XCTAssertTrue(html.contains("<strong>title</strong>"))
        XCTAssertTrue(html.contains("<p>Intro</p>") && html.contains("<p>After</p>"))
        XCTAssertFalse(html.contains("board -->"))
        // Word and RTF: the list, with the marker (a comment) dropped.
        let list = MarkdownHTML.render(text)
        XCTAssertFalse(list.contains("board"))
        XCTAssertTrue(list.contains("<li>To do"))
        XCTAssertFalse(DocumentAnalysis.plainText(text).contains("<!--"))
        XCTAssertTrue(Exporter.htmlDocument(markdown: text, title: "t", fontChoice: .sans, customFamily: "").contains(".board-card"))
    }

    func testABoardAtTheEndOfThePageLeavesALineUnderIt() {
        let e = LiveEditor("Plans\n")
        defer { e.close() }
        let end = (e.text as NSString).length
        e.controller.insertBoard(NSRange(location: end, length: 0))
        e.spin(0.4)
        XCTAssertEqual(e.text, "Plans\n" + Board.template + "\n\n")
        // Leaving the board, the caret goes past the blank line under it.
        e.tv.returnFromBoard(e.tv.boardViews.first!)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: (e.text as NSString).length, length: 0))
        e.window.makeFirstResponder(e.tv)
        e.tv.setSelectedRange(NSRange(location: 0, length: 0))
        e.tv.moveToEndOfDocument(nil)
        XCTAssertEqual(e.tv.selectedRange().location, (e.text as NSString).length)
        e.type("- After")
        XCTAssertEqual(e.text, "Plans\n" + Board.template + "\n\n- After")
        XCTAssertEqual(BoardScanner.blocks(in: e.text).first.map { NSMaxRange($0) }, ("Plans\n" + Board.template as NSString).length,
                       "a list written under the board isn't part of it")
    }

    /// A board put in above other text keeps a blank line between them.
    func testABoardAboveTextKeepsABlankLineUnderIt() {
        let e = LiveEditor("Plans\n\n- Next\n")
        defer { e.close() }
        e.controller.insertBoard(NSRange(location: 6, length: 0))
        XCTAssertEqual(e.text, "Plans\n" + Board.template + "\n\n- Next\n")
        let f = LiveEditor("Plans\n\n\nNext\n")
        defer { f.close() }
        f.controller.insertBoard(NSRange(location: 6, length: 0))
        XCTAssertEqual(f.text, "Plans\n" + Board.template + "\n\nNext\n", "a blank line already there is enough")
    }
}
