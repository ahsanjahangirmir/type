import XCTest
import AppKit
import SwiftUI
@testable import TypeApp

/// Lists and checklists from typing, and a caret that never jumps.
@MainActor
final class ListShortcutTests: XCTestCase {
    private func attr(_ e: LiveEditor, _ key: NSAttributedString.Key, at i: Int) -> Any? {
        e.tv.textStorage!.attribute(key, at: i, effectiveRange: nil)
    }

    func testSpaceAfterDashOrStarMakesABulletedList() {
        for marker in ["-", "*"] {
            let e = LiveEditor("")
            defer { e.close() }
            e.type("\(marker) milk")
            XCTAssertEqual(e.text, "\(marker) milk")
            XCTAssertEqual(attr(e, .typeGlyph, at: 0) as? String, "•", "drawn as a bullet")
            XCTAssertEqual(e.tv.selectedRange().location, (e.text as NSString).length)
        }
    }

    func testSpaceAfterNumberMakesANumberedList() {
        let e = LiveEditor("")
        defer { e.close() }
        e.type("1. first")
        XCTAssertEqual(e.text, "1. first")
        let style = attr(e, .paragraphStyle, at: 0) as? NSParagraphStyle
        XCTAssertGreaterThan(style?.headIndent ?? 0, 0, "indented like a list")
        e.type("\nsecond")
        XCTAssertEqual(e.text, "1. first\n2. second", "Return continues the list")
    }

    func testCheckboxShortcuts() {
        for (typed, expected) in [("[] buy", "- [ ] buy"), ("[ ] buy", "- [ ] buy"), ("[x] done", "- [x] done"), ("- [ ] buy", "- [ ] buy")] {
            let e = LiveEditor("")
            defer { e.close() }
            e.type(typed)
            XCTAssertEqual(e.text, expected, typed)
            let box = (e.text as NSString).range(of: "[").location + 1
            XCTAssertNotNil(attr(e, .typeTaskBox, at: box), "\(typed) draws a checkbox")
        }
    }

    func testIndentedShortcutKeepsTheIndent() {
        let e = LiveEditor("- one\n")
        defer { e.close() }
        e.caret(at: 6)
        e.type("    - two")
        XCTAssertEqual(e.text, "- one\n    - two")
    }

    func testShortcutsOnlyAtTheStartOfALine() {
        for typed in ["a - b", "x 1. y", "note [] here", "# - x", "> - x", "+ item", "1) x"] {
            let e = LiveEditor("")
            defer { e.close() }
            e.type(typed)
            XCTAssertEqual(e.visible, typed, e.text)
            XCTAssertNil(attr(e, .typeTaskBox, at: 0))
            XCTAssertNil(attr(e, .typeGlyph, at: 0), typed)
        }
    }

    func testNoShortcutInsideCodeOrTables() {
        let code = LiveEditor("```\n\n```")
        defer { code.close() }
        code.caret(at: 4)
        code.type("- x")
        XCTAssertEqual(code.text, "```\n- x\n```")
        let table = LiveEditor("| a | b |\n| --- | --- |\n|  | x |")
        defer { table.close() }
        table.caret(at: 26)
        table.type("- y")
        XCTAssertEqual(table.text, "| a | b |\n| --- | --- |\n| - y | x |", "a dash typed in a cell stays text")
    }

    /// Types `text` one key at a time, closing the undo group each key opened (as the app does after each key event).
    private func keys(_ text: String, into e: LiveEditor) {
        let um = e.tv.undoManager!
        for ch in text {
            e.type(String(ch))
            // What AppKit does at the end of every event: close the undo groups it opened.
            let endGroupings = NSSelectorFromString("_endTopLevelGroupings")
            if (UndoManager.self as AnyObject).responds(to: endGroupings) {
                _ = (UndoManager.self as AnyObject).perform(endGroupings)
            }
            XCTAssertEqual(um.groupingLevel, 0, "each key's undo group is closed")
        }
    }

    private func editorWithUndo() -> LiveEditor {
        let e = LiveEditor("")
        e.tv.allowsUndo = true
        e.tv.undoManager!.removeAllActions()
        return e
    }

    func testUndoAfterShortcutRestoresWhatWasTyped() {
        let e = editorWithUndo()
        defer { e.close() }
        let um = e.tv.undoManager!
        keys("- ", into: e)
        XCTAssertEqual(e.text, "- ")
        um.undo()
        XCTAssertEqual(e.visible, "- ", "⌘Z brings back the typed text")
        XCTAssertNil(attr(e, .typeGlyph, at: 0), "as plain text, not a list")
        um.undo()
        XCTAssertEqual(e.text, "", "the typing goes next")
        um.redo()
        XCTAssertEqual(e.visible, "- ")
        um.redo()
        XCTAssertEqual(e.text, "- ", "redo makes the list again")
        XCTAssertEqual(attr(e, .typeGlyph, at: 0) as? String, "•")
    }

