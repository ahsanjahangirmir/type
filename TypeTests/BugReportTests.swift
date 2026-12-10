import XCTest
import SwiftUI
@testable import TypeApp

/// Regression tests for the December bug report: tables, ⌘⌫ in the page list, Copy Path, the
/// bullet's hover halo and who sets the pointer over the page.
@MainActor
final class BugReportTests: XCTestCase {
    private var dirs: [URL] = []

    private var tagSuites: [String] = []

    override func tearDown() {
        for suite in tagSuites { UserDefaults().removePersistentDomain(forName: suite) }
        tagSuites = []
        Motion.overrideReduced = nil
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("bugreport-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        dirs.append(u)
        return u
    }

    private func spin(_ seconds: TimeInterval = 0.1) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: Tables

    /// The table from the report: rows with text and empty rows between them.
    static let table = "intro\n\n| hello |   |   |\n| --- | --- | --- |\n| wrgkrwg |   |   |\n|   |   |   |\n| wgkrg |   |   |\n\nafter"

    /// Every table row has the table's columns, no line of the table shows its Markdown, and the
    /// styling matches the text styled from scratch.
    private func assertTableIntact(_ tv: TypeTextView, columns: Int = 3, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = tv.string
        XCTAssertEqual(TableFuzz.exposedPipeLines(text), [], "no row shows its Markdown: \(message)", file: file, line: line)
        let ns = text as NSString
        for block in MarkdownStyler.scanBlocks(ns).tables {
            guard let context = tv.tableContext(at: block.location) else { XCTFail("no table at \(block): \(message)", file: file, line: line); continue }
            XCTAssertEqual(context.block, block, "the table's lines are the scanned ones: \(message)", file: file, line: line)
            for (i, row) in context.rows.enumerated() where i != TypeTextView.TableContext.divider {
                XCTAssertEqual(tv.tableCells(in: row).count, columns, "row “\(ns.substring(with: row))” keeps \(columns) cells: \(message)", file: file, line: line)
            }
        }
        let styler = MarkdownStyler(config: tv.config!)
        let fresh = NSTextStorage(string: text)
        styler.style(fresh, range: nil, blocks: MarkdownStyler.scanBlocks(fresh.string as NSString))
        XCTAssertEqual(TableFuzz.look(tv.textStorage!), TableFuzz.look(fresh), "styled as from scratch: \(message)", file: file, line: line)
    }

    /// The row (without its newline) holding `location`.
    private func row(_ text: String, at location: Int) -> NSRange {
        var line = (text as NSString).lineRange(for: NSRange(location: location, length: 0))
        if line.length > 0, (text as NSString).character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        return line
    }

    /// Backspace at the start of an empty row's first cell takes the row away, leaving the caret
    /// at the end of the row above.
    func testBackspaceInAnEmptyRowDeletesIt() {
        let e = RegressionEditor(Self.table)
        defer { e.close() }
        let ns = e.text as NSString
        let empty = ns.range(of: "|   |   |   |\n| wgkrg").location
        e.caret(e.tv.tableCells(in: row(e.text, at: empty))[0].content.location)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, Self.table.replacingOccurrences(of: "|   |   |   |\n", with: ""))
        let above = row(e.text, at: (e.text as NSString).range(of: "wrgkrwg").location)
        XCTAssertEqual(e.sel, NSRange(location: NSMaxRange(e.tv.tableCells(in: above).last!.content), length: 0), "the caret ends the row above")
        assertTableIntact(e.tv, "after deleting the row")
        e.undo.undo()
        XCTAssertEqual(e.text, Self.table, "Undo brings the row back")
    }

