import XCTest
@testable import TypeApp

/// The threads of an outline (TypeTextView+Threads): a hairline from an item's bullet, number or box
/// down to the last line under it. And the lines written under an item, which sit under its text.
@MainActor
final class ListThreadTests: XCTestCase {
    private func at(_ e: LiveEditor, _ substring: String) -> Int {
        let ns = e.text as NSString
        let r = ns.range(of: substring)
        precondition(r.location != NSNotFound, substring)
        return ns.lineRange(for: NSRange(location: r.location, length: 0)).location
    }

    private func threads(_ e: LiveEditor, _ substring: String) -> [NSRect] {
        let map = e.tv.blockMap
        guard let i = map.itemIndex(at: at(e, substring)) else { return [] }
        return e.tv.listThreadRects(map.items[i])
    }

    /// The item's thread, when it is one unbroken line.
    private func thread(_ e: LiveEditor, _ substring: String, file: StaticString = #filePath, line: UInt = #line) -> NSRect? {
        let all = threads(e, substring)
        XCTAssertLessThanOrEqual(all.count, 1, "\(substring): one unbroken thread", file: file, line: line)
        return all.first
    }

    /// The used rect (view coordinates) of the line fragments of the line holding `substring`.
    private func used(_ e: LiveEditor, _ substring: String) -> (first: NSRect, last: NSRect) {
        let lm = e.tv.layoutManager!
        lm.ensureLayout(for: e.tv.textContainer!)
        let ns = e.text as NSString
        var line = ns.lineRange(for: NSRange(location: ns.range(of: substring).location, length: 0))
        if ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        let o = e.tv.textContainerOrigin
        let first = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: line.location), effectiveRange: nil)
        let last = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: NSMaxRange(line) - 1), effectiveRange: nil)
        return (first.offsetBy(dx: o.x, dy: o.y), last.offsetBy(dx: o.x, dy: o.y))
    }

    /// Where the glyph of character `index` is drawn (view coordinates, its left edge).
    private func glyphX(_ e: LiveEditor, _ index: Int) -> CGFloat {
        let lm = e.tv.layoutManager!
        lm.ensureLayout(for: e.tv.textContainer!)
        let g = lm.glyphIndexForCharacter(at: index)
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x + e.tv.textContainerOrigin.x
    }

    private func assertCrisp(_ t: NSRect, under ink: NSRect, scale: CGFloat, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(t.width, 1 / scale, accuracy: 0.0001, "\(message): a device pixel wide", file: file, line: line)
        for v in [t.minX, t.minY, t.maxY] {
            XCTAssertEqual((v * scale).rounded(), v * scale, accuracy: 0.0001, "\(message): on the pixel grid", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(abs(t.midX - ink.midX), 0.5 / scale + 0.0001, "\(message): centred under the marker", file: file, line: line)
        XCTAssertGreaterThan(t.minY, ink.maxY, "\(message): starts below the marker", file: file, line: line)
    }

    private let page = """
    - parent
        - child one
        - child two
            - grandchild
        a note under the parent
    - sibling
    1. numbered
        1. sub
    - [ ] task
        - [x] done
    after

    """

    /// A thread runs from the bullet, number or box down to the last line under the item: a device
    /// pixel wide on the pixel grid, centred under the marker, clear of the halo, under the text.
    func testAThreadRunsFromTheMarkerDownToTheLastLineUnderTheItem() throws {
        for font in [FontChoice.sans, .serif] {
            let e = LiveEditor(page) { $0.fontChoice = font }
            defer { e.close() }
            let scale = e.window.backingScaleFactor
            let parent = at(e, "- parent")
            let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(parent))
            let t = try XCTUnwrap(thread(e, "- parent"), "\(font)")
            assertCrisp(t, under: ring.ink, scale: scale, "\(font) bullet")
            let halo = BulletHaloView.haloDiameter(ring: ring.rect, room: e.tv.bulletHaloRoom(parent, ink: ring.ink))
            XCTAssertGreaterThanOrEqual(t.minY, ring.ink.midY + halo / 2, "\(font): clear of the halo")
            XCTAssertEqual(t.maxY, used(e, "a note under").last.maxY, accuracy: 0.5 / scale, "\(font): down to the note, the last line under it")
            // A nested item with children has its own; one with nothing under it has none.
            let two = try XCTUnwrap(thread(e, "- child two"))
            assertCrisp(two, under: try XCTUnwrap(e.tv.foldedBulletRingRect(at(e, "- child two"))).ink, scale: scale, "\(font) nested")
            XCTAssertEqual(two.maxY, used(e, "grandchild").last.maxY, accuracy: 0.5 / scale)
            XCTAssertGreaterThan(two.minX, t.maxX)
            for leaf in ["- child one", "- sibling", "- grandchild", "1. sub", "- [x] done"] { XCTAssertNil(thread(e, leaf), leaf) }
            // Under a number and a box.
            let number = try XCTUnwrap(thread(e, "1. numbered"))
            assertCrisp(number, under: try XCTUnwrap(e.tv.foldedBulletRingRect(at(e, "1. numbered"))).ink, scale: scale, "\(font) number")
            XCTAssertEqual(number.maxY, used(e, "1. sub").last.maxY, accuracy: 0.5 / scale)
            let task = try XCTUnwrap(thread(e, "- [ ] task"))
            assertCrisp(task, under: try XCTUnwrap(e.tv.foldedBulletRingRect(at(e, "- [ ] task"))).ink, scale: scale, "\(font) box")
            XCTAssertEqual(task.maxY, used(e, "- [x] done").last.maxY, accuracy: 0.5 / scale)
            XCTAssertLessThan(task.maxY, used(e, "after").first.minY, "it stops before the line after the list")
        }
    }

    /// The thread is drawn: its pixels in the thread's colour, crisp (the pixels beside it are the page's).
    func testTheThreadIsDrawnCrisp() throws {
        let e = LiveEditor(page)
        defer { e.close() }
        let tv = e.tv
        let t = try XCTUnwrap(thread(e, "- parent"))
        let area = NSRect(x: t.minX - 4, y: t.midY - 2, width: 8, height: 4)
        tv.drawsBackground = true
        tv.backgroundColor = tv.palette.page
        let rep = try XCTUnwrap(tv.bitmapImageRepForCachingDisplay(in: area))
        tv.cacheDisplay(in: area, to: rep)
        let scale = CGFloat(rep.pixelsWide) / area.width
        let column = Int(((t.minX - area.minX) * scale).rounded())
        let row = rep.pixelsHigh / 2
        func gray(_ x: Int) -> CGFloat { rep.colorAt(x: x, y: row)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? -1 }
        let page = gray(0)
        XCTAssertGreaterThan(abs(gray(column) - page), 0.04, "the thread shows")
        XCTAssertEqual(gray(column - 1), page, accuracy: 0.01, "nothing bleeds to its left")
        XCTAssertEqual(gray(column + 1), page, accuracy: 0.01, "nor to its right")
    }

    /// No thread for a folded item (its ring says what it hides) nor for what the fold hides; the
    /// item zoomed into is the title and has none, the items under it keep theirs.
    func testNoThreadForAFoldedItemOrTheZoomedTitle() throws {
        let e = LiveEditor(page)
        defer { e.close() }
        e.tv.fold(at(e, "- parent"), animated: false)
        e.spin(0.1)
        XCTAssertNil(thread(e, "- parent"), "folded")
        XCTAssertNil(thread(e, "- child two"), "hidden by the fold")
        XCTAssertNotNil(thread(e, "1. numbered"))
        e.tv.unfold(at(e, "- parent"), animated: false)
        e.spin(0.1)
        XCTAssertNotNil(thread(e, "- parent"))
        XCTAssertTrue(e.tv.zoom(into: at(e, "- parent"), animated: false))
        e.spin(0.1)
        XCTAssertNil(thread(e, "- parent"), "the title")
        let two = try XCTUnwrap(thread(e, "- child two"), "an item under the title")
        XCTAssertEqual(two.maxY, used(e, "grandchild").last.maxY, accuracy: 0.5)
        XCTAssertNil(thread(e, "1. numbered"), "outside the zoom")
        e.tv.zoomOut(animated: false)
        e.spin(0.1)
        XCTAssertNotNil(thread(e, "- parent"))
        XCTAssertEqual(e.text, page)
    }

    /// A line written under an item sits under the item's text, its wrapped lines too; one under a
    /// nested item under that item's text. The text never changes.
    func testLinesUnderAnItemSitUnderItsText() {
        let long = String(repeating: "a note long enough to wrap onto another line under the item ", count: 4)
        let md = "- item\n    \(long)\n    - child\n        under the child\n- [ ] task\n    under the task\n1. one\n    under one\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let ns = e.text as NSString
        let itemText = glyphX(e, ns.range(of: "item").location)
        let note = ns.range(of: long)
        XCTAssertEqual(glyphX(e, note.location), itemText, accuracy: 0.5, "the note's first line")
        let lm = e.tv.layoutManager!
        let rows = used(e, long.prefix(20).description)
        XCTAssertGreaterThan(rows.last.minY, rows.first.minY, "it wraps")
        var wrapped = NSRange()
        _ = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: note.location), effectiveRange: &wrapped)
        XCTAssertEqual(glyphX(e, lm.characterIndexForGlyph(at: NSMaxRange(wrapped))), itemText, accuracy: 0.5, "its wrapped lines")
        XCTAssertEqual(glyphX(e, ns.range(of: "under the child").location), glyphX(e, ns.range(of: "child").location), accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "under the task").location), glyphX(e, ns.range(of: "task").location), accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "under one").location), glyphX(e, ns.range(of: "one").location), accuracy: 0.5)
        XCTAssertEqual(e.text, md)
    }

    /// The indentation of a line under an item is hidden like an item's bullet: the caret steps
    /// over it (a tab or a single space too), Home goes to the text, Backspace there takes the
    /// indentation away, and Delete at the end of the line above joins the text without it.
    func testTheCaretKeepsOutOfTheHiddenIndentation() {
        let md = "- Last\n\ttab note\n- two\n    four note\n"
        let e = RegressionEditor(md)
        defer { e.close() }
        let tab = e.index(of: "tab note")
        e.caret(tab - 1)
        XCTAssertEqual(e.sel.location, tab, "never inside the indentation")
        e.command(#selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "\n\ttab"), "Left from the text goes on to the line above")
        e.command(#selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(e.sel.location, tab, "and Right comes back to the text")
        e.caret(e.index(of: "four note") + 9)
        e.command(#selector(NSResponder.moveToBeginningOfLine(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "four note"))
        e.command(#selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "\n    four"))
        e.caret(e.index(of: "four note"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- Last\n\ttab note\n- two\nfour note\n")
        e.undo.undo()
        XCTAssertEqual(e.text, md)
        e.caret(e.index(of: "\n\ttab"))
        e.command(#selector(NSResponder.deleteForward(_:)))
        XCTAssertEqual(e.text, "- Lasttab note\n- two\n    four note\n")
    }

    /// Return on a line under an item keeps the new line there, indented as it is (the indentation
    /// is hidden, so a line without it would jump out to the margin): at the end, in the middle and
    /// at the start of the text, through bold, under a tab. Return on a line left empty ends the
    /// note, as on an empty item. Each is one undo step.
    func testReturnOnALineUnderAnItemKeepsItThere() {
        let md = "- Groceries\n    a note written here\n\tand a tab note\n- next\n"
        let e = RegressionEditor(md)
        defer { e.close() }
        func returnAt(_ location: Int, _ expected: String, caret: String, file: StaticString = #filePath, line: UInt = #line) {
            e.caret(location)
            e.type("\n")
            XCTAssertEqual(e.text, expected, file: file, line: line)
            XCTAssertEqual(e.sel, NSRange(location: e.index(of: caret), length: 0), "the caret before \(caret.debugDescription)", file: file, line: line)
            if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, (e.text as NSString).length, file: file, line: line) }
            e.undo.undo()
            XCTAssertEqual(e.text, md, "one undo step", file: file, line: line)
        }
        returnAt(e.index(of: "\n\tand"), "- Groceries\n    a note written here\n    \n\tand a tab note\n- next\n", caret: "\n\tand")
        returnAt(e.index(of: " written"), "- Groceries\n    a note\n    written here\n\tand a tab note\n- next\n", caret: "written")
        returnAt(e.index(of: "a note"), "- Groceries\n    \n    a note written here\n\tand a tab note\n- next\n", caret: "a note")
        returnAt(e.index(of: " tab note"), "- Groceries\n    a note written here\n\tand a\n\ttab note\n- next\n", caret: "tab note")
        // What is typed after it sits under the item's text.
        e.caret(e.index(of: "\n\tand"))
        e.type("\nmore")
        XCTAssertEqual(e.text, "- Groceries\n    a note written here\n    more\n\tand a tab note\n- next\n")
        let lm = e.tv.layoutManager!
        lm.ensureLayout(for: e.tv.textContainer!)
        func x(_ i: Int) -> CGFloat {
            let g = lm.glyphIndexForCharacter(at: i)
            return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x
        }
        XCTAssertEqual(x(e.index(of: "more")), x(e.index(of: "Groceries")), accuracy: 0.5)
        // Return twice ends the note.
        e.type("\n")
        XCTAssertEqual(e.text, "- Groceries\n    a note written here\n    more\n    \n\tand a tab note\n- next\n")
        e.type("\n")
        XCTAssertEqual(e.text, "- Groceries\n    a note written here\n    more\n\n\tand a tab note\n- next\n")
        XCTAssertEqual(e.sel.location, e.index(of: "\n\n\tand") + 1, "at the margin")
        // Through a bold span: both halves stay under the item, the span closed and reopened.
        let bold = "- item\n    a **bold text** here\n"
        let b = RegressionEditor(bold)
        defer { b.close() }
        b.caret(b.index(of: " text**"))
        b.type("\n")
        let lines = b.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4, b.text)
        XCTAssertTrue(lines[1].hasPrefix("    a **bold"), b.text)
        XCTAssertTrue(lines[2].hasPrefix("    **") && lines[2].hasSuffix("text** here"), b.text)
    }

    /// A line of blanks right under an item's lines is the item's (the caret stays under its text
    /// when a note's last character goes); far below a list it is the page's, as before.
    func testABlankLineIsTheItemsOnlyRightUnderIt() throws {
        let md = "- item\n    n\n\n\n  \nafter\n"
        let e = RegressionEditor(md)
        defer { e.close() }
        let lm = e.tv.layoutManager!
        func caretX(_ i: Int) -> CGFloat {
            lm.ensureLayout(for: e.tv.textContainer!)
            let g = lm.glyphIndexForCharacter(at: i)
            return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x
        }
        let text = caretX(e.index(of: "item"))
        let note = e.index(of: "n\n\n")
        XCTAssertEqual(caretX(note), text, accuracy: 0.5)
        e.caret(note + 1)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        e.spin(0.05)
        XCTAssertEqual(e.text, "- item\n    \n\n\n  \nafter\n")
        XCTAssertEqual(e.sel.location, note)
        let blankCaret = try XCTUnwrap(e.tv.caretFrame()).midX
        e.caret(e.index(of: "item"))
        XCTAssertEqual(blankCaret, try XCTUnwrap(e.tv.caretFrame()).midX, accuracy: 0.01, "the caret stays under the item's text")
        let far = e.index(of: "  \nafter")
        XCTAssertNil(e.attr(.typeHiddenPrefix, at: far), "a blank line far below keeps its blanks")
    }

    /// On a line of nothing but hidden characters (a blank line under an item, an empty heading)
    /// the caret is where the first character typed goes, not a point after it.
    func testTheCaretOnALineOfHiddenCharactersIsWhereTypingStarts() throws {
        for (md, at) in [("- item\n    \nafter\n", "    \n"), ("# \n\nbody\n", "# \n")] {
            let e = RegressionEditor(md)
            defer { e.close() }
            let start = e.index(of: at) + (at as NSString).length - 1
            e.caret(start)
            e.spin(0.05)
            let before = try XCTUnwrap(e.tv.caretFrame()).midX
            e.type("W")
            e.caret(start)
            e.spin(0.05)
            XCTAssertEqual(try XCTUnwrap(e.tv.caretFrame()).midX, before, accuracy: 0.01, md.debugDescription)
        }
    }

    /// A code block, quote or table nested in an item is drawn across where the thread would run:
    /// the thread breaks around it, running beside the lines above and below, never over it.
    func testTheThreadBreaksAroundABlockNestedInTheItem() throws {
        let md = """
        - item with code:

            ```
            let x = 1
            ```

        - item with quote
            > quoted inside
        - item with both
            - child
            ```
            code
            ```
            - after
            | a | b |
            |---|---|
            | 1 | 2 |
            last note
        end

        """
        for font in [FontChoice.sans, .serif] {
            let e = LiveEditor(md) { $0.fontChoice = font }
            defer { e.close() }
            let scale = e.window.backingScaleFactor
            XCTAssertEqual(threads(e, "- item with code"), [], "\(font): nothing beside the code block")
            XCTAssertEqual(threads(e, "- item with quote"), [], "\(font): nor over the quote")
            let both = threads(e, "- item with both")
            XCTAssertEqual(both.count, 3, "\(font): \(both)")
            guard both.count == 3 else { continue }
            let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(at(e, "- item with both")))
            assertCrisp(both[0], under: ring.ink, scale: scale, "\(font) first")
            XCTAssertEqual(both[0].maxY, used(e, "- child").last.maxY, accuracy: 0.5 / scale)
            XCTAssertEqual(both[1].minY, used(e, "- after").first.minY, accuracy: 0.5 / scale)
            XCTAssertEqual(both[1].maxY, used(e, "- after").last.maxY, accuracy: 0.5 / scale)
            XCTAssertEqual(both[2].minY, used(e, "last note").first.minY, accuracy: 0.5 / scale)
            XCTAssertEqual(both[2].maxY, used(e, "last note").last.maxY, accuracy: 0.5 / scale)
            for t in both {
                XCTAssertEqual(t.minX, both[0].minX)
                XCTAssertEqual(t.width, 1 / scale, accuracy: 0.0001)
                for block in ["    ```\n    code", "    code\n", "    ```\n    - after", "| a | b |", "|---|", "| 1 | 2 |"] {
                    let band = used(e, block)
                    XCTAssertFalse(t.intersects(NSRect(x: t.minX, y: band.first.minY, width: t.width, height: band.last.maxY - band.first.minY)),
                                   "\(font): the thread keeps off \(block.debugDescription)")
                }
            }
        }
    }

    /// Right to left: the thread hangs from the bullet at the right.
    func testRightToLeftThreads() throws {
        let md = "- عنصر أول\n    - عنصر ثانٍ\n    ملاحظة تحت العنصر\n- ثالث\n"
        let e = LiveEditor(md) { $0.direction = .rightToLeft }
        defer { e.close() }
        let scale = e.window.backingScaleFactor
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(0))
        let t = try XCTUnwrap(thread(e, "- عنصر أول"))
        XCTAssertGreaterThan(t.minX, e.tv.bounds.midX, "at the right")
        assertCrisp(t, under: ring.ink, scale: scale, "rtl")
        XCTAssertEqual(t.maxY, used(e, "ملاحظة").last.maxY, accuracy: 0.5 / scale)
    }

    /// A Hebrew item with children in an English list runs as its list does: its thread hangs from its
    /// bullet at the left, crisp, down to its last child, under its English sibling's thread's column.
    func testAHebrewItemInAnEnglishListHasItsThreadAtTheLeft() throws {
        let md = "- Groceries\n    - חלב ומוצרים\n        - גבינה\n    - bread\n        - rye\n- Other\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.3)
        let scale = e.window.backingScaleFactor
        let hebrew = at(e, "    - חלב"), bread = at(e, "    - bread")
        let t = try XCTUnwrap(thread(e, "    - חלב"))
        assertCrisp(t, under: try XCTUnwrap(e.tv.foldedBulletRingRect(hebrew)).ink, scale: scale, "hebrew")
        XCTAssertLessThan(t.minX, e.tv.bounds.midX, "at the left")
        XCTAssertEqual(t.maxY, used(e, "גבינה").last.maxY, accuracy: 0.5 / scale)
        XCTAssertEqual(t.minX, try XCTUnwrap(thread(e, "    - bread")).minX, accuracy: 0.0001, "in its sibling's column")
        XCTAssertNotNil(e.tv.foldedBulletRingRect(bread))
    }
}
