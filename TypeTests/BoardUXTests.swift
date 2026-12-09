import XCTest
import SwiftUI
@testable import TypeApp

/// Boards driven as a writer drives them: keys go to the window, then the page, the item being
/// edited and the keyboard focus are checked.
@MainActor
final class BoardUXTests: XCTestCase {
    static let board = """
    <!-- board -->
    - To do
      - Alpha card
      - Beta card
        - a detail
      - Gamma card with a longer title that wraps onto a second line in its column
    - Doing
      - [ ] Delta card
      - [x] Done thing
        - [ ] sub task
        - a much longer detail line that also wraps onto another line here
    - Done
    """
    // Its lines: 1 To do, 2 Alpha, 3 Beta, 4 a detail, 5 Gamma, 6 Doing, 7 Delta, 8 Done thing,
    // 9 sub task, 10 the long detail, 11 Done.
    static let page = "Intro\n\n" + board + "\n\nAfter\n"
    static let moveKeys: NSEvent.ModifierFlags = [.command, .option]

    // MARK: Creating and deleting cards

    /// The reported bug: Backspace in an empty card dropped the keyboard out of the board.
    func testBackspaceInAnEmptyCardGoesToTheEndOfTheCardAbove() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 2)
        e.press(.ret)
        XCTAssertEqual(e.editing, "", "Return made a card to type in")
        e.press(.backspace)
        XCTAssertEqual(e.text, Self.page, "the empty card went")
        XCTAssertEqual(e.editing, "Alpha card")
        XCTAssertEqual(e.field?.string, "Alpha card", "the card above has the keyboard")
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 10, length: 0), "at the end of its text")
        e.type("!")
        e.press(.esc)
        XCTAssertTrue(e.text.contains("  - Alpha card!\n  - Beta card\n"), e.text)
        // Undo brings the card back, with the keyboard.
        e.begin(line: 2)
        e.press(.ret)
        e.press(.backspace)
        e.undo()
        XCTAssertTrue(e.text.contains("  - Alpha card!\n  - \n  - Beta card\n"), e.text)
        XCTAssertEqual(e.editing, "")
        XCTAssertNotNil(e.field)
    }

    func testBackspaceInAnEmptyFirstCardGoesToTheColumnTitle() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 11)
        e.press(.ret)
        XCTAssertTrue(e.text.contains("- Done\n  - \n\nAfter"), e.text)
        e.press(.backspace)
        XCTAssertEqual(e.text, Self.page)
        XCTAssertEqual(e.editing, "Done")
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 4, length: 0))
    }

    func testReturnSplitsACardAndOneUndoJoinsItAgain() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 3)
        e.field?.setSelectedRange(NSRange(location: 4, length: 0))
        e.press(.ret)
        XCTAssertTrue(e.text.contains("  - Beta\n    - a detail\n  - card\n  - Gamma"), e.text)
        XCTAssertEqual(e.editing, "card")
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 0, length: 0))
        e.undo()
        XCTAssertEqual(e.text, Self.page, "one Undo puts the card back as it was")
        XCTAssertNotNil(e.field, "the keyboard stays in the board")
        // At the start of a card: an empty card above it, the caret staying put.
        e.begin(line: 3)
        e.field?.setSelectedRange(NSRange(location: 0, length: 0))
        e.press(.ret)
        XCTAssertTrue(e.text.contains("  - Alpha card\n  - \n  - Beta card\n"), e.text)
        XCTAssertEqual(e.editing, "Beta card")
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testReturnInAnEmptyLastCardEndsTheColumn() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 5)
        e.press(.ret)
        e.press(.ret)
        XCTAssertEqual(e.text, Self.page, "the empty card went")
        XCTAssertNil(e.c.editingID)
        XCTAssertTrue(e.window.firstResponder === e.tv)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: e.afterBoard, length: 0), "the caret is just after the board")
    }

    /// With nothing under the board, Return in an empty last card opens a line below it (with the
    /// blank line that keeps what's written there out of the board).
    func testReturnInAnEmptyLastCardOfABoardEndingThePageOpensALineBelow() {
        let page = "Intro\n\n" + Self.board
        let e = BoardKeys(page)
        defer { e.close() }
        e.begin(line: 5)
        e.press(.ret)
        e.press(.ret)
        XCTAssertEqual(e.text, page + "\n\n")
        XCTAssertTrue(e.window.firstResponder === e.tv)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: (e.text as NSString).length, length: 0))
        e.type("- After")
        XCTAssertEqual(e.text, page + "\n\n- After")
        XCTAssertEqual(BoardScanner.blocks(in: e.text).first.map { NSMaxRange($0) }, (page as NSString).length,
                       "what's written below isn't part of the board")
    }

    func testReturnInAnEmptyDetailStepsOutALevel() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 4)
        e.press(.ret)
        e.type("d2")
        e.press(.ret)
        XCTAssertTrue(e.text.contains("    - a detail\n    - d2\n    - \n  - Gamma"), e.text)
        e.press(.ret)
        XCTAssertTrue(e.text.contains("    - a detail\n    - d2\n  - \n  - Gamma"), e.text)
        XCTAssertEqual(e.editing, "")
        XCTAssertNotNil(e.field)
    }

    /// Backspace at a card's start joins it to the card above, and Delete at its end joins the
    /// card below; the joined card's details come along.
    func testJoiningCardsKeepsTheirDetails() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        let joined = Self.page.replacingOccurrences(of: "  - Alpha card\n  - Beta card\n", with: "  - Alpha card Beta card\n")
        e.begin(line: 3)
        e.field?.setSelectedRange(NSRange(location: 0, length: 0))
        e.press(.backspace)
        XCTAssertEqual(e.text, joined)
        XCTAssertEqual(e.editing, "Alpha card Beta card")
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 11, length: 0), "the caret is where they joined")
        e.undo()
        XCTAssertEqual(e.text, Self.page)
        e.begin(line: 2)
        e.press(.delete)
        XCTAssertEqual(e.text, joined)
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 11, length: 0))
    }

    // MARK: Moving around

    func testUpAndDownKeepTheCaretAcrossAndLeaveTheBoardAtItsEdges() throws {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 1)
        let x = try XCTUnwrap(e.field).caretX
        e.press(.down)
        XCTAssertEqual(e.editing, "Alpha card")
        XCTAssertEqual(try XCTUnwrap(e.field).caretX, x, accuracy: 6, "the caret keeps its place across")
        // Down from a column's last line: the text after the board.
        e.begin(line: 10)
        e.press(.down)
        XCTAssertNil(e.c.editingID)
        XCTAssertTrue(e.window.firstResponder === e.tv)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: e.afterBoard, length: 0))
        // Up from a title: the end of the line above the board.
        e.begin(line: 1)
        e.field?.setSelectedRange(NSRange(location: 0, length: 0))
        e.press(.up)
        XCTAssertTrue(e.window.firstResponder === e.tv)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: e.view.sourceRange.location - 1, length: 0))
    }

    /// A board that ends the page has nothing below it: Down on its last line goes to the end of
    /// the card, as Down does on a page's last line (it never jumps above the board).
    func testDownInTheLastCardOfABoardEndingThePageStaysInIt() {
        let e = BoardKeys("Intro\n\n" + Self.board)
        defer { e.close() }
        e.begin(line: 5)
        e.field?.setSelectedRange(NSRange(location: 70, length: 0))
        e.press(.down)
        XCTAssertTrue(e.editing?.hasPrefix("Gamma") == true)
        XCTAssertEqual(e.field?.selectedRange(), NSRange(location: 74, length: 0))
        XCTAssertEqual(e.text, "Intro\n\n" + Self.board)
    }

    func testTabAndShiftTabKeepTheCardBeingEdited() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 3)
        e.press(.tab)
        XCTAssertTrue(e.text.contains("  - Alpha card\n    - Beta card\n      - a detail\n"), e.text)
        XCTAssertEqual(e.editing, "Beta card")
        XCTAssertEqual(e.field?.string, "Beta card")
        e.press(.backtab)
        XCTAssertEqual(e.text, Self.page)
        XCTAssertEqual(e.editing, "Beta card")
        XCTAssertNotNil(e.field)
    }

    /// Shift-Tab makes a detail a card, and Tab a card a detail: the keyboard goes with it to its
    /// new place, and stays when the row it left is gone (it used to stay in that row, and drop
    /// out of the board as it went).
    func testTheKeyboardFollowsAnItemThatBecomesACardOrADetail() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 10)
        e.press(.backtab)
        XCTAssertTrue(e.text.contains("    - [ ] sub task\n  - a much longer detail line"), e.text)
        e.spin(1.2)
        XCTAssertTrue(e.check("Shift-Tab"))
        e.type("!")
        e.press(.up, Self.moveKeys)
        e.spin(1.2)
        XCTAssertTrue(e.text.contains("  - [ ] Delta card\n  - a much longer detail line that also wraps onto another line here!\n  - [x] Done thing"), e.text)
        XCTAssertTrue(e.check("the move"))
        e.press(.tab)
        e.spin(1.2)
        XCTAssertTrue(e.text.contains("  - [ ] Delta card\n    - a much longer detail line that also wraps onto another line here!\n  - [x] Done thing"), e.text)
        XCTAssertTrue(e.check("Tab"))
        e.type("?")
        e.press(.esc)
        XCTAssertTrue(e.text.contains("    - a much longer detail line that also wraps onto another line here!?\n"), e.text)
    }

    /// ⌥⌘ and the arrows move the card being edited; it keeps the keyboard, and the copy that
    /// glides it to its place lands.
    func testMovingACardFromTheKeyboardKeepsItBeingEdited() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 2)
        e.press(.down, Self.moveKeys)
        XCTAssertTrue(e.text.contains("  - Beta card\n    - a detail\n  - Alpha card\n  - Gamma"), e.text)
        e.press(.right, Self.moveKeys)
        XCTAssertTrue(e.text.contains("- Doing\n  - Alpha card\n  - [ ] Delta card"), e.text)
        e.press(.right, Self.moveKeys)
        XCTAssertTrue(e.text.contains("- Done\n  - Alpha card\n\nAfter"), e.text)
        e.press(.left, Self.moveKeys)
        XCTAssertTrue(e.text.contains("- Doing\n  - Alpha card\n  - [ ] Delta card"), e.text)
        XCTAssertEqual(e.editing, "Alpha card")
        XCTAssertEqual(e.field?.string, "Alpha card")
        e.spin(1.4)
        XCTAssertTrue(e.c.floaters.items.isEmpty, "every copy landed")
        XCTAssertTrue(e.c.floating.isEmpty, "and every card shows again")
        XCTAssertNotNil(e.field)
    }

    // MARK: Undo

    /// Undo from a card takes back its typing first, then the page's edits; Redo brings a card
    /// back with the keyboard in it.
    func testUndoAndRedoFromACardFollowWhatChanged() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 2)
        e.press(.ret)
        e.type("N")
        e.undo()
        XCTAssertEqual(e.field?.string, "", "the typing first")
        e.undo()
        XCTAssertEqual(e.text, Self.page, "then the new card")
        XCTAssertEqual(e.editing, "Alpha card")
        e.redo()
        XCTAssertTrue(e.text.contains("  - Alpha card\n  - \n  - Beta card"), e.text)
        XCTAssertEqual(e.editing, "", "the card that came back is the one being edited")
        XCTAssertNotNil(e.field)
    }

    // MARK: The mouse

    func testClickingTheBoardAwayFromItsCardsEndsEditing() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 2)
        e.type("X")
        e.c.backgroundClicked()
        e.spin(0.25)
        e.endEvent()
        XCTAssertTrue(e.text.contains("  - Alpha cardX\n"))
        XCTAssertNil(e.c.editingID)
        XCTAssertTrue(e.window.firstResponder === e.tv)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: e.afterBoard, length: 0))
    }

    func testDeletingTheCardBeingEditedGoesToTheCardAbove() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.begin(line: 3)
        e.c.deleteCard(e.uid(line: 3))
        e.spin(0.25)
        e.endEvent()
        XCTAssertFalse(e.text.contains("Beta card"))
        XCTAssertEqual(e.editing, "Alpha card")
        XCTAssertNotNil(e.field)
    }

    func testDragsAcrossIntoAnEmptyColumnAndOntoACollapsedOne() throws {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        let c = e.c
        let board = try XCTUnwrap(c.board)
        let doing = board.columns[1].title.uid, done = board.columns[2].title.uid
        // Into the empty column.
        try e.drag(e.uid(line: 2), toColumn: done)
        XCTAssertTrue(e.text.contains("- Done\n  - Alpha card\n\nAfter"), e.text)
        e.spin(1.4)
        XCTAssertTrue(c.floaters.items.isEmpty)
        XCTAssertTrue(c.floating.isEmpty)
        // Onto a collapsed column: it goes in at the top, and the column stays collapsed.
        c.toggleCollapsed(doing)
        e.spin(0.5)
        e.endEvent()
        try e.drag(e.uid(text: "Beta card"), toColumn: doing)
        XCTAssertTrue(e.text.contains("- Doing\n  - Beta card\n    - a detail\n  - [ ] Delta card"), e.text)
        XCTAssertTrue(c.collapsedColumns.contains(doing))
        e.spin(1.4)
        XCTAssertTrue(c.floaters.items.isEmpty)
        XCTAssertTrue(c.floating.isEmpty)
        // Esc puts it back: nothing changes.
        let before = e.text
        let gamma = e.uid(text: "Gamma card with a longer title that wraps onto a second line in its column")
        let from = try XCTUnwrap(c.cardFrames[gamma])
        c.beginCardDrag(id: gamma, at: CGPoint(x: from.midX - c.scrollX, y: from.minY + 10))
        c.moveDrag(to: CGPoint(x: from.midX - c.scrollX + 400, y: from.minY + 10))
        c.cancelDrag()
        e.spin(1.4)
        XCTAssertEqual(e.text, before)
        XCTAssertTrue(c.floaters.items.isEmpty)
        XCTAssertTrue(c.floating.isEmpty)
    }

    /// Copies glide to where their cards will settle, worked out from the board: those places are
    /// the ones the cards and columns settle at.
    func testCopiesAimWhereCardsAndColumnsSettle() throws {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        let c = e.c
        let board = try XCTUnwrap(c.board)
        for column in board.columns {
            let real = try XCTUnwrap(c.columnFrames[column.title.uid])
            let aimed = try XCTUnwrap(c.settledFrame(of: column.title.uid, kind: .column))
            XCTAssertEqual(aimed.minX, real.minX, accuracy: 0.5, column.title.text)
            XCTAssertEqual(aimed.width, real.width, accuracy: 0.5, column.title.text)
            for card in column.cards {
                let real = try XCTUnwrap(c.cardFrames[card.item.uid])
                let aimed = try XCTUnwrap(c.settledFrame(of: card.item.uid, kind: .card))
                XCTAssertEqual(aimed.origin.x, real.origin.x, accuracy: 0.5, card.item.text)
                XCTAssertEqual(aimed.origin.y, real.origin.y, accuracy: 0.5, card.item.text)
                XCTAssertEqual(aimed.size.width, real.size.width, accuracy: 0.5, card.item.text)
                XCTAssertEqual(aimed.size.height, real.size.height, accuracy: 0.5, card.item.text)
            }
        }
    }

    /// A column's copy hands over to the column as it lands: landed, it draws just what the column
    /// does (it used to leave out the column's rule and an empty column's Add card row, which
    /// snapped in as the copy went).
    func testALandedColumnCopyLooksJustLikeTheColumn() throws {
        let e = BoardKeys("Intro\n\n<!-- board -->\n- To do\n  - Alpha card\n  - [x] Beta card\n    - a detail\n- Empty\n\nAfter\n")
        defer { e.close() }
        let window = BoardKeysWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300), styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let board = try XCTUnwrap(e.c.board)
        let size = CGSize(width: BoardMetrics.columnWidth, height: 220)
        func render(_ view: some View) -> NSBitmapImageRep {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            e.spin(0.3)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        for (i, column) in board.columns.enumerated() {
            let resting = render(BoardColumnView(controller: e.c, column: column, cards: column.cards, index: i, count: board.columns.count)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Color(nsColor: e.c.style.palette.page)))
            let landed = render(BoardColumnCopy(controller: e.c, column: column, index: i, count: board.columns.count, size: size, lift: 0))
            XCTAssertEqual(resting.pixelsWide, landed.pixelsWide)
            XCTAssertEqual(resting.pixelsHigh, landed.pixelsHigh)
            var differing = 0
            for y in 0..<min(resting.pixelsHigh, landed.pixelsHigh) {
                for x in 0..<min(resting.pixelsWide, landed.pixelsWide) {
                    var a = [Int](repeating: 0, count: 4), b = [Int](repeating: 0, count: 4)
                    resting.getPixel(&a, atX: x, y: y)
                    landed.getPixel(&b, atX: x, y: y)
                    if zip(a, b).contains(where: { abs($0 - $1) > 2 }) { differing += 1 }
                }
            }
            XCTAssertEqual(differing, 0, "\(column.title.text): the landed copy differs from the column in \(differing) pixels")
        }
    }

    // MARK: Nothing moves as editing starts

    /// The field that edits a card is exactly as tall as the text it takes the place of, for
    /// every font (SwiftUI sets some fonts' lines a point further apart than TextKit does), from
    /// its first measurement on.
    func testTheFieldIsExactlyAsTallAsTheTextItTakesThePlaceOf() {
        var fonts: [NSFont] = [11, 12, 14, 16].map { NSFont.systemFont(ofSize: $0) }
        for size: CGFloat in [12, 14, 18] {
            fonts.append(NSFont(descriptor: NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)!, size: size)!)
        }
        fonts.append(.monospacedSystemFont(ofSize: 16, weight: .semibold))
        let strings = ["Alpha", "Gamma card with a longer title that wraps",
                       "Gamma card with a longer title that wraps onto a second line in its column", ""]
        for font in fonts {
            for spacing: CGFloat in [0, 1] {
                for string in strings {
                    let text = Text(string.isEmpty ? " " : string).font(Font(font)).lineSpacing(spacing)
                        .fixedSize(horizontal: false, vertical: true).frame(width: 232, alignment: .leading)
                    let expected = NSHostingView(rootView: text).fittingSize.height
                    // Just made, with no frame yet, as when a card starts being edited.
                    let field = BoardFieldTextView(frame: .zero)
                    field.font = font
                    field.lineSpacing = spacing
                    field.extraLineHeight = BoardTextField.extraLineHeight(for: font)
                    field.string = string
                    XCTAssertEqual(field.fittingHeight(width: 232), expected, "\(font.fontName) \(font.pointSize), spacing \(spacing): \(string)")
                }
            }
        }
    }

    func testStartingToEditACardMovesNothing() throws {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        let height = e.view.frame.height
        let frames = e.c.cardFrames
        for line in [3, 5, 7, 8] {
            e.begin(line: line)
            e.spin(0.3)
            XCTAssertEqual(e.view.frame.height, height, "line \(line): the board keeps its height")
            for (id, frame) in frames {
                XCTAssertEqual(e.c.cardFrames[id], frame, "line \(line): every card keeps its place and size")
            }
            e.press(.esc)
        }
    }

    /// A column measured short for a moment (as a field is laid out, say) and then right again
    /// leaves the board at the right height: the glide towards the short one stops.
    func testABoardEndsAtTheHeightItLastAskedFor() {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        e.spin(0.3)
        let height = e.view.frame.height
        e.tv.boardView(e.view, wantsHeight: height - 35)
        e.tv.boardView(e.view, wantsHeight: height)
        e.spin(0.5)
        XCTAssertEqual(e.view.frame.height, height)
    }

    /// A column's title is drawn on one line; it's edited on one line too, the text sliding
    /// along under the caret, so the cards under it stay where they are.
    func testALongColumnTitleIsEditedOnOneLine() throws {
        let e = BoardKeys("Intro\n\n<!-- board -->\n- A really long column title that keeps going well past the column width\n  - Alpha card\n- Done\n\nAfter\n")
        defer { e.close() }
        let alpha = e.uid(line: 2)
        let before = try XCTUnwrap(e.c.cardFrames[alpha])
        e.begin(line: 1)
        let field = try XCTUnwrap(e.field)
        XCTAssertEqual(e.c.cardFrames[alpha], before, "the cards stay put")
        XCTAssertLessThan(field.frame.height, 2 * BoardTextField.firstBaseline(for: field.font!), "one line")
        XCTAssertLessThan(field.textContainerOrigin.x, 0, "the end of the title, where the caret is, is in view")
        field.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertEqual(field.textContainerOrigin.x, 0, "and its start, with the caret there")
    }

    // MARK: The page around boards

    func testTwoBoardsOnAPageAreEditedApart() {
        let page = "Intro\n\n" + Self.board + "\n\nMiddle\n\n" + Self.board + "\n\nAfter\n"
        let e = BoardKeys(page)
        defer { e.close() }
        XCTAssertEqual(e.tv.boardViews.count, 2)
        e.begin(line: 2)
        e.press(.ret)
        e.press(.backspace)
        e.press(.down, Self.moveKeys)
        e.press(.esc)
        let second = e.tv.boardViews[1]
        XCTAssertEqual((e.text as NSString).substring(with: second.sourceRange), Self.board, "the second board is as it was")
        XCTAssertTrue(e.inSync)
        XCTAssertTrue(e.text.hasSuffix("\n\nMiddle\n\n" + Self.board + "\n\nAfter\n"))
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: e.afterBoard, length: 0), "Esc left the first board")
    }

    // MARK: Fuzz

    /// Random keys, as a writer might press them: after each, the page holds the board exactly as
    /// it's drawn, its text outside the board is untouched, the layout's glyphs match the text,
    /// and the keyboard is either in the field of the item being edited or in the page (never
    /// lost in between).
    func testRandomKeysKeepThePageTheBoardAndTheFocusInStep() {
        fuzz(seed: 20261209)
    }

    func fuzz(seed: UInt64, steps: Int = 220) {
        let e = BoardKeys(Self.page)
        defer { e.close() }
        var rng = SeededRNG(state: seed)
        var log: [String] = []
        e.begin(line: 2)
        for step in 0..<steps {
            let roll = Int.random(in: 0..<100, using: &rng)
            switch roll {
            case 0..<24:
                let s = String((0..<Int.random(in: 1...3, using: &rng)).map { _ in "abcdefg xyz".randomElement(using: &rng)! })
                log.append("type(\(s))"); e.type(s, wait: 0.03)
            case 24..<34: log.append("return"); e.press(.ret, wait: 0.03)
            case 34..<44: log.append("backspace"); e.press(.backspace, wait: 0.03)
            case 44..<47: log.append("delete"); e.press(.delete, wait: 0.03)
            case 47..<52: log.append("tab"); e.press(.tab, wait: 0.03)
            case 52..<57: log.append("backtab"); e.press(.backtab, wait: 0.03)
            case 57..<63: log.append("up"); e.press(.up, wait: 0.03)
            case 63..<69: log.append("down"); e.press(.down, wait: 0.03)
            case 69..<73: log.append("left"); e.press(.left, wait: 0.03)
            case 73..<77: log.append("right"); e.press(.right, wait: 0.03)
            case 77..<85:
                let k = [BoardKeys.Key.up, .down, .left, .right].randomElement(using: &rng)!
                log.append("move \(k)"); e.press(k, Self.moveKeys, wait: 0.03)
            case 85..<90: log.append("undo"); e.undo(wait: 0.03)
            case 90..<93: log.append("redo"); e.redo(wait: 0.03)
            default: log.append("esc"); e.press(.esc, wait: 0.03)
            }
            e.spin(0.1)
            let trail = log.suffix(8).joined(separator: ", ")
            guard e.check("step \(step) after \(trail)") else { return }
            if e.c.editingID == nil, let board = e.c.board {
                // Back into the board: a random item.
                let item = board.items.randomElement(using: &rng)!
                log.append("edit \(item.text)")
                e.c.beginEditing(id: item.uid, caret: .end)
                e.spin(0.15)
                e.endEvent()
                guard e.check("step \(step) after editing \(item.text)") else { return }
            }
        }
    }
}