    /// Anywhere else at a cell's start, Backspace steps back to the end of the cell before,
    /// leaving the text alone.
    func testBackspaceAtACellsStartStepsBack() {
        let e = RegressionEditor(Self.table)
        defer { e.close() }
        let ns = e.text as NSString
        let cells = e.tv.tableCells(in: row(e.text, at: ns.range(of: "wgkrg").location))
        // The second cell steps back to the end of "wgkrg".
        e.caret(cells[1].content.location)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, Self.table)
        XCTAssertEqual(e.sel.location, NSMaxRange(ns.range(of: "wgkrg")))
        // The first cell of a row with text steps back to the end of the row above.
        e.caret(ns.range(of: "wgkrg").location)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, Self.table, "a row with text stays")
        let above = row(e.text, at: ns.range(of: "| wgkrg").location - 1)
        XCTAssertEqual(e.sel.location, NSMaxRange(e.tv.tableCells(in: above).last!.content))
        // The header's first cell selects the whole table (a second Backspace deletes it), as at
        // the start of an image or diagram.
        e.caret(ns.range(of: "hello").location)
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, Self.table)
        XCTAssertEqual(e.sel, MarkdownStyler.scanBlocks(ns).tables[0])
    }

    /// Typing above a table used to leave its grid on the old lines: the table then drew and
    /// edited the wrong rows, and Return in it showed the Markdown.
    func testTableFollowsEditsAboveIt() {
        for before in ["intro\n\n", "first line\n\nintro\n\n"] {
            let source = Self.table.replacingOccurrences(of: "intro\n\n", with: before)
            let e = RegressionEditor(source)
            defer { e.close() }
            e.caret(2)
            e.type("abc")
            e.spin()
            assertTableIntact(e.tv, "after typing above")
            let ns = e.text as NSString
            let mid = ns.range(of: "|   |   |   |\n| wgkrg").location + 2
            XCTAssertEqual(e.tv.tableContext(at: mid).map { ns.substring(with: $0.rows[0]) }, "| hello |   |   |")
            e.caret(mid)
            e.type("\n")
            e.spin()
            assertTableIntact(e.tv, "after Return in the empty row")
            XCTAssertEqual(MarkdownStyler.scanBlocks(e.text as NSString).tables.count, 1)
            XCTAssertEqual(e.text.components(separatedBy: "\n").filter { $0.hasPrefix("|") }.count, 6, "Return added a row")
        }
    }

    /// Undo can leave the caret after a row's last border; what's typed next still goes in a cell.
    func testTypingAfterUndoStaysInTheTable() {
        let source = "intro\n\n| hello |   |   |\n| --- | --- | --- |\n| wrgkrwg |   |   |\n|   |   |   |\n| wgkrg |   |   |\n\nafter"
        for undoWhat in ["row-delete", "return", "typing", "tab-row"] {
            let e = RegressionEditor(source)
            defer { e.close() }
            let ns = e.text as NSString
            switch undoWhat {
            case "row-delete":
                e.caret(ns.range(of: "|   |   |   |\n| wgkrg").location + 2)
                e.command(#selector(NSResponder.deleteBackward(_:)))
            case "return":
                e.caret(ns.range(of: "wrgkrwg").location + 3)
                e.type("\n")
            case "typing":
                e.caret(ns.range(of: "wgkrg").location + 5)
                e.type("q")
            default:
                e.caret(ns.range(of: "wgkrg").location + 5)
                e.type("\t\t\t")
            }
            e.undo.undo()
            e.spin()
            e.type("Z")
            e.spin()
            assertTableIntact(e.tv, "typing after undoing \(undoWhat)")
            let line = e.text.components(separatedBy: "\n").first { $0.contains("Z") }
            XCTAssertEqual(line?.hasPrefix("|"), true, "Z went into a row (\(undoWhat)): \(line ?? "nil")")
        }
    }

    /// Words typed into a cell keep the spaces between them (a space just typed is the cell's
    /// padding until the next word, and the caret must stay after it).
    func testTypingWordsInACellKeepsTheirSpaces() {
        let e = RegressionEditor("| a | b |\n| --- | --- |\n|  | x |")
        defer { e.close() }
        e.caret(26)
        e.type("one two  three")
        XCTAssertEqual(e.text, "| a | b |\n| --- | --- |\n| one two  three | x |")
        assertTableIntact(e.tv, columns: 2, "after typing words")
    }

    /// Clicks, keys and undo at random over a few tables: no table ever shows its Markdown or
    /// keeps stale styling, and nothing registers undo outside an event.
    func testTablesSurviveRandomEditing() {
        let sources = [
            "intro\n\n| hello |   |   |\n| --- | --- | --- |\n| wrgkrwg |   |   |\n|   |   |   |\n| wgkrg |   |   |\n|   |   |   |\n\nafter",
            "| A | B |\n|---|---|\n| one | two |\n|  |  |",
            "top\n| x \\| y | `a|b` | z |\n| :-- | :--: | --: |\n| 1 |\n| 2 | 3 | 4 | 5 |\nbelow",
        ]
        let seeds = Int(ProcessInfo.processInfo.environment["FUZZ_SEEDS"] ?? "") ?? 18
        var failures: [String] = []
        for seed in 1...seeds where failures.count < 3 {
            let e = FuzzEditor(sources[seed % sources.count])
            e.window.orderFrontRegardless()
            e.window.makeFirstResponder(e.tv)
            var f = TableFuzz(e: e, rng: UInt64(seed))
            var log: [String] = []
            for step in 0..<60 {
                let action = f.step()
                e.spin(0.01)
                log.append("\(action) -> sel \(NSStringFromRange(e.sel)): \(e.text.replacingOccurrences(of: "\n", with: "⏎"))")
                let stray = e.undo.stray
                e.undo.stray = []
                let exposed = TableFuzz.exposedPipeLines(e.text)
                let stale = TableFuzz.look(e.tv.textStorage!) != f.freshLook()
                if !exposed.isEmpty || stale || !stray.isEmpty {
                    failures.append("seed \(seed) step \(step): exposed \(exposed), stale \(stale), stray undo \(stray.count)\n" + log.suffix(6).joined(separator: "\n"))
                    break
                }
            }
            e.window.close()
        }
        XCTAssertEqual(failures, [])
    }

    // MARK: ⌘⌫ in the page list

    private struct Library {
        let store: LibraryStore
        let notebook: URL
        func page(_ name: String) -> URL { notebook.appendingPathComponent(name + ".md").standardizedFileURL }
    }

    /// A library in a temporary folder whose "Trash" is another temporary folder.
    private func makeLibrary(_ pages: [String]) throws -> Library {
        let root = tmp(), bin = tmp()
        let notebook = root.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notebook, withIntermediateDirectories: true)
        for name in pages {
            try "# \(name)\n".write(to: notebook.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        }
        let store = LibraryStore(rootURL: root, watch: false)
        store.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        // Tags in a suite of their own: the test host shares the app's settings.
        let suite = "BugReportTests-\(UUID().uuidString)"
        tagSuites.append(suite)
        store.tags = PageTags(defaults: UserDefaults(suiteName: suite)!)
        store.refresh()
        return Library(store: store, notebook: notebook.standardizedFileURL)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// ⌘⌫ again and again: each time the page selected then goes, and the next one is selected.
    /// The second press used to reach for the page already trashed ("no longer available"), and
    /// after a new page was added, ⌘⌫ trashed that instead of the one selected.
    func testCommandDeleteTrashesWhatIsSelectedEachTime() throws {
        let lib = try makeLibrary(["Alpha", "Beta", "Gamma", "Delta"])
        let state = LibraryWindowState(library: lib.store)
        let undo = UndoManager()
        let (a, b, c, d) = (lib.page("Alpha"), lib.page("Beta"), lib.page("Gamma"), lib.page("Delta"))
        state.notebook = lib.notebook
        state.pageOrder = [a, b, c, d]
        state.page = b
        state.trashSelectedPage(undoManager: undo)
        XCTAssertFalse(exists(b))
        XCTAssertEqual(state.page, c, "the page after it is selected")
        spin()
        // The sidebar's list hasn't caught up yet: the trashed page is still in it.
        state.trashSelectedPage(undoManager: undo)
        XCTAssertFalse(exists(c), "the second ⌘⌫ trashes the page now selected")
        XCTAssertEqual(state.page, d)
        spin()
        state.pageOrder = [a, d]
        state.trashSelectedPage(undoManager: undo)
        XCTAssertFalse(exists(d))
        XCTAssertEqual(state.page, a, "the last page selects the one before it")
        spin()
        // A new page arrives at the top of the list; ⌘⌫ still trashes the selected one.
        let fresh = try lib.store.createPage(in: lib.notebook, title: "Fresh", text: "# Fresh\n")
        state.pageOrder = [fresh, a]
        state.page = a
        state.trashSelectedPage(undoManager: undo)
        XCTAssertFalse(exists(a))
        XCTAssertTrue(exists(fresh), "the new page stays")
        XCTAssertEqual(state.page, fresh)
        XCTAssertTrue(undo.canUndo)
    }

    /// A page already gone from disk (trashed in Finder) is no error: the list moves on to the next.
    func testTrashingAPageAlreadyGoneMovesOn() throws {
        let lib = try makeLibrary(["Alpha", "Beta"])
        let state = LibraryWindowState(library: lib.store)
        let (a, b) = (lib.page("Alpha"), lib.page("Beta"))
        state.notebook = lib.notebook
        state.pageOrder = [a, b]
        state.page = a
        try FileManager.default.removeItem(at: a)
        XCTAssertEqual(state.pageAfterTrashing(a), b)
        state.trashSelectedPage(undoManager: UndoManager())
        XCTAssertEqual(state.page, b)
        XCTAssertTrue(exists(b))
        XCTAssertNil(state.pendingTrash)
    }

    /// The page after one that goes skips pages no longer on disk.
    func testPageAfterTrashingSkipsPagesAlreadyGone() throws {
        let lib = try makeLibrary(["A", "B", "C"])
        let state = LibraryWindowState(library: lib.store)
        state.pageOrder = [lib.page("A"), lib.page("B"), lib.page("C")]
        try FileManager.default.removeItem(at: lib.page("B"))
        XCTAssertEqual(state.pageAfterTrashing(lib.page("A")), lib.page("C"))
        XCTAssertEqual(state.pageAfterTrashing(lib.page("C")), lib.page("A"))
        XCTAssertNil(state.pageAfterTrashing(lib.page("Elsewhere")))
        state.pageOrder = [lib.page("A")]
        XCTAssertNil(state.pageAfterTrashing(lib.page("A")), "nothing left to select")
    }

    /// A page made while the list is filtered by a tag gets the tag, so the list shows it; with no
    /// filter (or another notebook's) it starts untagged.
    func testANewPageWhileFilteredTakesTheFiltersTag() throws {
        let lib = try makeLibrary(["One"])
        let state = LibraryWindowState(library: lib.store)
        state.notebook = lib.notebook
        state.newPage()
        let plain = try XCTUnwrap(state.page)
        XCTAssertEqual(lib.store.tags.tags(for: plain), [])
        state.tagFilter = .green
        state.newPage()
        let tagged = try XCTUnwrap(state.page)
        XCTAssertNotEqual(tagged, plain)
        XCTAssertEqual(lib.store.tags.tags(for: tagged), [.green])
        let elsewhere = lib.notebook.deletingLastPathComponent().appendingPathComponent("Other.md")
        state.tagNewPage(elsewhere, in: elsewhere.deletingLastPathComponent())
        XCTAssertEqual(lib.store.tags.tags(for: elsewhere), [], "only in the notebook the list shows")
    }

    // MARK: Copy Path

    func testCopyPathPutsTheFullPathOnThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("type-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        copyPath(of: URL(fileURLWithPath: "/Users/someone/Documents/Type/Notes/../Notes/A page.md"), to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "/Users/someone/Documents/Type/Notes/A page.md")
    }

    // MARK: Bullets

    private static let bullets = "Intro\n\n- one\n- two\n  - nested\n- [ ] task\n1. first\n"

    private func anchor(_ e: RegressionEditor, _ line: String) -> Int { (e.text as NSString).range(of: line).location }

    /// The pointer over a bullet: the halo blooms around the drawn bullet, the bullet swells, a
    /// press dips both, and moving off settles it.
    func testHoveringABulletBloomsItsHalo() throws {
        Motion.overrideReduced = false
        let e = RegressionEditor(Self.bullets)
        defer { e.close() }
        let two = anchor(e, "- two")
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(two))
        XCTAssertEqual(e.tv.bulletAnchor(at: NSPoint(x: ring.ink.midX, y: ring.ink.midY)), two)
        e.tv.setBulletHover(two)
        let halo = e.tv.outlining.bulletHalo
        XCTAssertTrue(halo.isShown)
        XCTAssertTrue(halo.superview === e.tv)
        XCTAssertEqual(halo.frame.midX, ring.ink.midX, accuracy: 0.5, "centred on the bullet's ink")
        XCTAssertEqual(halo.frame.midY, ring.ink.midY, accuracy: 0.5)
        XCTAssertGreaterThan(halo.frame.width, ring.rect.height, "a little wider than a folded item's ring")
        XCTAssertNil(halo.hitTest(NSPoint(x: halo.frame.midX, y: halo.frame.midY)), "clicks go to the text view")
        XCTAssertEqual(halo.haloScale, 1)
        XCTAssertEqual(halo.dotScale, BulletHaloView.swell, "the bullet swells")
        XCTAssertEqual(halo.dotOpacity, 1)
        e.tv.pressBullet(true)
        XCTAssertEqual(halo.haloScale, BulletHaloView.pressedHalo, "a press dips it")
        XCTAssertEqual(halo.dotScale, BulletHaloView.pressedSwell)
        e.tv.pressBullet(false)
        XCTAssertEqual(halo.dotScale, BulletHaloView.swell)
        e.tv.setBulletHover(nil)
        XCTAssertFalse(halo.isShown)
        XCTAssertEqual(halo.haloOpacity, 0)
        XCTAssertEqual(halo.dotScale, 1, "the bullet goes back to its size")
        e.spin(0.3)
        XCTAssertEqual(halo.dotOpacity, 0, "and the dot over it goes once it has")
    }

    /// Only a bullet blooms: not a checkbox, a number, or the item zoomed into.
    func testOnlyBulletsBloom() throws {
        let e = RegressionEditor(Self.bullets)
        defer { e.close() }
        for line in ["- [ ] task", "1. first"] {
            let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(anchor(e, line)))
            XCTAssertNil(e.tv.bulletAnchor(at: NSPoint(x: ring.rect.midX, y: ring.rect.midY)), line)
        }
        e.tv.setBulletHover(anchor(e, "- [ ] task"))
        XCTAssertFalse(e.tv.outlining.bulletHalo.isShown, "a checkbox ticks; it doesn't zoom")
        let one = anchor(e, "- one")
        XCTAssertTrue(e.tv.zoom(into: one, animated: false))
        // Zoomed into, the item is drawn as the title, without its bullet: where it was does nothing.
        XCTAssertNil(e.tv.foldedBulletRingRect(one), "the title shows no bullet")
        let lm = try XCTUnwrap(e.tv.layoutManager)
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: one), effectiveRange: nil)
        let start = NSPoint(x: frag.minX + e.tv.textContainerOrigin.x + 4, y: frag.midY + e.tv.textContainerOrigin.y)
        XCTAssertNil(e.tv.bulletAnchor(at: start), "the zoomed item's bullet does nothing")
    }

    /// The halo goes at once when the text changes, scrolls or zooms under it (the bullet it was
    /// around may have moved).
    func testHaloGoesWhenTheTextMoves() {
        let e = RegressionEditor(Self.bullets)
        defer { e.close() }
        let halo = e.tv.outlining.bulletHalo
        e.tv.setBulletHover(anchor(e, "- two"))
        XCTAssertTrue(halo.isShown)
        e.caret(0)
        e.type("x")
        XCTAssertFalse(halo.isShown, "typing")
        XCTAssertNil(e.tv.outlining.bulletHoverAnchor)
        e.tv.setBulletHover(anchor(e, "- two"))
        e.tv.zoom(into: anchor(e, "- two"), animated: false)
        XCTAssertFalse(halo.isShown, "zooming")
        e.tv.zoomOut(animated: false)
        e.tv.setBulletHover(anchor(e, "- one"))
        XCTAssertTrue(halo.isShown)
        e.tv.enclosingScrollView!.contentView.scroll(to: NSPoint(x: 0, y: 40))
        e.spin(0.05)
        XCTAssertFalse(halo.isShown, "scrolling")
        // An edit while the halo is still settling from the pointer leaving takes the dot away too.
        e.tv.setBulletHover(anchor(e, "- one"))
        e.tv.setBulletHover(nil)
        XCTAssertTrue(halo.isVisible, "settling")
        e.caret(0)
        e.type("y")
        XCTAssertFalse(halo.isVisible, "an edit while it settles")
    }

    /// With Reduce Motion the halo only fades: nothing scales.
    func testHaloOnlyFadesWithReducedMotion() {
        Motion.overrideReduced = true
        let e = RegressionEditor(Self.bullets)
        defer { e.close() }
        let halo = e.tv.outlining.bulletHalo
        e.tv.setBulletHover(anchor(e, "- one"))
        XCTAssertTrue(halo.isShown)
        XCTAssertEqual(halo.haloScale, 1)
        XCTAssertEqual(halo.dotScale, 1)
        e.tv.pressBullet(true)
        XCTAssertEqual(halo.dotScale, 1)
        XCTAssertEqual(halo.haloScale, 1)
    }

    // MARK: Checklist strikethrough

    private static let tasks = "- [ ] oooooooooo oooooooooo oooooooooo\n- [x] done already\n\nafter\n"

    /// The box's middle character of the item whose text starts with `text`.
    private func box(_ e: RegressionEditor, _ text: String) -> Int { (e.text as NSString).range(of: text).location - 3 }

    private func clickBox(_ e: RegressionEditor, _ box: Int) {
        let r = e.tv.checkboxRect(forCharacterAt: box)
        let w = e.tv.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: w, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        e.event { e.tv.mouseDown(with: down) }
    }

    /// Ticking an item draws its strikethrough in over its text while the text eases to the muted
    /// colour; when it's done, the item is styled as before and nothing is left behind.
    func testTickingAnItemDrawsItsStrikethroughIn() throws {
        Motion.overrideReduced = false
        let e = RegressionEditor(Self.tasks)
        defer { e.close() }
        let b = box(e, "oooo")
        clickBox(e, b)
        XCTAssertTrue(e.text.hasPrefix("- [x] oooo"))
        let reveal = try XCTUnwrap(e.tv.strikeReveals.first)
        XCTAssertTrue(reveal.striking)
        XCTAssertEqual((e.text as NSString).substring(with: reveal.range), "oooooooooo oooooooooo oooooooooo")
        XCTAssertNotNil(e.tv.strikeLink)
        // The display link doesn't run in a window that isn't on screen: the test moves it along.
        e.spin(0.16)
        e.tv.tickStrikeReveals()
        let lm = try XCTUnwrap(e.tv.layoutManager)
        let mid = try XCTUnwrap(lm.temporaryAttribute(.foregroundColor, atCharacterIndex: reveal.range.location + 2, effectiveRange: nil) as? NSColor,
                                "the text is part way to the muted colour")
        let ink = try XCTUnwrap(e.tv.palette.ink.usingColorSpace(.sRGB)), muted = try XCTUnwrap(e.tv.palette.muted.usingColorSpace(.sRGB))
        let now = try XCTUnwrap(mid.usingColorSpace(.sRGB))
        XCTAssertNotEqual(now.alphaComponent == ink.alphaComponent && now.redComponent == ink.redComponent, true, "no longer ink")
        XCTAssertNotEqual(now.alphaComponent == muted.alphaComponent && now.redComponent == muted.redComponent, true, "not muted yet")
        XCTAssertFalse(e.tv.strikeReveals.isEmpty)
        e.spin(0.5)
        e.tv.tickStrikeReveals()
        XCTAssertTrue(e.tv.strikeReveals.isEmpty)
        XCTAssertNil(e.tv.strikeLink)
        XCTAssertNil(lm.temporaryAttribute(.foregroundColor, atCharacterIndex: reveal.range.location + 2, effectiveRange: nil))
        let storage = try XCTUnwrap(e.tv.textStorage)
        XCTAssertNotNil(storage.attribute(.strikethroughStyle, at: reveal.range.location + 2, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(.foregroundColor, at: reveal.range.location + 2, effectiveRange: nil) as? NSColor, e.tv.palette.muted)
    }

    /// Unticking draws the line back out; an edit while it moves ends it at once; with Reduce
    /// Motion the strikethrough just appears.
    func testUntickingEditingAndReducedMotion() throws {
        Motion.overrideReduced = false
        let e = RegressionEditor(Self.tasks)
        defer { e.close() }
        let done = box(e, "done already")
        clickBox(e, done)
        XCTAssertTrue(e.text.contains("- [ ] done already"))
        let reveal = try XCTUnwrap(e.tv.strikeReveals.first)
        XCTAssertFalse(reveal.striking)
        e.caret(e.text.count - 1)
        e.type("z")
        XCTAssertTrue(e.tv.strikeReveals.isEmpty, "an edit ends it")
        XCTAssertNil(e.tv.strikeLink)
        Motion.overrideReduced = true
        clickBox(e, done)
        XCTAssertTrue(e.text.contains("- [x] done already"))
        XCTAssertTrue(e.tv.strikeReveals.isEmpty)
        XCTAssertNil(e.tv.strikeLink)
    }

    /// What the page draws part way: the line covers the start of the text and not the end, both
    /// ticking (AppKit's strikethrough, clipped) and unticking (drawn over the text, clipped).
    func testTheStrikethroughIsDrawnOnlyAsFarAsItHasGot() throws {
        Motion.overrideReduced = false
        let e = RegressionEditor(Self.tasks)
        defer { e.close() }
        let b = box(e, "oooo")
        let range = try XCTUnwrap(e.tv.taskText(forBoxAt: b))
        let seg = try XCTUnwrap(e.tv.strikeSegments(range).first).offsetBy(dx: e.tv.textContainerOrigin.x, dy: e.tv.textContainerOrigin.y)
        let plain = try render(e.tv, seg)
        clickBox(e, b)
        e.tv.finishStrikeReveals()
        let struck = try render(e.tv, seg)
        // The strikethrough's row: inked right across when struck, broken up when not.
        let row = try XCTUnwrap((0..<plain.pixelsHigh).first { inked(struck, $0, 0, 1) > 0.95 && inked(plain, $0, 0, 1) < 0.7 }, "a strikethrough row")
        func halfway(striking: Bool) -> StrikeReveal {
            StrikeReveal(range: range, striking: striking, start: CACurrentMediaTime() - 50, duration: 100, recolours: false)
        }
        e.tv.strikeReveals = [halfway(striking: true)]
        let ticking = try render(e.tv, seg)
        XCTAssertGreaterThan(inked(ticking, row, 0.05, 0.4), 0.95, "drawn in at the start")
        XCTAssertLessThan(inked(ticking, row, 0.6, 0.95), 0.7, "not yet at the end")
        e.tv.strikeReveals = []
        clickBox(e, b)  // untick
        e.tv.strikeReveals = [halfway(striking: false)]
        let unticking = try render(e.tv, seg)
        XCTAssertGreaterThan(inked(unticking, row, 0.05, 0.4), 0.95, "still there at the start")
        XCTAssertLessThan(inked(unticking, row, 0.6, 0.95), 0.7, "gone from the end")
        e.tv.strikeReveals = []
    }

    private static let pad: CGFloat = 8

    /// The text's line, with a little page either side.
    private func render(_ view: NSView, _ rect: NSRect) throws -> NSBitmapImageRep {
        let rect = rect.insetBy(dx: -Self.pad, dy: 0)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return rep
    }

    /// The share of pixels in `row` between fractions `from` and `to` of the text's width that
    /// differ clearly from the page.
    private func inked(_ rep: NSBitmapImageRep, _ row: Int, _ from: CGFloat, _ to: CGFloat) -> Double {
        let page = rep.colorAt(x: 1, y: row)?.usingColorSpace(.sRGB)
        let scale = CGFloat(rep.pixelsWide) / (rep.size.width)
        let text = rep.size.width - 2 * Self.pad
        let lo = Int((Self.pad + text * from) * scale), hi = Int((Self.pad + text * to) * scale)
        guard hi > lo, let page else { return 0 }
        var n = 0
        for x in lo..<hi {
            guard let c = rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { continue }
            if abs(c.brightnessComponent - page.brightnessComponent) > 0.12 { n += 1 }
        }
        return Double(n) / Double(hi - lo)
    }

    // MARK: The pointer

    /// SwiftUI drawn over the text covers it; SwiftUI that takes no clicks doesn't.
    func testSwiftUIOverTheTextSetsItsOwnPointer() throws {
        let controller = EditorController()
        var config = AppSettings.shared.editorConfig
        config.bodyWeight = .regular
        let text = "Some plain text to point at, and more of it after.\n"
        let view = ZStack(alignment: .topLeading) {
            EditorTextView(text: .constant(text), config: config, controller: controller, baseURL: nil)
            Button("Over") {}.frame(width: 120, height: 40).background(Color.red).offset(x: 0, y: 0)
            Color.blue.frame(width: 900, height: 30).allowsHitTesting(false).offset(y: 200)
        }
        .frame(width: 900, height: 600)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        spin(0.4)
        let tv = try XCTUnwrap(controller.textView)
        let root = window.contentView!
        func windowPoint(_ x: CGFloat, _ y: CGFloat) -> NSPoint { root.convert(NSPoint(x: x, y: y), to: nil) }
        XCTAssertTrue(root.isFlipped)
        XCTAssertFalse(tv.ownsPointer(atWindowPoint: windowPoint(60, 20)), "under the button")
        XCTAssertTrue(tv.ownsPointer(atWindowPoint: windowPoint(400, 215)), "under SwiftUI that takes no clicks")
        XCTAssertTrue(tv.ownsPointer(atWindowPoint: windowPoint(600, 100)), "over the page")
    }

    /// The hand over what a click acts on; the I-beam everywhere else on the text.
    func testPointingHandOnlyWhereAClickActs() throws {
        let e = RegressionEditor("Some text with [a link](https://example.com) here.\n\n- one\n- [ ] task\n")
        defer { e.close() }
        let ns = e.text as NSString
        let ring = try XCTUnwrap(e.tv.foldedBulletRingRect(ns.range(of: "- one").location))
        XCTAssertTrue(e.tv.wantsPointingHand(at: NSPoint(x: ring.ink.midX, y: ring.ink.midY), modifiers: []), "a bullet")
        let box = try XCTUnwrap(e.tv.foldedBulletRingRect(ns.range(of: "- [ ] task").location))
        XCTAssertTrue(e.tv.wantsPointingHand(at: NSPoint(x: box.rect.midX, y: box.rect.midY), modifiers: []), "a checkbox")
        let word = e.tv.firstLineRect(for: ns.range(of: "Some"))
        XCTAssertFalse(e.tv.wantsPointingHand(at: NSPoint(x: word.midX, y: word.midY), modifiers: []), "plain text")
        XCTAssertFalse(e.tv.wantsPointingHand(at: NSPoint(x: word.midX, y: word.midY), modifiers: .command), "plain text with ⌘")
        let link = e.tv.firstLineRect(for: ns.range(of: "a link"))
        XCTAssertFalse(e.tv.wantsPointingHand(at: NSPoint(x: link.midX, y: link.midY), modifiers: []), "a link is text to edit")
        XCTAssertTrue(e.tv.wantsPointingHand(at: NSPoint(x: link.midX, y: link.midY), modifiers: .command), "⌘ over a link follows it")
    }

    /// The text sets the pointer only where nothing is drawn over it: in the real editor pane
    /// that's the text itself, not the heading rail, a view laid over the page or the fold chevron.
    func testTextSetsThePointerOnlyWhereNothingCoversIt() throws {
        let controller = EditorController()
        let settings = AppSettings.shared
        let text = "# Heading\n\nSome plain text to point at.\n\n## Second\n\n- one\n- two\n" + String(repeating: "More text.\n\n", count: 40)
        let view = EditorPane(text: .constant(text), controller: controller, fileURL: nil, showOutline: .constant(false))
            .environmentObject(settings)
            .frame(width: 900, height: 700)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        spin(0.4)
        let tv = try XCTUnwrap(controller.textView)
        let ns = tv.string as NSString
        let plain = tv.firstLineRect(for: ns.range(of: "plain text"))
        let inWindow = tv.convert(NSPoint(x: plain.midX, y: plain.midY), to: nil)
        XCTAssertTrue(tv.ownsPointer(atWindowPoint: inWindow), "over plain text the text sets the I-beam")

        // A view laid over the text (as the format bar and popovers are) sets its own pointer.
        let root = window.contentView!
        let at = root.convert(inWindow, from: nil)
        let cover = NSView(frame: NSRect(x: at.x - 20, y: at.y - 10, width: 40, height: 20))
        root.addSubview(cover)
        XCTAssertFalse(tv.ownsPointer(atWindowPoint: inWindow), "under a view drawn over the text")
        cover.removeFromSuperview()
        XCTAssertTrue(tv.ownsPointer(atWindowPoint: inWindow))

        // The fold chevron beside a heading shows the hand of its own.
        let second = ns.range(of: "## Second").location
        tv.setFoldHover(second)
        let chevron = tv.outlining.chevron
        XCTAssertFalse(tv.ownsPointer(atWindowPoint: tv.convert(NSPoint(x: chevron.frame.midX, y: chevron.frame.midY), to: nil)), "over the chevron")
        tv.setFoldHover(nil)

        // The window's toolbar keeps the arrow, even with the page scrolled up under it.
        window.toolbar = NSToolbar(identifier: "BugReportTests")
        window.toolbarStyle = .unified
        spin(0.3)
        let below = window.contentLayoutRect
        let band = NSPoint(x: below.midX, y: (below.maxY + window.frame.height) / 2)
        let scrollView = try XCTUnwrap(tv.enclosingScrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        spin(0.1)
        XCTAssertTrue(tv.visibleRect.contains(tv.convert(band, from: nil)), "the page runs under the toolbar")
        XCTAssertFalse(tv.ownsPointer(atWindowPoint: band), "over the toolbar")
        let mid = NSPoint(x: below.midX, y: below.midY)
        if root.hitTest(root.superview!.convert(mid, from: nil)) === tv {
            XCTAssertTrue(tv.ownsPointer(atWindowPoint: mid), "below the toolbar the text still sets it")
        }
    }
}

// MARK: - Table fuzzing with real events

/// Registers undo like any undo manager, but notes (instead of crashing on) a registration made
/// outside any group: something registering undo after the event that caused it.
final class LoggingUndoManager: UndoManager {
    var stray: [String] = []
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        if groupingLevel == 0 {
            stray.append(Thread.callStackSymbols.prefix(14).joined(separator: "\n"))
            beginUndoGrouping(); super.registerUndo(withTarget: target, selector: selector, object: anObject); endUndoGrouping()
            return
        }
        super.registerUndo(withTarget: target, selector: selector, object: anObject)
    }
}

