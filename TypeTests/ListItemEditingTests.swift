import XCTest
@testable import TypeApp

/// Editing inside and around list items: blocks inserted in a zoomed item, Return and Tab there,
/// Home at an item's text, Tab on notes and on items with children, right-to-left items, code
/// under an item, and the ring a folded item shows.
@MainActor
final class ListItemEditingTests: XCTestCase {
    typealias Cmd = NSResponder

    private func zoomed(_ md: String, into item: String, configure: (inout EditorConfig) -> Void = { _ in }) -> RegressionEditor {
        let e = RegressionEditor(md, configure: configure)
        let ns = md as NSString
        e.tv.zoom(into: ns.lineRange(for: NSRange(location: ns.range(of: item).location, length: 0)).location, animated: false)
        e.spin(0.05)
        return e
    }

    /// The zoom still ends right before `next`, the line after the zoomed item.
    private func assertZoomEnds(before next: String, _ e: RegressionEditor, file: StaticString = #filePath, line: UInt = #line) {
        guard let zoom = e.tv.zoomedRange else { return XCTFail("zoom dropped", file: file, line: line) }
        XCTAssertEqual(NSMaxRange(zoom), e.index(of: next), "the zoom holds what was inserted, and only that", file: file, line: line)
        if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) {
            XCTAssertEqual(n, (e.text as NSString).length, "glyph tree", file: file, line: line)
        }
    }

    // MARK: Blocks inserted in a zoomed item

    func testBoardInZoomedItemIsWholeAndNested() throws {
        let e = zoomed("- Parent\n    - child\n- Other\n", into: "- Parent")
        defer { e.close() }
        e.caret(e.index(of: "child") + 5)
        e.type("\n\n")
        e.event { e.controller.insertBoard(e.sel) }
        e.spin(0.1)
        XCTAssertEqual(e.text, "- Parent\n    - child\n    <!-- board -->\n    - To do\n      - \n    - Doing\n    - Done\n\n\n- Other\n",
                       "the board is indented with the item, right under the line it was asked for on")
        assertZoomEnds(before: "- Other", e)
        let blocks = BoardScanner.blocks(in: e.text)
        XCTAssertEqual(blocks.count, 1)
        let source = (e.text as NSString).substring(with: try XCTUnwrap(blocks.first))
        let lines = source.components(separatedBy: "\n").map { $0.hasPrefix("    ") ? String($0.dropFirst(4)) : $0 }
        let board = try XCTUnwrap(Board(lines: lines))
        XCTAssertEqual(board.columns.map { lines[$0.title.line] }, ["- To do", "- Doing", "- Done"])
        XCTAssertEqual(board.columns.map(\.cards.count), [1, 0, 0], "one empty card to type into, in To do")
    }

    func testSlashBlocksInZoomedItemStayInIt() {
        let expected: [String: String] = [
            "code": "    ```\n    \n    ```\n",
            "table": "    |  |  |  |\n    | --- | --- | --- |\n    |  |  |  |\n",
            "hr": "    ---\n    \n",
            "comment": "    <!--  -->\n",
            "todo": "    - [ ] \n",
        ]
        for command in EditorController.slashCommands where !["image", "board", "diagram", "date"].contains(command.id) {
            let e = zoomed("- Parent\n    - child\n- Other\n", into: "- Parent")
            defer { e.close() }
            e.caret(e.index(of: "child") + 5)
            e.type("\n\n/")
            e.controller.beginSlash(at: e.sel.location - 1)
            e.event { e.controller.runSlash(command) }
            e.spin(0.1)
            let ns = e.text as NSString
            let inserted = ns.substring(with: NSRange(location: e.index(of: "child\n") + 6, length: e.index(of: "- Other") - e.index(of: "child\n") - 6))
            if let want = expected[command.id] { XCTAssertEqual(inserted, want, "/\(command.id)") }
            for line in inserted.components(separatedBy: "\n") where !line.isEmpty {
                XCTAssertTrue(line.hasPrefix("    "), "/\(command.id): every line is nested in the item: \(inserted.debugDescription)")
            }
            assertZoomEnds(before: "- Other", e)
        }
    }

    func testDiagramInZoomedItemIsNestedAndKeepsItsCodeClean() throws {
        let e = zoomed("- Parent\n    - child\n- Other\n", into: "- Parent")
        defer { e.close() }
        e.caret(e.index(of: "child") + 5)
        e.type("\n\n/")
        e.controller.beginSlash(at: e.sel.location - 1)
        e.event { e.controller.runSlash(try! XCTUnwrap(EditorController.slashCommands.first { $0.id == "diagram" })) }
        e.spin(0.2)
        e.event { _ = e.controller.finishDiagram(code: "graph TD\n  A-->B") }
        e.spin(0.2)
        XCTAssertEqual(e.text, "- Parent\n    - child\n    ```mermaid\n    graph TD\n      A-->B\n    ```\n\n- Other\n")
        assertZoomEnds(before: "- Other", e)
        let ns = e.text as NSString
        let block = try XCTUnwrap(MarkdownStyler.scanBlocks(ns).code.first)
        XCTAssertEqual(MarkdownStyler.mermaidCode(in: block, of: ns), "graph TD\n  A-->B", "the diagram's code, without the item's indentation")
        e.event { _ = e.tv.replaceDiagramCode(block: block, with: "graph LR\n  A-->C") }
        XCTAssertEqual(e.text, "- Parent\n    - child\n    ```mermaid\n    graph LR\n      A-->C\n    ```\n\n- Other\n", "edited, it stays nested")
    }

    func testDiagramUnderANoteIsNested() {
        let e = RegressionEditor("- item\n    note\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "note") + 4)
        e.type("\n/")
        e.controller.beginSlash(at: e.sel.location - 1)
        e.event { e.controller.runSlash(EditorController.slashCommands.first { $0.id == "diagram" }!) }
        e.spin(0.2)
        e.event { _ = e.controller.finishDiagram(code: "graph TD\n  A-->B") }
        XCTAssertEqual(e.text, "- item\n    note\n    ```mermaid\n    graph TD\n      A-->B\n    ```\n- next\n")
    }

    // MARK: Return and Tab in a zoomed item

    func testReturnInBoldOnZoomedTitleKeepsMarkersBalanced() {
        let e = zoomed("- Some **bold text** here\n    - c\n- Other\n", into: "- Some")
        defer { e.close() }
        e.caret(e.index(of: " text**"))
        e.type("\n")
        XCTAssertEqual(e.text, "- Some **bold** \n    **text** here\n    - c\n- Other\n", "each line's bold closes on it, as on the page")
        assertZoomEnds(before: "- Other", e)
    }

    func testTabAndShiftTabMoveBetweenTableCellsInZoomedItem() {
        let e = zoomed("- Parent\n    | a | b |\n    |---|---|\n    | 1 | 2 |\n- Other\n", into: "- Parent")
        defer { e.close() }
        let before = e.text
        e.caret(e.index(of: "2 |"))
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.sel, NSRange(location: e.index(of: "1 |"), length: 1), "back one cell")
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.sel, NSRange(location: e.index(of: "2 |"), length: 1), "on one cell")
        XCTAssertEqual(e.text, before)
    }

    func testTabInCodeInZoomedItemIsTheCodesOwn() {
        let e = zoomed("- Parent\n    ```\n    code\n    ```\n- Other\n", into: "- Parent")
        defer { e.close() }
        e.caret(e.index(of: "code"))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- Parent\n    ```\n    \tcode\n    ```\n- Other\n", "a tab in the code, as on the page")
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- Parent\n    ```\n    \tcode\n    ```\n- Other\n", "Shift-Tab leaves code as on the page")
    }

    // MARK: Home

    func testHomeAtItemTextStaysOnItsLine() {
        let e = RegressionEditor("Intro line\n- item text\n1. numbered\n")
        defer { e.close() }
        let text = e.index(of: "item text")
        for command in [#selector(Cmd.moveToBeginningOfLine(_:)), #selector(Cmd.moveToLeftEndOfLine(_:)), #selector(Cmd.moveToBeginningOfParagraph(_:))] {
            e.caret(text)
            e.command(command)
            XCTAssertEqual(e.sel, NSRange(location: text, length: 0), "\(command) at the text start stays there")
            e.caret(text + 4)
            e.command(command)
            XCTAssertEqual(e.sel, NSRange(location: text, length: 0), "\(command) goes to the text start")
        }
        e.caret(text)
        e.command(#selector(Cmd.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "\n- item"), "Left steps back to the line above")
        e.caret(e.index(of: "numbered"))
        e.command(#selector(Cmd.moveWordLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "\n1."), "Option-Left steps back to the line above")
    }

    // MARK: Tab on notes and on items with children

    func testTabOnNoteLineIndentsIt() {
        let e = RegressionEditor("- item\n    note line\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "note"))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- item\n        note line\n- next\n", "one level in, no hidden tab")
        XCTAssertEqual(e.sel.location, e.index(of: "note"))
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- item\n    note line\n- next\n", "and back out")
    }

    func testTabCarriesAnItemsChildrenAndNotes() {
        let e = RegressionEditor("- a\n- b\n    - c\n    note\n- d\n")
        defer { e.close() }
        e.caret(e.index(of: "b\n"))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- a\n    - b\n        - c\n        note\n- d\n")
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- a\n- b\n    - c\n    note\n- d\n")
        e.undo.undo()
        XCTAssertEqual(e.text, "- a\n    - b\n        - c\n        note\n- d\n", "one undo step each")
    }

    func testTabRenumbersCarriedNumberedItems() {
        let e = RegressionEditor("1. a\n2. b\n    1. c\n3. d\n")
        defer { e.close() }
        e.caret(e.index(of: "b\n"))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "1. a\n    1. b\n        1. c\n2. d\n")
    }

    func testTabOnSeveralItemsShiftsEachLevelOnce() {
        let e = RegressionEditor("- a\n- b\n    - c\n- d\n")
        defer { e.close() }
        e.select(NSRange(location: e.index(of: "b"), length: e.index(of: "d\n") + 1 - e.index(of: "b")))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- a\n    - b\n        - c\n    - d\n")
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- a\n- b\n    - c\n- d\n")
    }

    func testTabOnFoldedAndOpenItemsTogether() {
        let e = RegressionEditor("- a\n- b\n    - c\n- d\n    - e\n")
        defer { e.close() }
        e.tv.fold(e.index(of: "- b"), animated: false)
        e.spin(0.05)
        e.select(NSRange(location: e.index(of: "b\n"), length: e.index(of: "d\n") + 1 - e.index(of: "b\n")))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- a\n    - b\n        - c\n    - d\n        - e\n")
    }

    // MARK: Right to left

    private static let rtlList = "- مرحبا بالعالم الجميل\n    - طفل صغير\n- [ ] مهمة جديدة هنا\n    - طفل\n"
    private static let ltrList = "- item one two\n    - child\n- [ ] task here\n    - c\n"

    /// A list's marker geometry, measured from the margin its lines start at.
    private func markerGeometry(_ md: String, direction: WritingDirection) -> [String: CGFloat] {
        let e = RegressionEditor(md) { $0.direction = direction }
        defer { e.close() }
        let ns = e.text as NSString
        let tv = e.tv
        let left = tv.textContainerOrigin.x, right = left + tv.columnWidth
        let rtl = direction == .rightToLeft || md.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) }
        func m(_ x: CGFloat) -> CGFloat { rtl ? right - x : x - left }
        var g: [String: CGFloat] = [:]
        guard let ring = tv.foldedBulletRingRect(0), let text = tv.listTextX(at: 0),
              let thread = tv.blockMap.items.first.flatMap({ tv.listThreadRects($0).first }) else { return g }
        g["ring"] = m(ring.rect.midX)
        g["ringWidth"] = ring.rect.width
        g["text"] = m(text)
        g["thread"] = m(thread.midX)
        g["room"] = tv.bulletHaloRoom(0, ink: ring.ink)
        let task = ns.range(of: "- [ ]").location
        g["box"] = m(tv.checkboxRect(forCharacterAt: task + 3).midX)
        g["taskText"] = tv.listTextX(at: task).map(m)
        return g
    }

    func testRightToLeftListMirrorsLeftToRight() {
        let ltr = markerGeometry(Self.ltrList, direction: .leftToRight)
        for direction in [WritingDirection.natural, .rightToLeft] {
            let rtl = markerGeometry(Self.rtlList, direction: direction)
            for key in ["ring", "text", "thread", "box", "taskText"] {
                XCTAssertEqual(rtl[key] ?? -1, ltr[key] ?? 1, accuracy: 0.5, "\(direction) \(key): from the right margin as left to right from the left")
            }
            XCTAssertEqual(rtl["ringWidth"] ?? 0, ltr["ringWidth"] ?? 1, accuracy: 0.01, "\(direction): the ring has the same room")
            XCTAssertGreaterThan(rtl["room"] ?? -1, 10, "\(direction): the halo has room before the text")
        }
    }

    func testRightToLeftChevronSitsOutsideTheBullet() throws {
        for direction in [WritingDirection.natural, .rightToLeft] {
            let e = RegressionEditor(Self.rtlList) { $0.direction = direction }
            defer { e.close() }
            let ns = e.text as NSString
            let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(0))
            let chevron = e.tv.foldChevronFrame(0, lineMid: try XCTUnwrap(e.tv.lineMidY(0)))
            let text = e.tv.firstLineRect(for: ns.range(of: "مرحبا بالعالم الجميل"))
            XCTAssertGreaterThan(chevron.midX, ring.rect.maxX, "\(direction): right of the bullet")
            XCTAssertGreaterThan(chevron.minX, text.maxX, "\(direction): off the text")
            XCTAssertEqual(chevron.midY, ring.rect.midY, accuracy: 0.5)
        }
    }

    func testHiddenBracketsStayHiddenRightToLeft() {
        let e = RegressionEditor("- [ ] مهمة جديدة هنا\n\nكلمة [رابط](http://x.y) كلمة\n")
        defer { e.close() }
        let lm = e.tv.layoutManager!
        lm.ensureLayout(for: e.tv.textContainer!)
        let ns = e.text as NSString
        for i in 0..<ns.length where "[]()".contains(ns.substring(with: NSRange(location: i, length: 1))) {
            XCTAssertTrue(e.tv.isHidden(i))
            XCTAssertTrue(lm.notShownAttribute(forGlyphAt: lm.glyphIndexForCharacter(at: i)), "the hidden \(ns.substring(with: NSRange(location: i, length: 1))) at \(i) isn't drawn")
        }
        // The task's text starts where a left-to-right one does, from its margin: the brackets take no room.
        let ltr = markerGeometry(Self.ltrList, direction: .leftToRight)
        let rtl = markerGeometry(Self.rtlList, direction: .natural)
        XCTAssertEqual(rtl["taskText"] ?? -1, ltr["taskText"] ?? 1, accuracy: 0.5)
    }

    func testFoldCapsuleFollowsRightToLeftText() throws {
        let e = RegressionEditor(Self.rtlList)
        defer { e.close() }
        e.tv.fold(0, animated: false)
        e.spin(0.05)
        let ns = e.text as NSString
        let capsule = try XCTUnwrap(e.tv.foldCapsuleRect(0))
        let text = e.tv.firstLineRect(for: ns.range(of: "مرحبا بالعالم الجميل"))
        XCTAssertLessThanOrEqual(capsule.maxX, text.minX - 9, "after the text, on its left")
        XCTAssertGreaterThanOrEqual(capsule.minX, e.tv.textContainerOrigin.x)
    }

    func testFoldedRightToLeftItemDrawsNothingOfWhatItHides() throws {
        func titleRow(_ child: String) throws -> Data {
            let e = RegressionEditor("- مرحبا بالعالم\n    - " + child + "\n- بعد\n")
            defer { e.close() }
            e.tv.fold(0, animated: false)
            e.spin(0.05)
            let rect = e.tv.firstLineRect(for: NSRange(location: 2, length: 5)).insetBy(dx: 0, dy: -4)
            let row = NSRect(x: 0, y: rect.minY, width: e.tv.bounds.width, height: rect.height)
            let rep = try render(e, row)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        XCTAssertEqual(try titleRow("طفل (صغير) [x]"), try titleRow("طفل صغير xx"), "the hidden line's brackets don't show over the folded line")
    }

    // MARK: Code under an item

    func testCodeBlockUnderItemSitsUnderItsText() throws {
        let e = RegressionEditor("- item\n    ```\n    let x = 1\n        indented\n    ```\n- next\n\n```\ntop\n```\n")
        defer { e.close() }
        let ns = e.text as NSString
        let textX = try XCTUnwrap(e.tv.listTextX(at: 0))
        XCTAssertEqual(e.tv.firstLineRect(for: ns.range(of: "let x")).minX, textX, accuracy: 0.01, "the code starts at the item's text")
        let mono = ("    " as NSString).size(withAttributes: [.font: try XCTUnwrap(e.attr(.font, at: e.index(of: "let x")) as? NSFont)]).width
        XCTAssertEqual(e.tv.firstLineRect(for: ns.range(of: "indented")).minX, textX + mono, accuracy: 0.01, "and keeps its own indentation")
        XCTAssertEqual(e.tv.firstLineRect(for: ns.range(of: "top")).minX, e.tv.textContainerOrigin.x, accuracy: 0.01, "a top-level block is unchanged")

        let rows = e.tv.firstLineRect(for: ns.range(of: "indented"))
        let rep = try render(e, NSRect(x: 0, y: 0, width: e.tv.bounds.width, height: rows.maxY + 40))
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let y = Int((rows.midY * scale).rounded(.down))
        let edge = Int((textX * scale).rounded(.down))
        // The page left of the margin, the block's background at its right end.
        let page = try XCTUnwrap(rep.colorAt(x: 2, y: y))
        let code = try XCTUnwrap(rep.colorAt(x: Int((e.tv.textContainerOrigin.x + e.tv.columnWidth - 4) * scale), y: y))
        XCTAssertFalse(same(code, page), "the block has a background")
        func same(_ c: NSColor?, _ want: NSColor) -> Bool {
            guard let c = c?.usingColorSpace(.sRGB), let want = want.usingColorSpace(.sRGB) else { return false }
            return abs(c.redComponent - want.redComponent) < 0.004 && abs(c.greenComponent - want.greenComponent) < 0.004 && abs(c.blueComponent - want.blueComponent) < 0.004
        }
        XCTAssertTrue(same(rep.colorAt(x: edge - 1, y: y), page), "page left of the item's text: \(String(describing: rep.colorAt(x: edge - 1, y: y)))")
        XCTAssertTrue(same(rep.colorAt(x: edge, y: y), code), "the block's background from the item's text, on a whole pixel")
        XCTAssertTrue(same(rep.colorAt(x: Int((e.tv.textContainerOrigin.x + 4) * scale), y: y), page), "not from the margin")
    }

    func testEditingCodeUnderItem() {
        let e = RegressionEditor("- item\n    ```\n    let x = 1\n    ```\n- next\n")
        defer { e.close() }
        let start = e.index(of: "let x")
        e.caret(start + 4)
        e.command(#selector(Cmd.moveToBeginningOfLine(_:)))
        XCTAssertEqual(e.sel.location, start, "Home goes to the code's start, not into its hidden indentation")
        e.caret(start + 9)
        e.type("\ny")
        XCTAssertEqual(e.text, "- item\n    ```\n    let x = 1\n    y\n    ```\n- next\n", "Return keeps the new line in the block, under the item")
        e.event { e.tv.deleteBackward(nil) }
        e.event { e.tv.deleteBackward(nil) }
        XCTAssertEqual(e.text, "- item\n    ```\n    let x = 1\n    ```\n- next\n", "Backspace at the code's start joins the line above")
        XCTAssertEqual(e.sel.location, start + 9)
    }

    func testCaretAndDeletionKeepNestedCodeIndentation() {
        let e = RegressionEditor("- item\n    ```\n    one\n    two\n    three\n    ```\n- next\n")
        defer { e.close() }
        e.caret(e.index(of: "two"))
        e.command(#selector(Cmd.moveLeft(_:)))
        XCTAssertEqual(e.sel.location, e.index(of: "\n    two"), "Left from the code's start goes to the end of the line above, not into its hidden indentation")
        e.select(NSRange(location: e.index(of: "two"), length: ("two\n    " as NSString).length))
        e.event { e.tv.deleteBackward(nil) }
        XCTAssertEqual(e.text, "- item\n    ```\n    one\n    three\n    ```\n- next\n", "a line taken whole takes its hidden indentation along")
        // Every line of the code: as on the page, the block keeps its fences and a line between them.
        let page = RegressionEditor("```\none\nthree\n```\n")
        defer { page.close() }
        page.select(NSRange(location: page.index(of: "one"), length: ("one\nthree\n" as NSString).length))
        page.event { page.tv.deleteBackward(nil) }
        XCTAssertEqual(page.text, "```\n\n```\n")
        e.select(NSRange(location: e.index(of: "one"), length: ("one\n    three\n" as NSString).length))
        e.event { e.tv.deleteBackward(nil) }
        XCTAssertEqual(e.text, "- item\n    ```\n\n    ```\n- next\n")
    }

    // MARK: The folded ring

    func testFoldedRingFollowsTheBoxAsDrawn() throws {
        let e = zoomed("- [ ] A large title\n    - [ ] child\n        - c\n- Other\n", into: "- [ ] A large")
        defer { e.close() }
        e.spin(0.1)
        for item in ["- [ ] A large", "- [ ] child"] {
            let anchor = e.index(of: item)
            let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(anchor), item)
            let box = e.tv.checkboxRect(forCharacterAt: anchor + 3)
            XCTAssertEqual(ring.rect, box.insetBy(dx: -3.5, dy: -3.5), "\(item): the ring is around the box as drawn, at its size")
            XCTAssertEqual(ring.ink, box)
        }
        XCTAssertGreaterThan(e.tv.checkboxRect(forCharacterAt: 3).width, e.tv.checkboxRect(forCharacterAt: e.index(of: "- [ ] child") + 3).width,
                             "the title's box is larger than the body's")
    }

    // MARK: Rendering

    private func render(_ e: RegressionEditor, _ rect: NSRect) throws -> NSBitmapImageRep {
        let tv = e.tv
        tv.drawsBackground = true
        tv.backgroundColor = tv.palette.page
        tv.caretOverlay.isHidden = true
        let rep = try XCTUnwrap(tv.bitmapImageRepForCachingDisplay(in: rect))
        tv.cacheDisplay(in: rect, to: rep)
        return rep
    }
}