/// A board page in a window that's never shown: borderless, far off every display, never ordered
/// in, and deaf to the mouse. Keys are sent to it as events.
@MainActor
final class BoardKeys {
    enum Key { case ret, backspace, delete, tab, backtab, esc, up, down, left, right }

    let controller = EditorController()
    let window: NSWindow
    var tv: TypeTextView { controller.textView! }
    var view: BoardBlockView { tv.boardViews[0] }
    var c: BoardController { view.controller }
    var text: String { tv.string }

    init(_ markdown: String) {
        var config = AppSettings.shared.editorConfig
        // The test host reads the user's display settings: pin the font.
        config.fontChoice = .sans
        config.fontSize = 16
        config.bodyWeight = .regular
        config.focusMode = false
        config.typewriterScrolling = false
        config.smartQuotes = false; config.smartDashes = false; config.smartArrows = false
        config.smartEllipses = false; config.autoCapitalize = false
        config.typingSounds = false
        config.hideCaret = false
        let root = EditorTextView(text: .constant(markdown), config: config, controller: controller)
            .frame(width: 1000, height: 900)
        window = BoardKeysWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1000, height: 900), styleMask: [.borderless],
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: root)
        window.layoutIfNeeded()
        spin(0.5)
        window.makeFirstResponder(tv)
    }

    func close() { window.close() }
    func spin(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    var field: BoardFieldTextView? { window.firstResponder as? BoardFieldTextView }
    var editing: String? { c.editingID.flatMap { c.board?.item(withID: $0)?.text } }
    var afterBoard: Int { NSMaxRange(view.sourceRange) + 1 }
    var inSync: Bool {
        let r = view.sourceRange, ns = text as NSString
        return NSMaxRange(r) <= ns.length && ns.substring(with: r) == c.source
    }

    func uid(line: Int) -> Int { c.board!.item(atLine: line)!.uid }
    func uid(text: String) -> Int { c.board!.items.first { $0.text == text }!.uid }

    func begin(line: Int) {
        c.beginEditing(line: line)
        spin(0.3)
        endEvent()
    }

    /// The keyboard goes to a new field once SwiftUI has drawn it, a moment after the key that
    /// made it (on a busy Mac, longer than a test's pause): waits out that moment.
    func settle() {
        let deadline = Date().addingTimeInterval(1.5)
        func settled() -> Bool {
            if let id = c.editingID { return c.fieldHasFocus(id: id) }
            return window.firstResponder === tv
        }
        while !settled(), Date() < deadline { spin(0.02) }
    }

    /// What the app's event loop does after each event: Undo's group for it closes, so each key
    /// is its own step. (A test's run loop never closes it, and one Undo would take back them all.)
    func endEvent() {
        settle()
        let end = NSSelectorFromString("_processEndOfEventNotification:")
        for um in [tv.undoManager, field?.undoManager] {
            guard let um, um.responds(to: end) else { continue }
            um.perform(end, with: nil)
        }
    }

    func press(_ key: Key, _ flags: NSEvent.ModifierFlags = [], wait: TimeInterval = 0.25) {
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        switch key {
        case .ret: send(36, "\r", flags)
        case .backspace: send(51, "\u{7f}", flags)
        case .delete: send(117, "\u{F728}", flags.union(.function))
        case .tab: send(48, "\t", flags)
        case .backtab: send(48, "\u{19}", flags.union(.shift))
        case .esc: send(53, "\u{1b}", flags)
        case .up: send(126, "\u{F700}", flags.union(arrows))
        case .down: send(125, "\u{F701}", flags.union(arrows))
        case .left: send(123, "\u{F702}", flags.union(arrows))
        case .right: send(124, "\u{F703}", flags.union(arrows))
        }
        spin(wait)
        endEvent()
    }

    /// Typing, each character its own key event (typing in one card still undoes as one step,
    /// as the field coalesces it).
    func type(_ s: String, wait: TimeInterval = 0.1) {
        for ch in s { send(0, String(ch), []); endEvent() }
        spin(wait)
        endEvent()
    }

    /// As the Edit menu's Undo does: the action, up the responder chain.
    func undo(wait: TimeInterval = 0.25) { perform(Selector(("undo:"))); spin(wait); endEvent() }
    func redo(wait: TimeInterval = 0.25) { perform(Selector(("redo:"))); spin(wait); endEvent() }

    private func perform(_ action: Selector) {
        if let r = window.firstResponder, r.tryToPerform(action, with: nil) { return }
        NSApp.sendAction(action, to: nil, from: nil)
    }

    private func send(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        if flags.contains(.command), window.performKeyEquivalent(with: event) { return }
        window.sendEvent(event)
    }

    /// Drags a card by the pointer model, from its middle to over `column`, and drops it.
    func drag(_ id: Int, toColumn column: Int) throws {
        let from = try XCTUnwrap(c.cardFrames[id])
        let to = try XCTUnwrap(c.columnFrames[column])
        let start = CGPoint(x: from.midX - c.scrollX, y: from.minY + 10)
        c.beginCardDrag(id: id, at: start)
        c.moveDrag(to: CGPoint(x: to.midX - c.scrollX, y: to.minY + 60))
        spin(0.2)
        c.endDrag()
        spin(0.3)
        endEvent()
    }

    /// The board's fields: the item each edits, and whether it's live and in the window.
    var fields: String {
        var out: [String] = []
        func walk(_ v: NSView) {
            if let f = v as? BoardFieldTextView, let co = f.field {
                out.append("[\(co.parent.id) '\(f.string)' live=\(co.isLive) window=\(f.window != nil)]")
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return out.joined(separator: " ")
    }

    /// Whether the page, the board and the keyboard agree (reporting what doesn't).
    func check(_ when: String) -> Bool {
        var ok = true
        func fail(_ what: String) { XCTFail("\(when): \(what)"); ok = false }
        if !inSync { fail("the page doesn't hold the board as drawn:\n\(text)") }
        if Board(source: c.source) == nil { fail("the board's source isn't a board:\n\(c.source)") }
        if !text.hasPrefix("Intro\n\n<!-- board -->\n") || !text.hasSuffix("\n\nAfter\n") { fail("the text around the board changed:\n\(text)") }
        if let lm = tv.layoutManager, let count = glyphTreeCharacterCount(lm), count != (text as NSString).length {
            fail("the layout holds \(count) characters, the text \((text as NSString).length)")
        }
        settle()
        if let id = c.editingID {
            if !c.fieldHasFocus(id: id) {
                fail("editing \(editing ?? "?") (line \(c.board?.item(withID: id)?.line ?? -1)) but the keyboard is with \(String(describing: window.firstResponder)); fields: \(fields) in\n\(c.source)")
            }
        } else if window.firstResponder !== tv {
            fail("editing nothing, and the keyboard isn't in the page: \(String(describing: window.firstResponder))")
        }
        return ok
    }
}

final class BoardKeysWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
}