@MainActor
final class FuzzEditor {
    let window: NSWindow
    let controller = EditorController()
    let undo = LoggingUndoManager()
    var tv: TypeTextView { controller.textView! }
    var text: String { tv.string }
    var sel: NSRange { tv.selectedRange() }

    init(_ markdown: String) {
        var config = EditorConfig(
            fontChoice: .sans, customFontFamily: "Charter", fontSize: 16, lineHeight: 1.5, paragraphSpacing: true,
            textWidth: .medium, direction: .natural, caretColor: .accent, hideCaret: false, selectionColor: .system,
            selectionCustomHex: "#FF9F0A59", focusMode: false, focusOpacity: 0.25, typewriterScrolling: false,
            smartQuotes: false, smartDashes: false, smartEllipses: false, smartArrows: false, autoCapitalize: false,
            continueLists: true, typingSounds: false, commentTint: .green, smoothTyping: false)
        config.bodyWeight = .regular
        undo.groupsByEvent = false
        let view = EditorTextView(text: .constant(markdown), config: config, controller: controller, baseURL: nil, undoManager: undo)
            .frame(width: 800, height: 900)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        spin()
        window.makeFirstResponder(tv)
        spin(0.05)
    }

    func spin(_ seconds: TimeInterval = 0.12) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}