    func testUndoStepsAfterTypingIntoTheNewItem() {
        let e = editorWithUndo()
        defer { e.close() }
        let um = e.tv.undoManager!
        keys("[] milk", into: e)
        XCTAssertEqual(e.text, "- [ ] milk")
        um.undo()
        XCTAssertEqual(e.text, "- [ ] ")
        um.undo()
        XCTAssertEqual(e.visible, "[] ")
        XCTAssertNil(attr(e, .typeTaskBox, at: 1))
        um.undo()
        XCTAssertEqual(e.text, "")
    }
}

@MainActor
final class CaretStabilityTests: XCTestCase {
    /// The caret's vertical position and height before typing on an empty line,
    /// and just after typing the first character there.
    private func caretJump(_ markdown: String, at location: Int, typing ch: String = "x",
                           configure: (inout EditorConfig) -> Void = { _ in }) -> (before: NSRect, after: NSRect)? {
        let e = LiveEditor(markdown, configure: configure)
        defer { e.close() }
        e.caret(at: location)
        e.spin(0.05)
        guard let before = e.tv.caretFrame() else { return nil }
        e.type(ch)
        e.spin(0.05)
        guard let after = e.tv.caretFrame() else { return nil }
        return (before, after)
    }

    func testCaretStaysPutWhenTypingStartsOnAnEmptyLine() {
        let cases: [(String, Int, String)] = [
            ("Para one\n\nPara two", 9, "blank line between paragraphs"),
            ("# Title\n", 8, "empty last line after a heading"),
            ("Some text\n", 10, "empty last line after text"),
            ("", 0, "empty document"),
            ("# Title\n\nBody", 8, "blank line after a heading"),
            ("- item\n\nAfter", 7, "blank line after a list"),
            ("Text\n\n\n\nMore", 6, "several blank lines"),
        ]
        for spacing in [true, false] {
            for (text, loc, label) in cases {
                guard let r = caretJump(text, at: loc, configure: { $0.paragraphSpacing = spacing }) else { XCTFail("no caret: \(label)"); continue }
                XCTAssertEqual(r.after.minY, r.before.minY, accuracy: 0.5, "\(label) (spacing \(spacing)) moved vertically")
                XCTAssertEqual(r.after.height, r.before.height, accuracy: 0.5, "\(label) (spacing \(spacing)) changed height")
            }
        }
    }

    func testBlankLinesAreFullHeight() {
        let e = LiveEditor("One\n\nTwo")
        defer { e.close() }
        let lm = e.tv.layoutManager!
        let text = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: 0), effectiveRange: nil)
        let blank = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: 4), effectiveRange: nil)
        XCTAssertEqual(blank.height, text.height, accuracy: 0.5)
    }
}

/// Table cells: the caret keeps to a cell's text, typing never shifts, Backspace never sticks.
@MainActor
final class TableCaretTests: XCTestCase {
    private let table = "| Name | Notes |\n| --- | --- |\n| kdf |   |\n|ab|x|\n\nafter"

    private func loc(_ e: LiveEditor, _ needle: String, plus: Int = 0) -> Int {
        (e.text as NSString).range(of: needle).location + plus
    }

    /// The x where the glyph at `index` is drawn, in view coordinates.
    private func glyphX(_ e: LiveEditor, _ index: Int) -> CGFloat {
        let lm = e.tv.layoutManager!
        let g = lm.glyphIndexForCharacter(at: index)
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x + e.tv.textContainerOrigin.x
    }

    func testEmptyCellHasOneCaretPositionWhereTypingStarts() {
        let e = LiveEditor(table)
        defer { e.close() }
        let emptyStart = loc(e, "| kdf |") + 7   // just after the empty cell's left border
        for probe in emptyStart...(emptyStart + 3) {
            e.caret(at: probe)
            XCTAssertEqual(e.tv.selectedRange().location, emptyStart + 1, "click at \(probe) lands on the empty cell's position")
        }
        let before = e.tv.caretFrame()!.midX
        e.type("z")
        XCTAssertEqual(e.text.components(separatedBy: "\n")[2], "| kdf | z  |")
        XCTAssertEqual(glyphX(e, emptyStart + 1), before, accuracy: 1.5, "the typed letter appears where the caret was")
    }

