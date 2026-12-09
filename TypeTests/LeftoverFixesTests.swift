import XCTest
@testable import TypeApp

/// Code Block asked for in a table cell; blocks asked for on a list item's line (a table nested under
/// the item, drawn, edited and moved as well as one at the margin, left to right and right to left);
/// ⌥-arrows in a paragraph that runs otherwise than the page; diagrams and images nested under an item.
@MainActor
final class LeftoverFixesTests: XCTestCase {
    typealias Cmd = NSResponder

    /// A test editor with its fonts pinned (the test host reads the user's preferences).
    private func editor(_ md: String, baseURL: URL? = nil, direction: WritingDirection = .natural) -> RegressionEditor {
        RegressionEditor(md, baseURL: baseURL) { c in
            c.fontChoice = .sans
            c.bodyWeight = .regular
            c.headingFamily = ""
            c.codeFamily = ""
            c.direction = direction
        }
    }

    private func tables(_ e: RegressionEditor) -> [NSRange] { MarkdownStyler.scanBlocks(e.text as NSString).tables }

    /// Where `s` is in the text, plus `offset`; -1 when it isn't there, so an assertion fails rather than the run.
    private func position(_ e: RegressionEditor, of s: String, plus offset: Int = 0) -> Int {
        let i = e.index(of: s)
        return i == NSNotFound ? -1 : i + offset
    }

    private func slash(_ e: RegressionEditor, _ id: String) {
        e.type("/")
        XCTAssertNotNil(e.controller.slash, "the slash menu opens")
        e.type(id)
        guard let command = EditorController.slashCommands.first(where: { $0.id == id }) else { return XCTFail(id) }
        e.event { e.controller.runSlash(command) }
    }

    /// The editor drawn at 2x, the page as its background.
    private func render2x(_ e: RegressionEditor) throws -> NSBitmapImageRep {
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        tv.drawsBackground = true
        tv.backgroundColor = tv.palette.page
        tv.caretOverlay.isHidden = true
        let height = tv.layoutManager!.usedRect(for: tv.textContainer!).maxY + tv.textContainerOrigin.y + 16
        let rect = NSRect(x: 0, y: 0, width: tv.bounds.width, height: height)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = rect.size
        tv.cacheDisplay(in: rect, to: rep)
        return rep
    }

    /// Whether the pixel at (x, y) is the page: the colour the rep has at the window's edge on that row.
    private func isPage(_ rep: NSBitmapImageRep, _ e: RegressionEditor, x: CGFloat, y: CGFloat) -> Bool {
        let row = Int((y * 2).rounded(.down))
        guard let c = rep.colorAt(x: Int((x * 2).rounded(.down)), y: row), let page = rep.colorAt(x: 2, y: row) else { return false }
        return abs(c.redComponent - page.redComponent) < 0.01 && abs(c.greenComponent - page.greenComponent) < 0.01
            && abs(c.blueComponent - page.blueComponent) < 0.01
    }

    // MARK: 1. Code Block in a table cell

    func testCodeBlockInATableCellMakesTheCellsTextCode() {
        let md = "| a | b |\n| --- | --- |\n| one two | x |\n\nafter\n"
        let e = editor(md)
        defer { e.close() }
        e.caret(e.index(of: "one") + 1)
        e.event { e.controller.codeBlock() }
        let coded = "| a | b |\n| --- | --- |\n| `one` two | x |\n\nafter\n"
        XCTAssertEqual(e.text, coded, "the word at the caret turns code, in its cell: no fence splits the row")
        XCTAssertEqual(tables(e).count, 1)
        XCTAssertEqual(e.tv.tableContext(at: 2)?.rows.count, 3, "the table stays whole")
        e.event { e.controller.codeBlock() }
        XCTAssertEqual(e.text, md, "asked again over code, it turns back")
        e.undo.undo()
        XCTAssertEqual(e.text, coded, "each is one undo step")
        e.undo.undo()
        XCTAssertEqual(e.text, md)

        // The word the caret ends; a selection over two cells (each cell's text, the borders kept).
        e.caret(e.index(of: " x |") + 2)
        e.event { e.controller.codeBlock() }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one two | `x` |\n\nafter\n")
        e.undo.undo()
        e.select(NSRange(location: e.index(of: "two"), length: e.index(of: " |\n\nafter") - e.index(of: "two")))
        e.event { e.controller.codeBlock() }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one `two` | `x` |\n\nafter\n")
        XCTAssertEqual(tables(e).count, 1)
    }

    func testCodeBlockInAnEmptyCellTypesCode() {
        let e = editor("| a | b |\n| --- | --- |\n|   | x |\n")
        defer { e.close() }
        e.caret(e.index(of: "|   |") + 2)
        e.event { e.controller.codeBlock() }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n|   | x |\n", "nothing to turn: what is typed next is code")
        e.type("ab")
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| `ab`  | x |\n", "typed at the caret, in code; the cell's other blanks kept")
        XCTAssertEqual(tables(e).count, 1)
    }

    func testBlocksAskedForInATableGoAfterIt() {
        let md = "| a | b |\n| --- | --- |\n| one | x |\n\nafter\n"
        let e = editor(md)
        defer { e.close() }
        e.caret(e.index(of: "one") + 1)
        e.event { e.controller.table() }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one | x |\n\n|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n\nafter\n",
                       "Insert Table: a new table after this one, a blank line between")
        XCTAssertEqual(e.sel, NSRange(location: position(e, of: "|  |  |  |", plus: 2), length: 0), "the caret in its first cell")
        XCTAssertEqual(tables(e).count, 2)
        e.undo.undo()
        XCTAssertEqual(e.text, md)