@MainActor
struct TableFuzz {
    let e: FuzzEditor
    var rng: UInt64

    mutating func next(_ n: Int) -> Int {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Int((rng >> 33) % UInt64(n))
    }

    /// One random action: a click over or around the table, a key, or Undo. Returns its name.
    mutating func step() -> String {
        switch next(19) {
        case 0, 1:
            guard let t = MarkdownStyler.scanBlocks(e.text as NSString).tables.first else { return "noop" }
            let rows = e.tv.tableRowRects(t).map(\.rect)
            guard let first = rows.first, let last = rows.last else { return "noop" }
            let x = first.minX - 20 + CGFloat(next(Int(first.width + 60)))
            let y = first.minY - 12 + CGFloat(next(Int(last.maxY - first.minY + 24)))
            click(NSPoint(x: x, y: y))
            return "click(\(Int(x)),\(Int(y)))"
        case 2: key(7, "x"); return "type x"
        case 3: key(36, "\r"); return "return"
        case 4, 5: key(51, "\u{7f}"); return "backspace"
        case 6: key(117, "\u{F728}", [.function]); return "fwd-delete"
        case 7: key(48, "\t"); return "tab"
        case 8: key(48, "\u{19}", [.shift]); return "shift-tab"
        case 9: key(123, "\u{F702}", [.function, .numericPad]); return "left"
        case 10: key(124, "\u{F703}", [.function, .numericPad]); return "right"
        case 11: key(126, "\u{F700}", [.function, .numericPad]); return "up"
        case 12: key(125, "\u{F701}", [.function, .numericPad]); return "down"
        case 14: key(123, "\u{F702}", [.function, .numericPad, .shift]); return "shift-left"
        case 15: key(124, "\u{F703}", [.function, .numericPad, .shift]); return "shift-right"
        case 16: key(42, "|", [.shift]); return "type |"
        case 17: key(49, " "); return "type space"
        default:
            if e.undo.canUndo { e.undo.undo() }
            return "undo"
        }
    }