    func testCaretNeverRestsInCellPadding() {
        let e = LiveEditor(table)
        defer { e.close() }
        let k = loc(e, "kdf")
        e.caret(at: k - 1)
        XCTAssertEqual(e.tv.selectedRange().location, k, "left padding snaps to the text start")
        e.caret(at: loc(e, "| kdf |") + 1)
        XCTAssertEqual(e.tv.selectedRange().location, k)
        e.caret(at: k + 4)
        XCTAssertEqual(e.tv.selectedRange().location, k + 3, "right padding snaps to the text end")
        e.caret(at: loc(e, "| Name"))
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "Name"), "before the first border")
    }

    func testCaretAtTextEndSitsAfterTheTextNotAtTheBorder() {
        let e = LiveEditor(table)
        defer { e.close() }
        // "|ab|x|": no space before the border, so the cell's fill rides on "b".
        let b = loc(e, "|ab|") + 3
        e.caret(at: b)
        let caret = e.tv.caretFrame()!.midX
        let lm = e.tv.layoutManager!
        let font = e.tv.textStorage!.attribute(.font, at: b - 1, effectiveRange: nil) as! NSFont
        let textEnd = glyphX(e, b - 1) + ("b" as NSString).size(withAttributes: [.font: font]).width
        XCTAssertEqual(caret, textEnd, accuracy: 1.5)
        _ = lm
        e.type("c")
        XCTAssertEqual(glyphX(e, b), caret, accuracy: 1.5, "typing at the end appears at the caret")
    }

    func testArrowKeysMoveBetweenCells() {
        let e = LiveEditor(table)
        defer { e.close() }
        let notes = loc(e, "Notes")
        e.caret(at: notes)
        e.tv.moveLeft(nil)
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "Name") + 4, "left from a cell's start goes to the previous cell's end")
        e.tv.moveRight(nil)
        XCTAssertEqual(e.tv.selectedRange().location, notes, "right from a cell's end goes to the next cell's start")
        e.caret(at: notes + 5)
        e.tv.moveRight(nil)
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "kdf"), "and on to the next row")
        e.caret(at: loc(e, "|x|") + 2)
        e.tv.moveRight(nil)
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "after") - 1, "past the last cell: the line after the table")
    }

    /// Backspace at a cell's start deletes no border: it steps back to the end of the cell before
    /// (from a row's first cell, the row above's last). In a row left empty it takes the row away.
    func testBackspaceAndDeleteAtCellEdges() {
        let e = LiveEditor(table)
        defer { e.close() }
        let original = e.text
        let k = loc(e, "kdf")
        e.caret(at: k)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, original)
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "Notes", plus: 5), "steps back to the end of the row above")
        e.caret(at: k + 3)
        e.tv.deleteForward(nil)
        XCTAssertEqual(e.text, original, "Delete at a cell's end deletes nothing")
        e.tv.deleteBackward(nil); e.tv.deleteBackward(nil); e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text.components(separatedBy: "\n")[2], "|  |   |", "deleting a cell's text leaves an empty cell")
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "| Name | Notes |\n| --- | --- |\n|ab|x|\n\nafter", "Backspace in the emptied row takes the row away")
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "Notes", plus: 5))
    }

    func testDeletingAcrossCellsKeepsTheTable() {
        let e = LiveEditor(table)
        defer { e.close() }
        let start = loc(e, "ame")
        e.tv.setSelectedRange(NSRange(location: start, length: loc(e, "kdf", plus: 2) - start))
        e.tv.deleteBackward(nil)
        let lines = e.text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "| N |  |")
        XCTAssertEqual(lines[1], "| --- | --- |")
        XCTAssertEqual(lines[2], "| f |   |")
        XCTAssertEqual(lines.count, 6)
    }

    func testTypingOverCellsKeepsTheTable() {
        let e = LiveEditor(table)
        defer { e.close() }
        let start = loc(e, "Name")
        e.tv.setSelectedRange(NSRange(location: start, length: loc(e, "Notes", plus: 5) - start))
        e.type("Q")
        XCTAssertEqual(e.text.components(separatedBy: "\n")[0], "| Q |  |")
    }

    func testSelectionFromTextIntoATableKeepsLineBreaks() {
        let e = LiveEditor("intro words\n" + table)
        defer { e.close() }
        let start = loc(e, "words")
        e.tv.setSelectedRange(NSRange(location: start, length: loc(e, "ame") - start))
        e.tv.deleteBackward(nil)
        XCTAssertTrue(e.text.hasPrefix("intro \n| ame | Notes |"), e.text)
    }

    func testBackspaceAfterATableNeverMergesIntoIt() {
        let e = LiveEditor("| a | b |\n| --- | --- |\n| 1 | 2 |\npara")
        defer { e.close() }
        e.caret(at: loc(e, "para"))
        e.tv.deleteBackward(nil)
        XCTAssertTrue(e.text.hasSuffix("| 1 | 2 |\npara"))
        XCTAssertEqual(e.tv.selectedRange().location, loc(e, "2 |") + 1, "the caret steps into the last cell")
    }

    func testPastingLinesIntoACellKeepsOneLine() {
        let e = LiveEditor(table)
        defer { e.close() }
        let pb = NSPasteboard(name: NSPasteboard.Name("type-test-\(UUID().uuidString)"))
        pb.declareTypes([.string], owner: nil)
        pb.setString("one\ntwo", forType: .string)
        e.caret(at: loc(e, "kdf", plus: 3))
        XCTAssertTrue(e.tv.readSelection(from: pb, type: .string))
        XCTAssertEqual(e.text.components(separatedBy: "\n")[2], "| kdfone two |   |")
        pb.releaseGlobally()
    }

    func testGridBordersMatchTheHiddenPipes() {
        let e = LiveEditor(table)
        defer { e.close() }
        guard let t = e.tv.tableContext(at: 2) else { return XCTFail("no table") }
        let borders = e.tv.tableBorders(t.block)
        XCTAssertEqual(borders.count, 3)
        let font = e.tv.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        let pipe = ("|" as NSString).size(withAttributes: [.font: MarkdownStyler(config: e.tv.config!).font()]).width
        _ = font
        for (i, row) in t.rows.enumerated() where i != 1 {
            let cells = e.tv.tableCells(in: row)
            for (n, cell) in cells.enumerated() where n < borders.count {
                XCTAssertEqual(glyphX(e, cell.pipe) + pipe / 2, borders[n], accuracy: 1.5, "row \(i) border \(n)")
            }
        }
    }
}

