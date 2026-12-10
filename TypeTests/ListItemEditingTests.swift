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

    /// Shift-Tab takes an item out to its parent's column and its children along by as much, however
    /// the list is nested (two spaces, three, under a number, four, tabs): nothing under it flattens,
    /// nor does it drop two levels. Tab puts it back under the item before it, where that item's
    /// children sit.
    func testShiftTabGoesToTheParentsColumnAndTabComesBack() {
        let cases: [(md: String, out: String)] = [
            ("- a\n  - b\n    - c\n      - d", "- a\n  - b\n  - c\n    - d"),
            ("- a\n   - b\n      - c\n         - d\n", "- a\n   - b\n   - c\n      - d\n"),
            ("1. a\n   1. b\n      1. c\n         - d\n", "1. a\n   1. b\n   2. c\n      - d\n"),
            ("- a\n    - b\n        - c\n            - d\n", "- a\n    - b\n    - c\n        - d\n"),
            ("- a\n\t- b\n\t\t- c\n\t\t\t- d\n", "- a\n\t- b\n\t- c\n\t\t- d\n"),
        ]
        for (md, out) in cases {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.spin(0.3)
            e.caret(e.index(of: "c") + 1)
            e.command(#selector(Cmd.insertBacktab(_:)))
            XCTAssertEqual(e.text, out, md.debugDescription)
            XCTAssertEqual(e.sel, NSRange(location: e.index(of: "c") + 1, length: 0), "\(md.debugDescription): the caret stays after c")
            e.command(#selector(Cmd.insertTab(_:)))
            XCTAssertEqual(e.text, md, "\(md.debugDescription): Tab puts it back")
            e.undo.undo()
            XCTAssertEqual(e.text, out, md.debugDescription)
            e.undo.undo()
            XCTAssertEqual(e.text, md, md.debugDescription)
        }
    }

    /// Tab nests an item under the one before it at the column that one's children have (not four
    /// spaces further in, whatever the list does); items selected together stay siblings.
    func testTabNestsUnderTheItemBeforeAtItsChildrensColumn() {
        let e = RegressionEditor("- a\n  - x\n- b\n  - c\n- d\n- e\n")
        defer { e.close() }
        e.spin(0.3)
        e.caret(e.index(of: "b\n") + 1)
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- a\n  - x\n  - b\n    - c\n- d\n- e\n")
        e.select(NSRange(location: e.index(of: "d\n"), length: e.index(of: "e\n") + 1 - e.index(of: "d\n")))
        e.command(#selector(Cmd.insertTab(_:)))
        XCTAssertEqual(e.text, "- a\n  - x\n  - b\n    - c\n  - d\n  - e\n")
    }

    /// Shift-Tab on a line written under an item takes it out of that item and no further: in a list
    /// nested by two spaces it stays in the item around that one.
    func testShiftTabOnANoteStopsAtTheItemAroundIt() {
        let e = RegressionEditor("- a\n  - b\n    note\n- z\n")
        defer { e.close() }
        e.spin(0.3)
        e.caret(e.index(of: "note"))
        e.command(#selector(Cmd.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- a\n  - b\n  note\n- z\n")
        XCTAssertEqual(e.sel.location, e.index(of: "note"))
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

    // MARK: A list keeps one direction

    private static let ltrMixed = "- item one two\n    - English child here\n        - deeper\n    - [ ] task here\n- next\n"
    private static let rtlMixed = "- مرحبا بالعالم الجميل\n    - English child here\n        - deeper\n    - [ ] task here\n- بعد\n"

    /// The English child's marker geometry (and its list's task's) measured from the margin its list
    /// starts lines at; `rtl` is 1 when its line runs right to left.
    private func childGeometry(_ md: String, rightToLeft: Bool) throws -> [String: CGFloat] {
        let e = RegressionEditor(md)
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let left = tv.textContainerOrigin.x, right = left + tv.columnWidth
        func m(_ x: CGFloat) -> CGFloat { rightToLeft ? right - x : x - left }
        let child = e.index(of: "    - English")
        let ring = try XCTUnwrap(tv.foldedBulletRingRect(child))
        let map = tv.blockMap
        let thread = try XCTUnwrap(tv.listThreadRects(map.items[try XCTUnwrap(map.itemIndex(at: child))]).first)
        let chevron = tv.foldChevronFrame(child, lineMid: try XCTUnwrap(tv.lineMidY(child)))
        let task = e.index(of: "- [ ] task")
        var g: [String: CGFloat] = [
            "rtl": tv.lineRunsRightToLeft(child) ? 1 : 0, "ring": m(ring.rect.midX), "text": m(try XCTUnwrap(tv.listTextX(at: child))),
            "thread": m(thread.midX), "chevron": m(chevron.midX), "box": m(tv.checkboxRect(forCharacterAt: task + 3).midX),
            "taskText": m(try XCTUnwrap(tv.listTextX(at: task))),
        ]
        let ns = e.text as NSString
        let lm = tv.layoutManager!
        for i in task..<(task + 6) where "[]".contains(ns.substring(with: NSRange(location: i, length: 1))) {
            XCTAssertTrue(lm.notShownAttribute(forGlyphAt: lm.glyphIndexForCharacter(at: i)), "the hidden bracket at \(i) isn't drawn")
        }
        tv.fold(child, animated: false)
        e.spin(0.1)
        let capsule = try XCTUnwrap(tv.foldCapsuleRect(child))
        let text = tv.firstLineRect(for: ns.range(of: "English child here"))
        g["capsuleGap"] = rightToLeft ? text.minX - capsule.maxX : capsule.minX - text.maxX
        return g
    }

    /// The user's choice: under Automatic a list keeps one direction, its first item's. An English item
    /// in a list that runs right to left runs so too: bullet, thread, chevron, box and text, and the
    /// capsule when folded, are where they'd be in a list of English items, mirrored.
    func testAnItemRunsAsItsListDoes() throws {
        let ltr = try childGeometry(Self.ltrMixed, rightToLeft: false)
        let rtl = try childGeometry(Self.rtlMixed, rightToLeft: true)
        XCTAssertEqual(ltr["rtl"], 0)
        XCTAssertEqual(rtl["rtl"], 1, "the English item runs as its list does")
        for key in ["ring", "text", "thread", "chevron", "box", "taskText", "capsuleGap"] {
            XCTAssertEqual(rtl[key] ?? -1, ltr[key] ?? 1, accuracy: 0.5, "\(key): from the right margin as left to right from the left")
        }
    }

    /// The report: a Hebrew item in an English list sits with its siblings on the left, not across the page.
    func testAHebrewItemInAnEnglishListStaysLeft() throws {
        let e = RegressionEditor("- Groceries\n    - חלב\n    - bread\n")
        defer { e.close() }
        e.spin(0.3)
        let ns = e.text as NSString
        let hebrew = e.index(of: "    - חלב"), bread = e.index(of: "    - bread")
        XCTAssertFalse(e.tv.lineRunsRightToLeft(hebrew))
        XCTAssertEqual(e.tv.firstLineRect(for: ns.range(of: "חלב")).minX, e.tv.firstLineRect(for: ns.range(of: "bread")).minX, accuracy: 0.5)
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(hebrew)), other = try XCTUnwrap(e.tv.foldedBulletRingRect(bread))
        XCTAssertEqual(ring.rect.midX, other.rect.midX, accuracy: 0.5, "its bullet under its siblings'")
    }

    /// The lines written under an item and the code nested in it follow the item: on the right, under
    /// its text, the code still reading left to right. A checked Hebrew task runs right to left (its
    /// box's "x" is no letter of its text). A paragraph outside a list still runs as its own letters.
    func testNotesAndCodeFollowTheirItem() throws {
        let e = RegressionEditor("- קניות לשבוע\n    note in English\n    ```\n    let x = 1;\n    ```\n- עוד\n\nIntro line\n\nשלום עולם\n\n- [x] משימה גמורה\n- [ ] עוד משימה\n")
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let ns = e.text as NSString
        let textX = try XCTUnwrap(tv.listTextX(at: 0))
        for line in ["    note", "    let x"] {
            XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: line)), "\(line) runs as its item does")
        }
        XCTAssertEqual(tv.firstLineRect(for: ns.range(of: "note in English")).maxX, textX, accuracy: 0.5, "the note ends under the item's text")
        XCTAssertEqual(tv.firstLineRect(for: ns.range(of: "let x = 1;")).maxX, textX, accuracy: 0.5, "and so does the code")
        XCTAssertGreaterThan(tv.firstLineRect(for: ns.range(of: ";")).minX, tv.firstLineRect(for: ns.range(of: "1;")).minX,
                             "the code reads left to right: its ; after the 1")
        // Its background, fences and all, is one box from the page's left edge to the item's text.
        XCTAssertTrue([e.index(of: "    ```"), ns.range(of: "    ```", options: .backwards).location].allSatisfy { tv.lineRunsRightToLeft($0) },
                      "the fences run as the code does")
        try assertCodeBox(e, "    ```\n    let x", to: textX)
        XCTAssertFalse(tv.lineRunsRightToLeft(e.index(of: "Intro")))
        XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: "שלום עולם")), "a paragraph runs as its first letter does")
        XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: "- [x]")), "a checked Hebrew task runs right to left")
        XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: "- [ ] עוד")))
    }

    /// On a Right to Left page a code block sits at the right and reads left to right, its background one
    /// box over its lines, its fences' too: across the page at the margin, up to the item's text nested.
    func testACodeBlockOnARightToLeftPageIsOneBox() throws {
        let e = RegressionEditor("```\nlet x = 1;\n```\n\n- פריט\n    ```\n    code;\n    ```\n\nאחרי\n") { $0.direction = .rightToLeft }
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let ns = e.text as NSString
        XCTAssertGreaterThan(tv.firstLineRect(for: NSRange(location: ns.range(of: ";\n```\n\n").location, length: 1)).minX, tv.firstLineRect(for: ns.range(of: "1;")).minX, "its ; after the 1")
        XCTAssertEqual(tv.firstLineRect(for: ns.range(of: "let x = 1;")).maxX, tv.textContainerOrigin.x + tv.textContainer!.size.width, accuracy: 0.5)
        try assertCodeBox(e, "```\nlet x", to: tv.textContainerOrigin.x + tv.textContainer!.size.width)
        try assertCodeBox(e, "    ```\n    code", to: try XCTUnwrap(tv.listTextX(at: e.index(of: "- פריט"))))
    }

    /// The code block whose opening fence starts `block` (its first lines), rendered at 2x: a box of one
    /// colour from the page's left edge to `right` on each of its rows (the fences' too), the page's
    /// colour beside it.
    private func assertCodeBox(_ e: RegressionEditor, _ block: String, to right: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        let tv = e.tv, lm = tv.layoutManager!
        let ns = e.text as NSString
        let start = e.index(of: block)
        var lines: [Int] = []
        var at = start
        repeat {
            lines.append(at)
            at = NSMaxRange(ns.lineRange(for: NSRange(location: at, length: 0)))
        } while at < ns.length && !(lines.count > 1 && ns.substring(with: ns.lineRange(for: NSRange(location: lines.last!, length: 0))).contains("```"))
        XCTAssertGreaterThanOrEqual(lines.count, 3, "fence, code, fence", file: file, line: line)
        let rows = lines.map { i -> Int in
            let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil)
            return Int(((frag.midY + tv.textContainerOrigin.y) * 2).rounded(.down))
        }
        let rep = try render2x(e, height: (CGFloat(rows.max()!) / 2) + 40)
        let left = Int((tv.textContainerOrigin.x * 2).rounded()), edge = Int((right * 2).rounded())
        let page = pixel(rep, 2, rows[0]), code = pixel(rep, left + 2, rows[1])
        XCTAssertNotEqual(code, page, "the code line has its background", file: file, line: line)
        for row in rows {
            for x in [left, left + 40, edge - 1] { XCTAssertEqual(pixel(rep, x, row), code, "row \(row), x \(x): in the box", file: file, line: line) }
            for x in [left - 2, edge + 1, edge + 40] where x < rep.pixelsWide {
                XCTAssertEqual(pixel(rep, x, row), page, "row \(row), x \(x): outside it", file: file, line: line)
            }
        }
    }

    /// Zoomed into an English item of a list that runs right to left, its title runs so too.
    func testAZoomTitleRunsAsItsItemDoes() throws {
        let e = zoomed(Self.rtlMixed, into: "    - English")
        defer { e.close() }
        e.spin(0.4)
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let title = e.index(of: "    - English")
        XCTAssertTrue(tv.lineRunsRightToLeft(title))
        let text = tv.firstLineRect(for: (e.text as NSString).range(of: "English child here"))
        XCTAssertEqual(text.maxX, tv.textContainerOrigin.x + tv.columnWidth, accuracy: 1, "the title ends at the right margin")
        XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: "        - deeper")), "and the lines under it")
    }

    /// Only strong letters decide a line's direction: Arabic-Indic digits and the Arabic comma don't.
    func testDigitsAndCommasDontMakeALineRightToLeft() {
        let cases: [(String, Bool)] = [("٢٠٢٦ report", false), ("۱۲ report", false), ("، hello", false), ("123 שלום", true),
                                       ("(שלום)", true), ("abc", false), ("123", false), ("ά שלום", false),
                                       ("٢٠٢٦ تقرير", true), ("۱۲ تقرير", true), ("، שלום", true), ("؟ hello", true), ("שלום\nabc", true), ("", false)]
        for (text, rightToLeft) in cases {
            XCTAssertEqual(MarkdownStyler.startsRightToLeft(text as NSString, NSRange(location: 0, length: (text as NSString).length)), rightToLeft, text)
        }
        let e = RegressionEditor("٢٠٢٦ report\n")
        defer { e.close() }
        e.spin(0.2)
        XCTAssertFalse(e.tv.lineRunsRightToLeft(0))
        XCTAssertEqual(e.tv.firstLineRect(for: (e.text as NSString).range(of: "٢٠٢٦ report")).minX, e.tv.textContainerOrigin.x, accuracy: 0.5,
                       "laid out from the left")
    }

    /// The review: a numbered list right after a bulleted one is a list of its own (as it shows), so it
    /// runs as its own first item does, blank line between them or none. Renumbering a line joins or
    /// splits them as it goes.
    func testANumberedListBesideABulletedOneRunsItsOwnWay() {
        for md in ["- Milk\n- Bread\n\n1. חלב\n2. לחם\n", "- Milk\n1. חלב\n2. לחם\n"] {
            let e = RegressionEditor(md)
            defer { e.close() }
            e.spin(0.3)
            XCTAssertFalse(e.tv.lineRunsRightToLeft(e.index(of: "- Milk")), md)
            XCTAssertTrue(e.tv.lineRunsRightToLeft(e.index(of: "1. חלב")), md)
            XCTAssertTrue(e.tv.lineRunsRightToLeft(e.index(of: "2. לחם")), md)
        }
        let e = RegressionEditor("- Milk\n- חלב\n- לחם\n")
        defer { e.close() }
        e.spin(0.3)
        XCTAssertFalse(e.tv.lineRunsRightToLeft(e.index(of: "- חלב")), "one list, as its first item")
        // As a command renumbering the line would (typing over a bullet, hidden syntax, is refused).
        e.event { e.tv.replace(NSRange(location: e.index(of: "- חלב"), length: 2), with: "1. ", caret: nil) }
        e.spin(0.2)
        XCTAssertEqual(e.text, "- Milk\n1. חלב\n- לחם\n")
        XCTAssertTrue(e.tv.lineRunsRightToLeft(e.index(of: "1. חלב")), "numbered, it is a list of its own")
        XCTAssertTrue(e.tv.lineRunsRightToLeft(e.index(of: "- לחם")), "and so is the bulleted one after it")
        e.event { e.tv.replace(NSRange(location: e.index(of: "1. חלב"), length: 3), with: "- ", caret: nil) }
        e.spin(0.2)
        XCTAssertEqual(e.text, "- Milk\n- חלב\n- לחם\n")
        XCTAssertFalse(e.tv.lineRunsRightToLeft(e.index(of: "- חלב")), "joined again, it runs as Milk")
        XCTAssertFalse(e.tv.lineRunsRightToLeft(e.index(of: "- לחם")))
    }

    /// The review: renumbering a line can join lists whose later one ran the other way; all of the
    /// joined list runs as its first item then, the lines after the edit too.
    func testJoiningListsTurnsAllOfTheLaterOne() {
        let e = RegressionEditor("- Milk\n- Eggs\n1. חלב\n- לחם\n- עוד\n")
        defer { e.close() }
        e.spin(0.3)
        XCTAssertTrue(e.tv.lineRunsRightToLeft(e.index(of: "- לחם")), "a list of its own")
        e.event { e.tv.replace(NSRange(location: e.index(of: "1. חלב"), length: 3), with: "- ", caret: nil) }
        e.spin(0.2)
        XCTAssertEqual(e.text, "- Milk\n- Eggs\n- חלב\n- לחם\n- עוד\n")
        for line in ["- חלב", "- לחם", "- עוד"] { XCTAssertFalse(e.tv.lineRunsRightToLeft(e.index(of: line)), line) }
    }

    /// A list with no letter in its first `listDirectionItems` items runs as TextKit takes it (no key
    /// typed in a long list of numbers reads all of it); a letter before then still decides.
    func testAListsDirectionIsReadFromItsFirstItems() {
        let numbers = String(repeating: "- 12 🎉\n", count: 2_000)
        let cases: [(String, Bool?)] = [(numbers + "- שלום\n", nil), ("- 12 🎉\n- 34\n- שלום\n" + numbers, true)]
        for (md, rightToLeft) in cases {
            let ns = md as NSString
            XCTAssertEqual(MarkdownStyler.listRunsRightToLeft(from: 0, ordered: false, in: ns, code: []), rightToLeft)
        }
    }

    /// Lines past ASCII: a letter of a left-to-right script decides at once, a right-to-left letter or a
    /// direction mark by the bidi algorithm, and punctuation and emoji not at all.
    func testLettersOfEveryScriptDecideALinesDirection() {
        let cases: [(String, Bool?)] = [("Привет мир", false), ("日本語 שלום", false), ("“שלום”", true), ("— hello", false),
                                        ("🎉 hello", false), ("🎉 שלום", true), ("🎉 2026", nil), ("—", nil), ("\u{200F}hello", true),
                                        ("\u{200E}שלום", false), ("ά שלום", false), ("٢٠٢٦ report", false), ("٢٠٢٦", nil), ("، שלום", true),
                                        ("ˈשלום", true), ("ʹhello", false), ("१२३", nil), ("Ⅳ", nil)]
        for (text, rightToLeft) in cases {
            XCTAssertEqual(MarkdownStyler.firstStrongRightToLeft(text as NSString, NSRange(location: 0, length: (text as NSString).length)), rightToLeft, text)
        }
    }

    /// The review: a quote's line with no letter (an empty ">", a year) runs as the quote's nearest line
    /// with one, so a right-to-left quote's bar stays one piece on its right. A letter typed above it
    /// turns it too.
    func testAQuoteLineWithNoLetterRunsAsItsQuote() {
        let e = RegressionEditor("> שלום עולם\n>\n> 2026\n> עוד שורה\n\n>\n> שלום שוב\n\n> abc\n>\n")
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        for line in [">\n> 2026", "> 2026", ">\n> שלום שוב"] {
            XCTAssertTrue(tv.lineRunsRightToLeft(e.index(of: line)), line)
        }
        let quote = NSRange(location: 0, length: e.index(of: "\n\n") + 1)
        let parts = tv.quoteBarParts(quote)
        XCTAssertEqual(parts.count, 1, "one bar")
        XCTAssertEqual(parts.first?.rightToLeft, true)
        let empty = e.index(of: "> abc\n>") + ("> abc\n" as NSString).length
        XCTAssertFalse(tv.lineRunsRightToLeft(empty))
        e.select("abc")
        e.type("שלום")
        e.spin(0.2)
        XCTAssertTrue(tv.lineRunsRightToLeft(empty), "the line below follows")
    }

    /// The review: in a code block running right to left, only the block's own background is one box;
    /// a tint over a word of it (a search match) stays the word's, and inline code just after the block
    /// (of the same colour, in the same run) keeps its own.
    func testOnlyACodeBlocksOwnBackgroundIsOneBox() throws {
        let e = RegressionEditor("```\nlet alpha = beta;\n```\n`inline` after\n") { $0.direction = .rightToLeft }
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv, lm = tv.layoutManager!, s = tv.textStorage!
        lm.ensureLayout(for: tv.textContainer!)
        let ns = e.text as NSString
        func rects(_ range: NSRange) -> [NSRect] {
            var out: [NSRect] = []
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tv.textContainer!) { r, _ in
                out.append(r.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y))
            }
            return out
        }
        let beta = ns.range(of: "beta")
        let word = rects(beta)
        XCTAssertNil(word.withUnsafeBufferPointer { tv.indentedCodeBackground($0.baseAddress!, count: word.count, forCharacterRange: beta, color: .systemYellow) },
                     "a tint is drawn as it is")
        let code = try XCTUnwrap(s.attribute(.backgroundColor, at: beta.location, effectiveRange: nil) as? NSColor)
        let block = NSRange(location: 0, length: ns.range(of: "`inline`").location)
        let run = NSRange(location: 0, length: NSMaxRange(ns.range(of: "`inline`")))
        let all = rects(run)
        let out = try XCTUnwrap(all.withUnsafeBufferPointer { tv.indentedCodeBackground($0.baseAddress!, count: all.count, forCharacterRange: run, color: code) })
        let blockBottom = tv.textContainerOrigin.y + lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: NSMaxRange(block) - 1), effectiveRange: nil).maxY
        let inline = tv.firstLineRect(for: ns.range(of: "inline"))
        let box = try XCTUnwrap(out.last)
        XCTAssertLessThanOrEqual(box.maxY, blockBottom + 0.5, "the box covers the block only")
        XCTAssertTrue(out.dropLast().contains { $0.intersects(inline) }, "the inline code keeps its own fill")
        XCTAssertFalse(out.dropLast().contains { $0.maxY <= blockBottom - 0.5 && $0.minY >= tv.textContainerOrigin.y }, "the block's lines are in the box")
    }

    // MARK: Quotes right to left

    /// A right-to-left quote has its bar on the right: the mirror image, to the pixel at 2x, of the same
    /// quote laid out left to right. Under Automatic, on a Right to Left page, and nested.
    func testARightToLeftQuoteBarIsMirrored() throws {
        for (md, direction) in [("> שלום עולם\n", WritingDirection.natural), ("> שלום עולם\n", .rightToLeft), ("> > שלום עולם\n", .natural)] {
            let ltr = try quoteRender(md, .leftToRight), rtl = try quoteRender(md, direction)
            let label = "\(md.debugDescription) \(direction)"
            XCTAssertEqual(ltr.left, rtl.left)
            XCTAssertEqual(ltr.right, rtl.right)
            var mismatches = 0, inked = 0
            for y in 0..<ltr.rep.pixelsHigh {
                for k in 0..<16 {
                    let a = pixel(ltr.rep, ltr.left + k, y)
                    if a != pixel(ltr.rep, 0, y) { inked += 1 }
                    if a != pixel(rtl.rep, rtl.right - 1 - k, y) { mismatches += 1 }
                    XCTAssertEqual(pixel(rtl.rep, rtl.left + k, y), pixel(rtl.rep, 0, y), "\(label): nothing at the left edge (\(k), \(y))")
                    if mismatches > 3 { return XCTFail("\(label): the right edge isn't the left's mirror at (\(k), \(y))") }
                }
            }
            XCTAssertEqual(mismatches, 0, label)
            XCTAssertGreaterThan(inked, 20, "\(label): there is a bar to compare")
            XCTAssertEqual(rtl.text.maxX, ltr.right2x / 2 - (ltr.text.minX - CGFloat(ltr.left) / 2), accuracy: 0.5, "\(label): the text beside its bar")
        }
    }

    /// A quote whose lines run both ways has its bar on each line's own side.
    func testAQuoteOfBothDirectionsHasEachBarOnItsLinesSide() throws {
        let q = try quoteRender("> hello there\n> שלום עולם\n", .natural)
        let first = Int((q.lines[0].midY * 2).rounded(.down)), second = Int((q.lines[1].midY * 2).rounded(.down))
        func inked(_ x: Int, _ y: Int) -> Bool { pixel(q.rep, x, y) != pixel(q.rep, 0, y) }
        XCTAssertTrue(inked(q.left + 4, first), "the left-to-right line's bar on the left")
        XCTAssertFalse(inked(q.right - 5, first))
        XCTAssertTrue(inked(q.right - 5, second), "the right-to-left line's bar on the right")
        XCTAssertFalse(inked(q.left + 4, second))
    }

    /// The page's top rows rendered at 2x, the column's edges in pixels, and the quote's lines.
    private func quoteRender(_ md: String, _ direction: WritingDirection) throws
        -> (rep: NSBitmapImageRep, left: Int, right: Int, right2x: CGFloat, text: NSRect, lines: [NSRect]) {
        let e = RegressionEditor(md) { $0.direction = direction }
        defer { e.close() }
        e.spin(0.3)
        let tv = e.tv
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let ns = e.text as NSString
        var lines: [NSRect] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            if r.length > 0 { lines.append(tv.firstLineRect(for: r)) }
        }
        let rep = try render2x(e, height: (lines.last?.maxY ?? 100) + 20)
        let left = tv.textContainerOrigin.x, right = left + tv.textContainer!.size.width
        let text = tv.firstLineRect(for: ns.range(of: "שלום עולם").location != NSNotFound ? ns.range(of: "שלום עולם") : ns.range(of: "hello"))
        return (rep, Int(left * 2), Int(right * 2), right * 2, text, lines)
    }

    /// The lists and quotes above rendered at 2x to PNGs for a look (only with TEST_RUNNER_TYPE_SNAPSHOT_DIR).
    func testRenderDirectionSnapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        let pages: [(String, String, WritingDirection, String?)] = [
            ("list-ltr", Self.ltrMixed, .natural, nil),
            ("list-rtl", Self.rtlMixed, .natural, nil),
            ("list-rtl-folded", Self.rtlMixed, .natural, "    - English"),
            ("list-rtl-page-english-task", "- [ ] English task\n- [x] done one\n    - child\n", .rightToLeft, nil),
            ("list-hebrew-in-english", "- Groceries\n    - חלב ומוצרים\n        - גבינה\n    - bread\n- [ ] משימה\n", .natural, nil),
            ("notes-code", "- קניות לשבוע\n    note in English\n    ```\n    let x = 1;\n    ```\n- עוד\n\n٢٠٢٦ report\n", .natural, nil),
            ("quotes", "> hello there\n> שלום עולם\n\n> > שלום עולם\n", .natural, nil),
            ("quotes-rtl-page", "> שלום עולם\n\n> > שלום עולם\n", .rightToLeft, nil),
            ("code-rtl-page", "```\nlet x = 1;\n```\n\n- פריט\n    ```\n    code;\n    ```\n", .rightToLeft, nil),
            ("code-ltr-page", "```\nlet x = 1;\n```\n\n- item\n    ```\n    code;\n    ```\n", .natural, nil),
        ]
        for (name, md, direction, fold) in pages {
            let e = RegressionEditor(md) { $0.direction = direction }
            defer { e.close() }
            e.spin(0.3)
            if let fold { e.tv.fold(e.index(of: fold), animated: false); e.spin(0.2) }
            e.tv.layoutManager!.ensureLayout(for: e.tv.textContainer!)
            let height = e.tv.layoutManager!.usedRect(for: e.tv.textContainer!).maxY + e.tv.textContainerOrigin.y + 16
            let rep = try render2x(e, height: height)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
        }
    }

    private func render2x(_ e: RegressionEditor, height: CGFloat) throws -> NSBitmapImageRep {
        let tv = e.tv
        tv.drawsBackground = true
        tv.backgroundColor = tv.palette.page
        tv.caretOverlay.isHidden = true
        let rect = NSRect(x: 0, y: 0, width: tv.bounds.width, height: height)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = rect.size
        tv.cacheDisplay(in: rect, to: rep)
        return rep
    }

    private func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        var p = [Int](repeating: 0, count: 4)
        rep.getPixel(&p, atX: x, y: y)
        return p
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