    func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) {
        let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: e.window.windowNumber, context: nil, characters: chars,
                                  charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        e.undo.beginUndoGrouping()
        NSApp.sendEvent(ev)
        e.undo.endUndoGrouping()
    }

    func click(_ p: NSPoint) {
        let w = e.tv.convert(p, to: nil)
        let t = ProcessInfo.processInfo.systemUptime
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: w, modifierFlags: [], timestamp: t + 0.01, windowNumber: e.window.windowNumber,
                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: w, modifierFlags: [], timestamp: t, windowNumber: e.window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        NSApp.postEvent(up, atStart: false)
        e.tv.mouseDown(with: down)
    }

    /// Lines starting with "|" outside any table: Markdown exposed.
    static func exposedPipeLines(_ text: String) -> [String] {
        let ns = text as NSString
        let tables = MarkdownStyler.scanBlocks(ns).tables
        var out: [String] = []
        var loc = 0
        while loc < ns.length {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            let s = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("|"), !tables.contains(where: { NSLocationInRange(line.location, $0) }) { out.append(s) }
            loc = NSMaxRange(line)
        }
        return out
    }

    static func look(_ s: NSAttributedString) -> [String] {
        let ns = s.string as NSString
        return (0..<ns.length).map { i in
            let hidden = s.attribute(.typeHidden, at: i, effectiveRange: nil) != nil
            var run = NSRange()
            let table = s.attribute(.typeTable, at: i, longestEffectiveRange: &run, in: NSRange(location: 0, length: ns.length)) != nil ? NSStringFromRange(run) : "-"
            let atomic = s.attribute(.typeAtomic, at: i, effectiveRange: nil) != nil
            return "\(hidden ? "H" : "")\(atomic ? "A" : "")\(table)"
        }
    }

    func freshLook() -> [String] {
        let styler = MarkdownStyler(config: e.tv.config!)
        let storage = NSTextStorage(string: e.text)
        styler.style(storage, range: nil, blocks: MarkdownStyler.scanBlocks(storage.string as NSString))
        return Self.look(storage)
    }
}