/// Renders selections and tables to PNGs for visual review (only with TEST_RUNNER_TYPE_SNAPSHOT_DIR).
@MainActor
final class EditorUsabilitySnapshotTests: XCTestCase {
    static let prose = """
    # Release notes

    Webhooks let a service **push events** to you instead of polling, and they arrive as signed requests.

    - Retries back off with jitter
    - Deliveries are *idempotent*
    - [ ] Rotate the signing secret
    - [x] Document the payload

    > Treat every payload as untrusted until its signature checks out.

    The end.
    """

    static let skills = """
    ## Skills

    | Skill | Link | Notes |
    | --- | --- | --- |
    |https://github.com/anthropics/skills  |  |  |
    | [Writing](https://example.com/writing) | docs | kdf |
    |ab|x|  |
    """

    private func render(_ markdown: String, name: String, dark: Bool = false, prepare: (TypeTextView) -> Void) throws {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        var config = AppSettings.shared.editorConfig
        config.fontChoice = .serif
        config.fontSize = 17
        config.focusMode = false
        config.typewriterScrolling = false
        config.hideCaret = false
        let controller = EditorController()
        let view = EditorTextView(text: .constant(markdown), config: config, controller: controller)
            .frame(width: 760, height: 620)
            .background(Color(nsColor: (dark ? PaperTheme.slate : PaperTheme.paper).nsColor))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        guard let tv = controller.textView else { return XCTFail("no text view") }
        window.makeFirstResponder(tv)
        prepare(tv)
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        tv.needsDisplay = true
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        // The caret is a layer, which cacheDisplay skips: draw it in.
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        let composed = NSImage(size: host.bounds.size, flipped: true) { r in
            image.draw(in: r)
            if tv.caretOverlay.isCaretVisible, let frame = tv.caretFrame() {
                tv.caretOverlay.color.setFill()
                NSBezierPath(roundedRect: tv.convert(frame, to: host), xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try NSBitmapImageRep(data: composed.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            .write(to: dir.appendingPathComponent("\(name).png"))
        window.close()
    }

    private func range(_ tv: TypeTextView, from a: String, to b: String, endOffset: Int = 0) -> NSRange {
        let ns = tv.string as NSString
        let start = ns.range(of: a).location
        let end = ns.range(of: b).location + endOffset
        return NSRange(location: start, length: end - start)
    }

    func testRenderSelections() throws {
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try render(Self.prose, name: "selection-prose-\(suffix)", dark: dark) { tv in
                tv.setSelectedRange(self.range(tv, from: "notes", to: "its signature"))
            }
            try render(Self.skills, name: "selection-table-cells-\(suffix)", dark: dark) { tv in
                tv.setSelectedRange(self.range(tv, from: "Link", to: "docs", endOffset: 4))
            }
            try render(Self.skills, name: "selection-table-whole-\(suffix)", dark: dark) { tv in
                tv.setSelectedRange(NSRange(location: 3, length: (tv.string as NSString).length - 3))
            }
            try render(Self.skills, name: "selection-in-cell-\(suffix)", dark: dark) { tv in
                tv.setSelectedRange(self.range(tv, from: "Writing", to: "](https", endOffset: 0))
            }
            try render(Self.skills, name: "caret-empty-cell-\(suffix)", dark: dark) { tv in
                let ns = tv.string as NSString
                tv.setSelectedRange(NSRange(location: ns.range(of: "skills  |").location + 10, length: 0))
            }
        }
    }
}