        e.caret(e.index(of: "one") + 1)
        e.event { e.controller.divider() }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one | x |\n\n---\n\nafter\n", "Insert Divider: after the table")
        XCTAssertEqual(e.sel, NSRange(location: position(e, of: "one", plus: 1), length: 0), "the caret stays in its cell")
        e.undo.undo()

        for (name, action) in [("heading", { e.controller.heading(1) }), ("list", { e.controller.bulletList() }),
                               ("quote", { e.controller.quote() }), ("checklist", { e.controller.taskList() })] {
            e.caret(e.index(of: "one") + 1)
            e.event(action)
            XCTAssertEqual(e.text, md, "\(name): a table's row takes no line prefix")
        }

        // Images (pasted, dropped, Insert Image…): after the table too.
        let saved = ImageStore.Saved(fileURL: URL(fileURLWithPath: "/nonexistent/shot.png"), markdownPath: ".assets/shot.png", size: NSSize(width: 200, height: 100))
        e.caret(e.index(of: "one") + 1)
        e.event { e.tv.insertImages([saved]) }
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one | x |\n\n![shot](.assets/shot.png)\n\nafter\n")
        XCTAssertEqual(tables(e).count, 1)
    }

    func testBlocksAskedForInANestedTableStayInTheItem() {
        let md = "- item\n    | a | b |\n    | --- | --- |\n    | one | x |\n- next\n"
        let e = editor(md)
        defer { e.close() }
        e.caret(e.index(of: "one") + 1)
        e.event { e.controller.codeBlock() }
        XCTAssertEqual(e.text, "- item\n    | a | b |\n    | --- | --- |\n    | `one` | x |\n- next\n")
        e.undo.undo()
        e.caret(e.index(of: "one") + 1)
        e.event { e.controller.table() }
        XCTAssertEqual(e.text, "- item\n    | a | b |\n    | --- | --- |\n    | one | x |\n\n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n- next\n",
                       "the new table is as nested as the one it follows")
        XCTAssertEqual(e.sel, NSRange(location: position(e, of: "    |  |  |  |", plus: 6), length: 0))
    }

    // MARK: 2. Blocks asked for on a list item's line

    func testSlashTableOnAnItemsLineNestsItUnderTheItem() {
        let e = editor("- item\n- Shopping\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "Shopping"))
        slash(e, "table")
        XCTAssertEqual(e.text, "- item\n- Shopping\n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n- next\n",
                       "the table goes under the item, at its text; the item keeps its text, the command gone")
        XCTAssertEqual(e.sel, NSRange(location: position(e, of: "    |  |  |  |", plus: 6), length: 0), "the caret in the first cell")
        XCTAssertEqual(tables(e).count, 1)
        e.undo.undo()
        XCTAssertEqual(e.text, "- item\n- /tableShopping\n- next\n", "one undo step")

        // An item left with no text keeps its bullet, the table under it.
        let empty = editor("- item\n- \n- next\n")
        defer { empty.close() }
        empty.caret(empty.index(of: "- \n") + 2)
        slash(empty, "table")
        XCTAssertEqual(empty.text, "- item\n- \n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n- next\n")

        // Nested as what is already under the item is; a numbered item's, a nested item's.
        let kids = editor("- Parent\n  - kid\n1. one\n    - deep\n")
        defer { kids.close() }
        kids.caret(kids.index(of: "Parent"))
        slash(kids, "code")
        XCTAssertEqual(kids.text, "- Parent\n  ```\n  \n  ```\n  - kid\n1. one\n    - deep\n")
        XCTAssertEqual(kids.sel.location, position(kids, of: "```\n  \n", plus: 6), "the caret in the code")
        kids.caret(kids.index(of: "deep"))
        slash(kids, "table")
        XCTAssertTrue(kids.text.hasSuffix("    - deep\n        |  |  |  |\n        | --- | --- | --- |\n        |  |  |  |\n"), kids.text)
    }

    func testOtherBlocksOnAnItemsLineNestToo() {
        let expected = [
            "code": "- Shop\n    ```\n    \n    ```\n- next\n",
            "hr": "- Shop\n    ---\n- next\n",
            "board": "- Shop\n    <!-- board -->\n    - To do\n      - \n    - Doing\n    - Done\n\n- next\n",
            "comment": "- Shop<!--  -->\n- next\n",
        ]
        for (id, want) in expected {
            let e = editor("- Shop\n- next\n")
            defer { e.close() }
            e.caret(e.index(of: "\n- next"))
            e.controller.beginSlash(at: e.sel.location)
            e.type("/" + id)
            e.controller.beginSlash(at: e.sel.location - id.count - 1)
            e.controller.updateSlash()
            e.event { e.controller.runSlash(EditorController.slashCommands.first { $0.id == id }!) }
            e.spin(0.1)
            XCTAssertEqual(e.text, want, "/\(id)")
        }
        // Line styles keep to the Format menu's, without turning off what the line already is.
        for (id, md, want) in [("ul", "- a\n- b\n", "- a\n- b\n"), ("ol", "- a\n- b\n", "- a\n1. b\n"), ("todo", "- a\n- b\n", "- a\n- [ ] b\n"),
                               ("h2", "- a\n- b\n", "- a\n## b\n"), ("ul", "1. a\n2. b\n", "1. a\n- b\n")] {
            let e = editor(md)
            defer { e.close() }
            e.caret(e.index(of: "b"))
            slash(e, id)
            XCTAssertEqual(e.text, want, "/\(id) on \(md.debugDescription)")
        }
        // Insert Table and a diagram asked for on an item's line: under it too.
        let e = editor("- Shop\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "\n- next"))
        e.event { e.controller.table() }
        XCTAssertEqual(e.text, "- Shop\n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n- next\n")
        let d = editor("- Shop\n- next\n")
        defer { d.close() }
        d.event { d.tv.insertDiagram("graph TD\n  A-->B", at: d.index(of: "\n- next")) }
        XCTAssertEqual(d.text, "- Shop\n    ```mermaid\n    graph TD\n      A-->B\n    ```\n- next\n")
        XCTAssertEqual(d.sel.location, d.index(of: "\n    ```mermaid"), "the caret stays on the item's line")
        // A picture as wide as the room under the item, not the column.
        let wide = ImageStore.Saved(fileURL: URL(fileURLWithPath: "/nonexistent/wide.png"), markdownPath: ".assets/wide.png", size: NSSize(width: 2000, height: 100))
        let i = editor("- Shop\n- next\n")
        defer { i.close() }
        i.caret(i.index(of: "\n- next"))
        i.event { i.tv.insertImages([wide]) }
        let room = Int((i.tv.columnWidth - (i.tv.listTextX(at: 0)! - i.tv.textContainerOrigin.x)).rounded())
        XCTAssertEqual(i.text, "- Shop\n    ![wide](.assets/wide.png \"width=\(room)\")\n- next\n")
    }

    /// The nested table's grid starts where the item's text does (mirrored in a list that runs right
    /// to left), as far from it as a table at the margin is from the margin; its columns line up.
    func testANestedTableSitsUnderItsItemsText() throws {
        let pages: [(String, WritingDirection, Bool)] = [
            ("- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n- next\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n", .natural, false),
            ("- פריט\n    | א | ב |\n    | --- | --- |\n    | 1 | 2 |\n- עוד\n\n| א | ב |\n| --- | --- |\n| 1 | 2 |\n", .natural, true),
            ("- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n- next\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n", .rightToLeft, true),
        ]
        for (md, direction, rightToLeft) in pages {
            let e = editor(md, direction: direction)
            defer { e.close() }
            e.spin(0.2)
            let ns = e.text as NSString
            let left = e.tv.textContainerOrigin.x, right = left + e.tv.columnWidth
            let textX = try XCTUnwrap(e.tv.listTextX(at: 0))
            let nested = try XCTUnwrap(e.tv.tableBlock(at: e.index(of: "|")))
            let top = try XCTUnwrap(e.tv.tableBlock(at: ns.range(of: "|", options: .backwards).location))
            let n = e.tv.tableBorders(nested), t = e.tv.tableBorders(top)
            XCTAssertEqual(n.count, 3)
            XCTAssertEqual(zip(n, n.dropFirst()).map { abs($1 - $0) }, zip(t, t.dropFirst()).map { abs($1 - $0) }, "the same columns: \(md)")
            if rightToLeft {
                XCTAssertGreaterThan(n[0], n[1], "the first column on the right")
                XCTAssertEqual(right - t[0], textX - n[0], accuracy: 1, "from the item's text as the other from the margin: \(md)")
            } else {
                XCTAssertLessThan(n[0], n[1])
                XCTAssertEqual(t[0] - left, n[0] - textX, accuracy: 1, "from the item's text as the other from the margin: \(md)")
            }
            // Each row's cells line up with the header's, in the table's order.
            let rows = try XCTUnwrap(e.tv.tableContext(at: nested.location)).rows
            let header = e.tv.tableCells(in: rows[0]).map { e.tv.firstLineRect(for: $0.content) }
            let body = e.tv.tableCells(in: rows[2]).map { e.tv.firstLineRect(for: $0.content) }
            for c in 0..<2 {
                let edge = rightToLeft ? (header[c].maxX, body[c].maxX) : (header[c].minX, body[c].minX)
                XCTAssertEqual(edge.0, edge.1, accuracy: 0.5, "column \(c) lines up: \(md)")
                XCTAssertTrue(rightToLeft ? header[c].maxX < n[c] && header[c].minX > n[c + 1] : header[c].minX > n[c] && header[c].maxX < n[c + 1],
                              "cell \(c)'s text between its borders: \(md)")
            }
            // Drawn: the grid's outline at its first border, the page outside it.
            let rep = try render2x(e)
            let y = e.tv.firstLineRect(for: rows[0]).midY
            let outside: CGFloat = rightToLeft ? 3 : -3
            XCTAssertTrue(isPage(rep, e, x: n[0] + outside, y: y), "the page outside the grid: \(md)")
            XCTAssertFalse(isPage(rep, e, x: n[0] - outside, y: y), "the header's tint inside it: \(md)")
            XCTAssertTrue(isPage(rep, e, x: rightToLeft ? right - 4 : left + 4, y: y), "nothing at the margin: \(md)")
        }
    }

    func testRightToLeftTablesRunFromTheRight() throws {
        for (md, direction) in [("| א | ב |\n| --- | --- |\n| 1 | 2 |\n", WritingDirection.natural), ("| a | b |\n| --- | --- |\n| 1 | 2 |\n", .rightToLeft)] {
            let e = editor(md, direction: direction)
            defer { e.close() }
            let right = e.tv.textContainerOrigin.x + e.tv.columnWidth
            let block = try XCTUnwrap(e.tv.tableBlock(at: 0))
            let borders = e.tv.tableBorders(block)
            XCTAssertEqual(borders.count, 3)
            XCTAssertEqual(borders[0], right - 2, accuracy: 1, "the grid starts at the right margin")
            XCTAssertGreaterThan(borders[0], borders[1])
            let rows = try XCTUnwrap(e.tv.tableContext(at: 0)).rows
            let one = e.tv.firstLineRect(for: (e.text as NSString).range(of: "1"))
            let two = e.tv.firstLineRect(for: (e.text as NSString).range(of: "2"))
            XCTAssertGreaterThan(one.minX, two.maxX, "the first cell on the right, digits too")
            let header = e.tv.tableCells(in: rows[0]).map { e.tv.firstLineRect(for: $0.content) }
            XCTAssertEqual(header[0].maxX, one.maxX, accuracy: 0.5, "the column lines up")
            XCTAssertEqual(header[1].maxX, two.maxX, accuracy: 0.5, "and the next (its padding blanks measured as laid out)")
            if direction == .rightToLeft {
                // The mirror of the same table laid out left to right.
                let ltr = editor(md, direction: .leftToRight)
                defer { ltr.close() }
                let left = ltr.tv.textContainerOrigin.x
                for (i, ch) in ["a", "b", "1", "2"].enumerated() {
                    let r = (md as NSString).range(of: ch)
                    XCTAssertEqual(right - e.tv.firstLineRect(for: r).maxX, ltr.tv.firstLineRect(for: r).minX - left, accuracy: 0.5, "cell \(i) mirrored")
                }
                let lb = ltr.tv.tableBorders(try XCTUnwrap(ltr.tv.tableBlock(at: 0)))
                XCTAssertEqual(borders.map { right - $0 }, lb.map { $0 - left }, "the grid mirrored")
            }
            // Typing in a cell keeps it lined up.
            e.caret(e.index(of: "1") + 1)
            e.type("23")
            XCTAssertEqual(e.tv.firstLineRect(for: (e.text as NSString).range(of: "123")).maxX, one.maxX, accuracy: 0.5)
        }
    }

    func testEditingANestedTableKeepsItUnderTheItem() throws {
        let e = editor("- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "2 |"))
        e.type("\t")
        XCTAssertEqual(e.text, "- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n    |   |   |\n- next\n", "Tab past the last cell: a row, as nested")
        XCTAssertEqual(e.sel, NSRange(location: position(e, of: "    |   |   |", plus: 6), length: 0))
        e.type("\n")
        XCTAssertEqual(e.text, "- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n    \n- next\n", "Return in the empty last row: a line under the item")
        e.type("note")
        XCTAssertEqual(e.text, "- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n    note\n- next\n")
        XCTAssertEqual(e.tv.firstLineRect(for: (e.text as NSString).range(of: "note")).minX, try XCTUnwrap(e.tv.listTextX(at: 0)), accuracy: 0.5)

        e.event { e.tv.editTable(.columnRight, at: e.index(of: "a |")) }
        let lines = (e.text as NSString).substring(with: try XCTUnwrap(e.tv.tableBlock(at: e.index(of: "| a")))).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("    | ") }, "Edit Table keeps every line nested: \(lines)")
        XCTAssertEqual(e.tv.tableCell(at: e.sel.location)?.index, 1, "the caret in the new column")
        XCTAssertEqual(e.tv.tableCell(at: e.sel.location)?.row, 0)

        // Backspace at the start of an empty nested table: it goes, the line left under the item.
        let empty = editor("- item\n    |  |  |\n    | --- | --- |\n    |  |  |\n- next\n")
        defer { empty.close() }
        empty.caret(empty.index(of: "|  |") + 2)
        empty.event { empty.tv.deleteBackward(nil) }
        XCTAssertEqual(empty.text, "- item\n    \n- next\n")
    }

    func testANestedTableFoldsMovesAndZoomsWithItsItem() throws {
        let md = "- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n- next\n- third\n"
        let e = editor(md)
        defer { e.close() }
        let first = e.tv.tableBorders(try XCTUnwrap(e.tv.tableBlock(at: e.index(of: "| a"))))
        e.tv.fold(0, animated: false)
        e.spin(0.2)
        XCTAssertTrue(e.tv.isCollapsed(e.index(of: "| a")), "folded with the item")
        e.tv.unfold(0, animated: false)
        e.spin(0.2)
        e.caret(2)
        e.event { e.controller.moveBlocks(.down) }
        e.spin(0.6)
        XCTAssertEqual(e.text, "- next\n- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n- third\n", "it moves with the item")
        XCTAssertEqual(e.tv.tableBorders(try XCTUnwrap(e.tv.tableBlock(at: e.index(of: "| a")))), first, "still under its text")
        e.caret(e.index(of: "item"))
        e.event { e.tv.doCommand(by: #selector(Cmd.insertTab(_:))) }
        XCTAssertEqual(e.text, "- next\n    - item\n        | a | b |\n        | --- | --- |\n        | 1 | 2 |\n- third\n", "and indents with it")
        let deeper = e.tv.tableBorders(try XCTUnwrap(e.tv.tableBlock(at: e.index(of: "| a"))))
        XCTAssertEqual(deeper[0] - first[0], try XCTUnwrap(e.tv.listTextX(at: e.index(of: "    - item"))) - e.tv.listTextX(at: 0)!, accuracy: 1)

        // Zoomed into the item, its table is at the page's top level.
        let z = editor(md)
        defer { z.close() }
        z.tv.zoom(into: 0, animated: false)
        z.spin(0.2)
        let zoomed = z.tv.tableBorders(try XCTUnwrap(z.tv.tableBlock(at: z.index(of: "| a"))))
        XCTAssertEqual(zoomed[0], z.tv.textContainerOrigin.x + 2, accuracy: 1)
    }

    // MARK: 3. ⌥-arrows in a paragraph that runs otherwise than the page

    func testOptionArrowsFollowTheParagraphsDirection() {
        for md in ["hello big world\n\nשלום עולם טוב\n\n- פריט אחד שני\n", "שלום עולם טוב\n\nhello big world\n\n- item one two\n"] {
            let e = editor(md)
            defer { e.close() }
            // Right to left: ⌥← goes on in the text (left, as it reads), ⌥→ back.
            let he = e.index(of: "עולם")
            e.caret(he)
            e.command(#selector(Cmd.moveWordLeft(_:)))
            XCTAssertEqual(e.sel, NSRange(location: he + 4, length: 0), "⌥← in Hebrew: \(md.debugDescription)")
            e.command(#selector(Cmd.moveWordRight(_:)))
            XCTAssertEqual(e.sel, NSRange(location: he, length: 0), "⌥→ in Hebrew: \(md.debugDescription)")
            e.command(#selector(Cmd.moveWordLeftAndModifySelection(_:)))
            XCTAssertEqual(e.sel, NSRange(location: he, length: 4), "⌥⇧← in Hebrew: \(md.debugDescription)")
            e.command(#selector(Cmd.moveWordRightAndModifySelection(_:)))
            XCTAssertEqual(e.sel, NSRange(location: he, length: 0), "⌥⇧→ in Hebrew: \(md.debugDescription)")
            // Plain and ⌘ arrows go as the line is laid out too.
            e.caret(he)
            e.command(#selector(Cmd.moveLeft(_:)))
            XCTAssertEqual(e.sel.location, he + 1)
            e.command(#selector(Cmd.moveToLeftEndOfLine(_:)))
            XCTAssertEqual(e.sel.location, position(e, of: "טוב", plus: 3))
            // Left to right, as ever.
            let en = e.index(of: "big")
            e.caret(en)
            e.command(#selector(Cmd.moveWordRight(_:)))
            XCTAssertEqual(e.sel, NSRange(location: en + 3, length: 0), "⌥→ in English: \(md.debugDescription)")
            e.command(#selector(Cmd.moveWordLeft(_:)))
            XCTAssertEqual(e.sel, NSRange(location: en, length: 0), "⌥← in English: \(md.debugDescription)")
            e.command(#selector(Cmd.moveWordRightAndModifySelection(_:)))
            XCTAssertEqual(e.sel, NSRange(location: en, length: 3), "⌥⇧→ in English: \(md.debugDescription)")
            e.caret(en)
            e.command(#selector(Cmd.moveRight(_:)))
            XCTAssertEqual(e.sel.location, en + 1)
            // A list item runs as its list does.
            let item = md.hasPrefix("h") ? e.index(of: "אחד") : e.index(of: "one")
            e.caret(item)
            e.command(#selector(Cmd.moveWordLeft(_:)))
            XCTAssertEqual(e.sel.location, md.hasPrefix("h") ? item + 3 : e.index(of: "item"), "⌥← in the item: \(md.debugDescription)")
        }
    }

    // MARK: The review's findings

    /// A table put under an item never runs into a table (or a note) already below it: a blank line
    /// keeps them two, as each is drawn and as other Markdown apps read them.
    func testATablePutUnderAnItemKeepsApartFromWhatIsBelow() {
        for (md, below) in [("- item\n    | a | b |\n    | --- | --- |\n    | 1 | 2 |\n", "    | a | b |"),
                            ("- item\n| a | b |\n| --- | --- |\n", "| a | b |"),
                            ("- item\n    note\n", "    note")] {
            let e = editor(md)
            defer { e.close() }
            e.caret(e.index(of: "item"))
            slash(e, "table")
            XCTAssertTrue(e.text.hasPrefix("- item\n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n\n" + below), e.text)
            XCTAssertEqual(tables(e).count, below.contains("|") ? 2 : 1, e.text)
        }
    }

    /// The review: a list style asked for on a nested item (by the slash menu or the Format menu) keeps
    /// it under its parent, and taking the style off leaves its text there; only a heading, which can't
    /// be nested, goes to the margin.
    func testListStylesKeepANestedItemInPlace() {
        let md = "- Groceries\n    - milk\n        - skim\n"
        for (id, expected) in [("ol", "- Groceries\n    1. milk\n        - skim\n"), ("todo", "- Groceries\n    - [ ] milk\n        - skim\n"),
                               ("quote", "- Groceries\n    > milk\n        - skim\n"), ("h2", "- Groceries\n## milk\n        - skim\n")] {
            let e = editor(md)
            defer { e.close() }
            e.caret(e.index(of: "milk"))
            slash(e, id)
            XCTAssertEqual(e.text, expected, id)
        }
        let e = editor(md)
        defer { e.close() }
        e.caret(e.index(of: "milk"))
        e.event { e.tv.setLinePrefix("- ", kind: .list) }
        XCTAssertEqual(e.text, "- Groceries\n    milk\n        - skim\n", "the bullet off, the text stays under Groceries")
    }

    /// The review: ⌥⇧← and ⌥⇧→ go by the paragraph of the selection's moving end, however the selection
    /// was made (here by ⇧↓, past which AppKit extends it), not by its fixed one's.
    func testOptionShiftArrowsGoByTheMovingEndsParagraph() {
        let e = editor("hello big world\n\nשלום עולם טוב מאוד\n")
        defer { e.close() }
        e.tv.layoutManager!.ensureLayout(for: e.tv.textContainer!)
        let big = e.index(of: "big")
        e.caret(big)
        e.command(#selector(Cmd.moveDownAndModifySelection(_:)), times: 2)
        let made = e.sel
        XCTAssertEqual(made.location, big)
        XCTAssertGreaterThan(NSMaxRange(made), e.index(of: "שלום"), "the moving end is in the Hebrew paragraph")
        e.command(#selector(Cmd.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(e.sel.location, big, "the fixed end stays")
        XCTAssertLessThan(NSMaxRange(e.sel), NSMaxRange(made), "⌥⇧→ in Hebrew steps back in the text")
    }

    /// The review: a block put on a folded item's line opens the item, so what was put there shows.
    func testABlockPutOnAFoldedItemsLineOpensIt() {
        let e = editor("- item\n    - child\n- next\n")
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.spin(0.1)
        XCTAssertTrue(e.tv.isFolded(0))
        e.caret(e.index(of: "item"))
        slash(e, "hr")
        e.spin(0.1)
        XCTAssertTrue(e.text.hasPrefix("- item\n    ---\n"), e.text)
        XCTAssertFalse(e.tv.isFolded(0), "the item opens")
        XCTAssertFalse(e.tv.isCollapsed(e.index(of: "    ---")), "and the divider shows")
    }

    // MARK: The second review's findings

    /// Body Text (⌥⌘0) leaves a line under an item there, and takes a nested item's bullet off in place.
    func testBodyTextKeepsANestedLineInPlace() {
        for (md, at, want) in [("- item\n    note under item\n", "note", "- item\n    note under item\n"),
                               ("- Groceries\n    - milk\n", "milk", "- Groceries\n    milk\n"),
                               ("## Title\n", "Title", "Title\n")] {
            let e = editor(md)
            defer { e.close() }
            e.caret(e.index(of: at) + 1)
            e.event { e.controller.heading(0) }
            XCTAssertEqual(e.text, want, md)
        }
    }

    /// A numbered list over several levels counts each level from 1.
    func testANumberedListCountsEachLevel() {
        let e = editor("- a\n    - b\n    - c\n- d\n")
        defer { e.close() }
        e.select(NSRange(location: 0, length: (e.text as NSString).length))
        e.event { e.controller.numberedList() }
        XCTAssertEqual(e.text, "1. a\n    1. b\n    2. c\n2. d\n")
    }

    /// A style asked for on an item and its sub-items together: a sub-item stays nested only under an
    /// item. Under a line that is no longer one, it goes to that line's depth.
    func testALineUnderALineStyledAlongGoesToItsDepth() {
        for (md, from, style, want) in [
            ("- a\n    - b\n", "- a", "quote", "> a\n> b\n"),
            ("- a\n    - b\n", "- a", "ul", "a\nb\n"),
            ("- p\n    - a\n        - b\n", "    - a", "ul", "- p\n    a\n    b\n"),
            ("- a\n    - b\n", "- a", "todo", "- [ ] a\n    - [ ] b\n"),
        ] {
            let e = editor(md)
            defer { e.close() }
            let start = e.index(of: from)
            e.select(NSRange(location: start, length: (e.text as NSString).length - 1 - start))
            e.event {
                switch style {
                case "quote": e.controller.quote()
                case "todo": e.controller.taskList()
                default: e.controller.bulletList()
                }
            }
            XCTAssertEqual(e.text, want, "\(style) on \(md.debugDescription)")
        }
    }

    /// The selection's fixed end is the one it keeps as it changes: a word selection dragged back, or
    /// Shift-clicked before, is fixed at its end.
    func testTheSelectionsFixedEndIsTheOneItKeeps() {
        let e = editor("hello big world wide\n")
        defer { e.close() }
        let big = e.index(of: "big")
        e.caret(big + 1)
        e.select(NSRange(location: big, length: 3))
        XCTAssertEqual(e.tv.selectionAnchor, big, "a word around the caret: its start")
        e.select(NSRange(location: 0, length: big + 3))
        XCTAssertEqual(e.tv.selectionAnchor, big + 3, "dragged back: its end stays")
        e.select(NSRange(location: 2, length: big + 1))
        XCTAssertEqual(e.tv.selectionAnchor, big + 3, "still its end")
        let world = e.index(of: "world")
        e.select(NSRange(location: world, length: 5))
        e.select(NSRange(location: big, length: world + 5 - big))
        XCTAssertEqual(e.tv.selectionAnchor, world + 5, "Shift-clicked before: its end stays")
        e.caret(big)
        e.select(NSRange(location: 0, length: big))
        XCTAssertEqual(e.tv.selectionAnchor, big, "grown back from a caret: the caret's place")
    }

    /// A table put under an item keeps no blank line from a block that ends it anyway (a quote, a
    /// divider, an empty item), which would only loosen the list.
    func testATableUnderAnItemTouchesABlockThatEndsIt() {
        for below in ["    > q", "- ", "    ---", "    ```", "## h"] {
            let e = editor("- item\n" + below + "\n")
            defer { e.close() }
            e.caret(e.index(of: "item"))
            slash(e, "table")
            XCTAssertTrue(e.text.hasPrefix("- item\n    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n" + below), e.text)
        }
    }

    /// Undo of a block put on a folded item's line folds the item again; redo opens it.
    func testUndoOfABlockOnAFoldedItemFoldsItAgain() {
        let md = "- item\n    - child\n- next\n"
        let e = editor(md)
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.spin(0.1)
        e.caret(e.index(of: "item"))
        slash(e, "hr")
        e.spin(0.1)
        XCTAssertFalse(e.tv.isFolded(0))
        e.undo.undo()
        e.spin(0.1)
        XCTAssertEqual(e.text, "- /hritem\n    - child\n- next\n", "back to the command as typed (its own step)")
        XCTAssertTrue(e.tv.isFolded(0), "folded again")
        XCTAssertTrue(e.tv.isCollapsed(e.index(of: "    - child")), "its child hidden again")
        e.undo.redo()
        e.spin(0.1)
        XCTAssertTrue(e.text.hasPrefix("- item\n    ---\n"), e.text)
        XCTAssertFalse(e.tv.isFolded(0), "redo opens it")
        XCTAssertFalse(e.tv.isCollapsed(e.index(of: "    ---")))
        e.undo.undo()
        e.spin(0.1)
        XCTAssertTrue(e.tv.isFolded(0), "and undo again folds it again")
        e.undo.redo()
        e.spin(0.1)
        XCTAssertFalse(e.tv.isFolded(0))
    }

    /// The third review: undo folds only the item the block opened, and not while a zoom shows it.
    func testUndoRefoldsOnlyThatItemAndNotUnderAZoom() {
        let e = editor("- item\n    - child\n- other\n    - kid\n")
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.tv.fold(e.index(of: "- other"), animated: false)
        e.spin(0.1)
        e.caret(e.index(of: "item"))
        slash(e, "hr")
        e.spin(0.1)
        e.tv.unfold(e.index(of: "- other"), animated: false)
        e.spin(0.1)
        e.undo.undo()
        e.spin(0.1)
        XCTAssertTrue(e.tv.isFolded(0))
        XCTAssertFalse(e.tv.isFolded(e.index(of: "- other")), "an item opened since stays open")

        let z = editor("- item\n    - child\n- next\n")
        defer { z.close() }
        z.tv.fold(0, animated: false)
        z.spin(0.1)
        z.caret(z.index(of: "item"))
        slash(z, "hr")
        z.spin(0.1)
        z.tv.zoom(into: 0, animated: false)
        z.spin(0.3)
        z.undo.undo()
        z.spin(0.1)
        XCTAssertFalse(z.tv.isFolded(0), "zoomed into it: it stays open")
    }

    /// The third review: a list indented under a paragraph (or a heading) keeps its items side by side
    /// when it's given a style; only a line under one styled along with it moves.
    func testAListIndentedUnderAParagraphKeepsItsItemsSideBySide() {
        let e = editor("Shopping:\n  - eggs\n  - milk\n")
        defer { e.close() }
        let start = e.index(of: "  - eggs")
        e.select(NSRange(location: start, length: (e.text as NSString).length - 1 - start))
        e.event { e.controller.numberedList() }
        XCTAssertEqual(e.text, "Shopping:\n  1. eggs\n  2. milk\n")

        let one = editor("Shopping:\n  - eggs\n  - milk\n")
        defer { one.close() }
        one.caret(one.index(of: "eggs") + 1)
        one.event { one.controller.numberedList() }
        XCTAssertEqual(one.text, "Shopping:\n  1. eggs\n  - milk\n", "milk stays beside eggs, not under it")

        let deep = editor("Intro:\n  - a\n    - a1\n  - b\n")
        defer { deep.close() }
        let from = deep.index(of: "  - a")
        deep.select(NSRange(location: from, length: (deep.text as NSString).length - 1 - from))
        deep.event { deep.controller.numberedList() }
        XCTAssertEqual(deep.text, "Intro:\n  1. a\n    1. a1\n  2. b\n")
    }

    /// The fourth review: fenced code keeps its own indentation under a line style; its lines move with
    /// their fence, and nothing in them is taken for a mark.
    func testALineStyleKeepsCodesOwnIndentation() {
        let top = "```swift\nfunc f() {\n    return 1\n}\n# note\n- x\n```\n"
        for (md, from, style, want) in [
            (top, "```swift", "quote", "> ```swift\n> func f() {\n>     return 1\n> }\n> # note\n> - x\n> ```\n"),
            (top, "```swift", "body", top),
            ("- Config\n    ```yaml\n    server:\n      port: 80\n    ```\n", "    ```yaml", "quote",
             "- Config\n    > ```yaml\n    > server:\n    >   port: 80\n    > ```\n"),
        ] {
            let e = editor(md)
            defer { e.close() }
            let start = e.index(of: from)
            e.select(NSRange(location: start, length: (e.text as NSString).length - 1 - start))
            e.event { style == "quote" ? e.controller.quote() : e.controller.heading(0) }
            XCTAssertEqual(e.text, want, "\(style) on \(md.debugDescription)")
        }
    }

    /// The fifth review: a style taken off code takes off its own mark and nothing else, so on and off
    /// again is where it started; a fence indented with a tab counts by columns.
    func testAStyleOnAndOffCodeIsWhereItStarted() {
        let yaml = "```yaml\nitems:\n  - a\n  - b\n```\n"
        let swift = "```swift\nfunc f() {\n    return 1\n}\n# note\n> q\n```\n"
        let nested = "- Config\n    ```yaml\n    server:\n      port: 80\n    ```\n"
        for (md, from, style) in [(yaml, "```", "quote"), (swift, "```", "quote"), (swift, "```", "ul"), (swift, "```", "h2"),
                                  (nested, "    ```", "quote"), ("> a\n\n> b\n", "> a", "quote")] {
            let e = editor(md)
            defer { e.close() }
            let start = e.index(of: from)
            func apply() {
                e.select(NSRange(location: start, length: (e.text as NSString).length - 1 - start))
                e.event {
                    switch style {
                    case "quote": e.controller.quote()
                    case "h2": e.controller.heading(2)
                    default: e.controller.bulletList()
                    }
                }
            }
            apply()
            if md.hasPrefix("> a") {
                XCTAssertEqual(e.text, "a\n\nb\n", "a blank line among quoted ones doesn't stop the quote coming off")
                continue
            }
            XCTAssertNotEqual(e.text, md, "\(style) on \(md.debugDescription)")
            apply()
            XCTAssertEqual(e.text, md, "\(style) on and off \(md.debugDescription)")
        }
        let tab = editor("\t```py\n        x = 1\n\t```\n")
        defer { tab.close() }
        tab.select(NSRange(location: 0, length: (tab.text as NSString).length - 1))
        tab.event { tab.controller.quote() }
        XCTAssertEqual(tab.text, "\t> ```py\n\t>     x = 1\n\t> ```\n", "the code's four columns past its fence stay")
    }

    /// The fourth review: redo refolds on the next undo only an item it opened.
    func testUndoAfterRedoLeavesAnItemOpenedBeforeTheRedo() {
        let e = editor("- item\n    - child\n- next\n")
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.spin(0.1)
        e.caret(e.index(of: "item"))
        slash(e, "hr")
        e.spin(0.1)
        e.undo.undo()
        e.spin(0.1)
        XCTAssertTrue(e.tv.isFolded(0))
        e.tv.unfold(0, animated: false)
        e.spin(0.1)
        e.undo.redo()
        e.spin(0.1)
        e.undo.undo()
        e.spin(0.1)
        XCTAssertFalse(e.tv.isFolded(0), "open before the redo: open after its undo")
    }

    // MARK: 4. Diagrams and images nested under an item

    private func waitForDiagrams(_ e: RegressionEditor) {
        let end = Date().addingTimeInterval(30)
        while (e.tv.diagramViews.isEmpty || e.tv.diagramViews.contains { $0.result == nil }) && Date() < end { e.spin(0.1) }
        // Drawn, a diagram's room grows to its size over a moment (longer under load): until it settles.
        e.spin(0.2)
        while !e.tv.diagramSizeAnimations.isEmpty && Date() < end { e.spin(0.1) }
        e.spin(0.1)
    }

    private func diagramFrames(_ e: RegressionEditor) -> [NSRect] {
        e.tv.diagramViews.filter { !$0.isHidden }.map(\.frame).sorted { $0.minY < $1.minY }
    }

    /// The frame of the diagram fenced on the line starting at `fence`.
    private func diagramFrame(_ e: RegressionEditor, at fence: Int) -> NSRect? {
        e.tv.diagramViews.first { $0.spec?.block.location == fence }?.frame
    }

    func testANestedDiagramIsCentredInTheRoomUnderItsItem() throws {
        let ltr = "- item\n    ```mermaid\n    graph TD\n      A-->B\n    ```\n- next\n\n```mermaid\ngraph TD\n  A-->B\n```\n"
        let e = editor(ltr)
        defer { e.close() }
        waitForDiagrams(e)
        let left = e.tv.textContainerOrigin.x, right = left + e.tv.columnWidth
        let textX = try XCTUnwrap(e.tv.listTextX(at: 0))
        let frames = diagramFrames(e)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].midX, (textX + right) / 2, accuracy: 1, "between the item's text and the right margin")
        XCTAssertLessThanOrEqual(frames[0].width, right - textX)
        XCTAssertEqual(frames[1].midX, (left + right) / 2, accuracy: 1, "a top-level one: the column's middle")
        let nested = frames[0]

        // Folded and back, moved with its item: the same place under it.
        e.tv.fold(0, animated: false)
        e.spin(0.2)
        e.tv.unfold(0, animated: false)
        e.spin(0.3)
        XCTAssertEqual(diagramFrame(e, at: e.index(of: "    ```mermaid"))?.midX ?? 0, nested.midX, accuracy: 0.5)
        e.caret(2)
        e.event { e.controller.moveBlocks(.down) }
        e.spin(0.8)
        XCTAssertTrue(e.text.hasPrefix("- next\n- item\n    ```mermaid"), e.text)
        let moved = try XCTUnwrap(diagramFrame(e, at: e.index(of: "    ```mermaid")))
        XCTAssertGreaterThan(moved.minY, nested.minY, "moved down with its item")
        XCTAssertEqual(moved.midX, nested.midX, accuracy: 0.5, "still under the item's text")
        // Zoomed into its item it is at the page's top level: the column's middle.
        e.tv.zoom(into: e.index(of: "- item"), animated: false)
        e.spin(0.4)
        XCTAssertEqual(diagramFrame(e, at: e.index(of: "    ```mermaid"))?.midX ?? 0, (left + right) / 2, accuracy: 1)

        // Right to left: between the left margin and the item's text.
        let rtl = editor("- פריט\n    ```mermaid\n    graph TD\n      A-->B\n    ```\n- עוד\n")
        defer { rtl.close() }
        waitForDiagrams(rtl)
        let rtlText = try XCTUnwrap(rtl.tv.listTextX(at: 0))
        XCTAssertEqual(diagramFrames(rtl).first?.midX ?? 0, (left + rtlText) / 2, accuracy: 1)
    }

    private func imageDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("type-leftovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".assets"), withIntermediateDirectories: true)
        let img = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        try XCTUnwrap(ImageStore.pngData(img)).write(to: dir.appendingPathComponent(".assets/shot.png"))
        return dir
    }

    func testANestedImageStartsAtItsItemsText() throws {
        let dir = try imageDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (md, rightToLeft) in [("- item\n    ![shot](.assets/shot.png)\n\n![shot](.assets/shot.png)\n", false),
                                  ("- פריט\n    ![shot](.assets/shot.png)\n\n![shot](.assets/shot.png)\n", true)] {
            let e = editor(md, baseURL: dir)
            defer { e.close() }
            e.tv.layoutImageViews()
            e.spin(0.3)
            let views = e.tv.subviews.compactMap { $0 as? ImageBlockView }.map(\.frame).sorted { $0.minY < $1.minY }
            XCTAssertEqual(views.count, 2)
            let textX = try XCTUnwrap(e.tv.listTextX(at: 0))
            let left = e.tv.textContainerOrigin.x
            if rightToLeft {
                XCTAssertEqual(views[0].maxX, textX, accuracy: 1, "at the item's text, right to left")
            } else {
                XCTAssertEqual(views[0].minX, textX, accuracy: 1, "at the item's text")
                XCTAssertEqual(views[1].minX, left, accuracy: 0.5, "a top-level one at the margin")
            }
            // Drawn there: the picture's teal at the item's text, the page before it.
            let rep = try render2x(e)
            let y = views[0].midY
            XCTAssertFalse(isPage(rep, e, x: rightToLeft ? views[0].maxX - 3 : views[0].minX + 3, y: y))
            XCTAssertTrue(isPage(rep, e, x: rightToLeft ? views[0].maxX + 3 : views[0].minX - 3, y: y))
        }
    }
}