// MARK: - Tags

@MainActor
final class PageTagTests: XCTestCase {
    private var dirs: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        for s in suites { UserDefaults().removePersistentDomain(forName: s) }
        dirs = []; suites = []
    }

    /// Tags kept in a defaults suite of their own, never the app's.
    private func freshTags() -> (PageTags, UserDefaults) {
        let name = "type-tests-\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        return (PageTags(defaults: defaults), defaults)
    }

    private func makeLibrary(_ pages: [String], notebooks: [String] = ["Notes"]) throws -> (LibraryStore, URL, PageTags) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID().uuidString)", isDirectory: true)
        let bin = root.appendingPathComponent(".bin", isDirectory: true)
        dirs.append(root)
        for nb in notebooks { try FileManager.default.createDirectory(at: root.appendingPathComponent(nb), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let notebook = root.appendingPathComponent(notebooks[0]).standardizedFileURL
        for name in pages { try "# \(name)\n".write(to: notebook.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8) }
        let store = LibraryStore(rootURL: root, watch: false)
        store.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let (tags, _) = freshTags()
        store.tags = tags
        store.refresh()
        return (store, notebook, tags)
    }

    func testAPageCanHaveSeveralTagsKeptInFindersOrder() {
        let (tags, defaults) = freshTags()
        let page = URL(fileURLWithPath: "/lib/Notes/A.md")
        XCTAssertEqual(tags.tags(for: page), [])
        tags.toggle(.blue, for: page)
        tags.toggle(.red, for: page)
        XCTAssertEqual(tags.tags(for: page), [.red, .blue])
        XCTAssertTrue(tags.has(.red, URL(fileURLWithPath: "/lib/Notes/../Notes/A.md")), "keyed by the standardized path")
        tags.toggle(.red, for: page)
        XCTAssertEqual(tags.tags(for: page), [.blue], "a second click takes it off")
        XCTAssertEqual(PageTags(defaults: defaults).tags(for: page), [.blue], "kept in Type's settings")
        tags.set([], for: page)
        XCTAssertNil(defaults.dictionary(forKey: PageTags.key)?[page.path], "an untagged page leaves nothing behind")
    }

    func testTagsInUseAndTheFilter() {
        let (tags, _) = freshTags()
        let a = URL(fileURLWithPath: "/lib/Notes/A.md"), b = URL(fileURLWithPath: "/lib/Notes/B.md"), c = URL(fileURLWithPath: "/lib/Notes/C.md")
        let other = URL(fileURLWithPath: "/lib/Other/D.md")
        tags.set([.green, .red], for: a)
        tags.set([.green], for: b)
        tags.set([.purple], for: other)
        XCTAssertEqual(tags.inUse(among: [a, b, c]), [.red, .green], "only this notebook's, in Finder's order")
        let pages = [a, b, c].map { PageInfo(url: $0, modified: .now, heading: nil) }
        XCTAssertEqual(LibrarySidebar.filter(pages, by: .green, tags: tags).map(\.url), [a, b])
        XCTAssertEqual(LibrarySidebar.filter(pages, by: .red, tags: tags).map(\.url), [a])
        XCTAssertEqual(LibrarySidebar.filter(pages, by: nil, tags: tags).map(\.url), [a, b, c])
    }

    /// Tags follow a page renamed, moved or duplicated, and a notebook renamed.
    func testTagsFollowThePage() throws {
        let (store, notebook, tags) = try makeLibrary(["Alpha", "Beta"], notebooks: ["Notes", "Work"])
        let alpha = notebook.appendingPathComponent("Alpha.md").standardizedFileURL
        tags.set([.red, .blue], for: alpha)
        let renamed = try store.renamePage(alpha, to: "Renamed")
        XCTAssertEqual(tags.tags(for: renamed), [.red, .blue])
        XCTAssertEqual(tags.tags(for: alpha), [], "nothing left at the old path")
        let copy = try store.duplicatePage(renamed)
        XCTAssertEqual(tags.tags(for: copy), [.red, .blue], "a copy has the same tags, as in Finder")
        let work = notebook.deletingLastPathComponent().appendingPathComponent("Work").standardizedFileURL
        let moved = try store.movePage(renamed, to: work)
        XCTAssertEqual(tags.tags(for: moved), [.red, .blue])
        let newWork = try store.renameNotebook(work, to: "Projects")
        XCTAssertEqual(tags.tags(for: newWork.appendingPathComponent(moved.lastPathComponent)), [.red, .blue], "a renamed notebook's pages keep theirs")
    }

    /// Trashing a page takes its tags with it, Undo brings them back, and a new page with the
    /// same name starts untagged.
    /// Picking a colour in the page menu's palette toggles that tag; the page keeps the others.
    func testThePalettePicksToggleTags() {
        let (tags, _) = freshTags()
        let page = URL(fileURLWithPath: "/tmp/TagTests/Notes/Page.md")
        let palette = PageTagPalette(url: page, tags: tags)
        XCTAssertNil(palette.choice.wrappedValue)
        palette.choice.wrappedValue = .red
        palette.choice.wrappedValue = .blue
        XCTAssertEqual(tags.tags(for: page), [.red, .blue])
        XCTAssertNil(palette.choice.wrappedValue, "nothing reads as picked, so the next pick is a change too")
        palette.choice.wrappedValue = .red
        XCTAssertEqual(tags.tags(for: page), [.blue])
    }

    /// Tags never come back from something gone before: a path reused in the Trash, a page made
    /// where a tagged one was deleted outside Type, a copy landing on such a path.
    func testAPathReusedStartsUntagged() {
        let (tags, _) = freshTags()
        let page = URL(fileURLWithPath: "/tmp/TagTests/Notes/Ideas.md")
        let trashed = URL(fileURLWithPath: "/tmp/TagTests/.Trash/Ideas.md")
        tags.set([.red], for: page)
        tags.move(from: page, to: trashed)  // trashed; then the Trash is emptied
        tags.move(from: page, to: trashed)  // an untagged page of the same name trashed later
        XCTAssertEqual(tags.tags(for: trashed), [], "the old page's tags are gone from the Trash path")
        tags.move(from: trashed, to: page)  // and Undo brings it back untagged
        XCTAssertEqual(tags.tags(for: page), [])

        let other = URL(fileURLWithPath: "/tmp/TagTests/Notes/Other.md")
        tags.set([.green], for: other)
        tags.copy(from: page, to: other)  // an untagged copy where a tagged page once was
        XCTAssertEqual(tags.tags(for: other), [])

        let notebook = URL(fileURLWithPath: "/tmp/TagTests/Old")
        tags.set([.blue], for: notebook.appendingPathComponent("A.md"))
        tags.forget(notebook)
        XCTAssertEqual(tags.inUse(among: [notebook.appendingPathComponent("A.md")]), [])
    }

    func testTagsGoToTheTrashAndComeBack() throws {
        let (store, notebook, tags) = try makeLibrary(["Alpha", "Beta"])
        let state = LibraryWindowState(library: store)
        let undo = UndoManager()
        let beta = notebook.appendingPathComponent("Beta.md").standardizedFileURL
        tags.set([.yellow], for: beta)
        state.notebook = notebook
        state.pageOrder = [notebook.appendingPathComponent("Alpha.md").standardizedFileURL, beta]
        state.page = beta
        state.trashSelectedPage(undoManager: undo)
        XCTAssertEqual(tags.tags(for: beta), [])
        let fresh = try store.createPage(in: notebook, title: "Beta", text: "# Beta\n")
        XCTAssertEqual(fresh, beta)
        XCTAssertEqual(tags.tags(for: fresh), [], "a new page at the same path starts untagged")
        try FileManager.default.removeItem(at: fresh)
        store.refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        undo.undo()
        XCTAssertEqual(tags.tags(for: beta), [.yellow], "Undo brings the page back with its tags")
    }
}
