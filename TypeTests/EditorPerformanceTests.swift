import XCTest
import SwiftUI
@testable import TypeApp

@MainActor
final class EditorPerformanceTests: XCTestCase {
    func testIncrementalBlocksMatchFullScan() {
        var seed: UInt64 = 42
        func random(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % count
        }
        let tokens = ["", "", "a", "word", " ", "\n", "## Heading\n", "- item\n", "  - nested\n",
                      "~~~\n", "```\n", "> quote\n", "| h |\n| --- |\n| x |\n",
                      "<!-- board -->\n- Todo\n  - Card\n", "<!--", "-->", "|", "#", "é"]
        var text: NSString = ""
        var map = BlockMap(text)
        var ranges = MarkdownStyler.scanBlocks(text)
        var hits = 0
        for step in 0..<1200 {
            let start = random(text.length + 1)
            let removed = min(random(10), text.length - start)
            let token = tokens[random(tokens.count)]
            let next = text.replacingCharacters(in: NSRange(location: start, length: removed), with: token) as NSString
            let range = NSRange(location: start, length: token.utf16.count)
            let delta = range.length - removed
            let full = BlockMap(next)
            let scanned = MarkdownStyler.scanBlocks(next)
            if let edit = BlockRanges.LocalEdit(from: text, to: next, range: range, delta: delta) {
                ranges = ranges.updating(edit)
            } else {
                ranges = MarkdownStyler.scanBlocks(next)
            }
            if let updated = map.updating(to: next, range: range, delta: delta) {
                hits += 1
                map = updated
            } else {
                map = BlockMap(next)
            }
            XCTAssertEqual(ranges, scanned, "Edit \(step)")
            XCTAssertEqual(map.lines, full.lines)
            XCTAssertEqual(map.sections, full.sections)
            XCTAssertEqual(map.items, full.items)
            XCTAssertEqual(map.blocks, full.blocks)
            text = next
        }
        XCTAssertGreaterThan(hits, 0)
    }

    private var windows: [NSWindow] = []
    private var notebook: URL?
    private var savedAutoCapitalize = true
    private var savedSmartQuotes = true
    private var savedSmartDashes = true
    private var savedSmartEllipses = true
    private var savedSmartArrows = true
    private var savedTypingSounds = false

    override func setUp() {
        super.setUp()
        let s = AppSettings.shared
        savedAutoCapitalize = s.autoCapitalize
        savedSmartQuotes = s.smartQuotes
        savedSmartDashes = s.smartDashes
        savedSmartEllipses = s.smartEllipses
        savedSmartArrows = s.smartArrows
        savedTypingSounds = s.typingSounds
        s.autoCapitalize = false
        s.smartQuotes = false
        s.smartDashes = false
        s.smartEllipses = false
        s.smartArrows = false
        s.typingSounds = false
    }

    override func tearDown() {
        for window in windows { window.contentView = nil; window.close() }
        windows.removeAll()
        if let notebook { try? FileManager.default.removeItem(at: notebook) }
        let s = AppSettings.shared
        s.autoCapitalize = savedAutoCapitalize
        s.smartQuotes = savedSmartQuotes
        s.smartDashes = savedSmartDashes
        s.smartEllipses = savedSmartEllipses
        s.smartArrows = savedSmartArrows
        s.typingSounds = savedTypingSounds
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func contents(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func openWindow() throws -> (LibraryWindowState, EditorController) {
        let state = LibraryWindowState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        windows.append(window)
        window.contentView = NSHostingView(rootView: LibraryWindow(state: state).environmentObject(AppSettings.shared))
        window.layoutIfNeeded()
        spin(0.4)
        return (state, try XCTUnwrap(state.editor))
    }

    private func sharedNotebook() throws -> URL {
        let lib = LibraryStore.shared
        guard AppSettings.isTestHost, lib.rootURL.lastPathComponent == "TypeTestHostLibrary" else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let folder = try lib.createNotebook(named: "Editor tests \(UUID().uuidString)")
        notebook = folder
        return folder
    }

    private func type(_ s: String, _ tv: TypeTextView) {
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        for ch in s { tv.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }
    private func writeOutside(_ text: String, _ url: URL, _ lib: LibraryStore) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        lib.externalChange([url.path])
        spin(0.5)
    }

    func testAnOutsideEditReachesTheOpenEditorAndIsNeverOverwritten() throws {
        let lib = LibraryStore.shared, nb = try sharedNotebook()
        let a = try lib.createPage(in: nb, title: "One", text: "# One\n\nfirst\n")
        _ = try lib.createPage(in: nb, title: "Two", text: "# Two\n\nsecond\n")
        let (state, controller) = try openWindow()
        state.notebook = nb
        state.page = a
        spin(0.5)
        let tv = try XCTUnwrap(controller.textView)
        XCTAssertEqual(tv.string, "# One\n\nfirst\n")
        let page = lib.page(for: a)
        let revision = page.revision
        type("typed here", tv)
        spin(0.9)
        XCTAssertEqual(page.revision, revision)
        XCTAssertEqual(try contents(a), "# One\n\nfirst\ntyped here", "autosaved")
        try writeOutside("# One\n\nfrom another Mac\n", a, lib)
        XCTAssertEqual(tv.string, "# One\n\nfrom another Mac\n")
        type("x", tv)
        lib.saveAll()
        XCTAssertEqual(try contents(a), "# One\n\nfrom another Mac\nx", "the outside edit survives the next key")
        // An edit from outside while typing is unsaved: kept as a conflict copy.
        type("y", tv)
        try "# One\n\nanother\n".write(to: a, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(9)], ofItemAtPath: a.path)
        lib.saveAll()
        let files = try FileManager.default.contentsOfDirectory(atPath: nb.path).filter { $0.contains("conflict") }
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try contents(XCTUnwrap(page.conflict?.copy)), "# One\n\nanother\n")
        XCTAssertEqual(try contents(a), "# One\n\nfrom another Mac\nxy")
    }

    func testTwoWindowsOnOnePageStayInStepAndAfterARename() throws {
        let lib = LibraryStore.shared, nb = try sharedNotebook()
        let a = try lib.createPage(in: nb, title: "One", text: "# One\n\nfirst\n")
        _ = try lib.createPage(in: nb, title: "Two", text: "# Two\n\nsecond\n")
        let (s1, c1) = try openWindow()
        s1.notebook = nb
        s1.page = a
        spin(0.4)
        let (s2, c2) = try openWindow()
        s2.notebook = nb
        s2.page = a
        spin(0.4)
        let t1 = try XCTUnwrap(c1.textView), t2 = try XCTUnwrap(c2.textView)
        XCTAssertFalse(t1 === t2)
        type("in window one. ", t1)
        spin(0.3)
        XCTAssertEqual(t2.string, t1.string, "the other window follows")
        type("in window two. ", t2)
        spin(0.3)
        XCTAssertEqual(t1.string, t2.string)
        // Window one renames the page.
        s1.rename(a, to: "Renamed", isNotebook: false)
        spin(0.5)
        XCTAssertTrue(s1.model === s2.model)
        XCTAssertTrue(t2.string.hasPrefix("# Renamed\n"))
        type("AFTER RENAME FROM ONE. ", t1)
        spin(0.3)
        let inStep = t1.string == t2.string
        type("FROM TWO. ", t2)
        spin(0.3)
        lib.saveAll()
        let file = try contents(XCTUnwrap(s1.page))
        XCTAssertTrue(inStep)
        XCTAssertTrue(file.contains("AFTER RENAME FROM ONE"))
        XCTAssertTrue(file.contains("FROM TWO"))
        XCTAssertEqual(t1.string, t2.string)
    }

    func testQuittingOrSwitchingMidWordKeepsEveryLetter() throws {
        let lib = LibraryStore.shared, nb = try sharedNotebook()
        let a = try lib.createPage(in: nb, title: "One", text: "# One\n\n"), b = try lib.createPage(in: nb, title: "Two", text: "# Two\n\n")
        let (state, controller) = try openWindow()
        state.notebook = nb
        state.page = a
        spin(0.4)
        let tv = try XCTUnwrap(controller.textView)
        type("quit", tv)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
        XCTAssertEqual(try contents(a), "# One\n\nquit")
        type("switch", tv)
        state.page = b
        spin(0.4)
        XCTAssertEqual(try contents(a), "# One\n\nquitswitch")
        XCTAssertEqual(tv.string, "# Two\n\n")
        type("2", tv)
        state.page = a
        spin(0.4)
        XCTAssertEqual(tv.string, "# One\n\nquitswitch")
        XCTAssertEqual(try contents(b), "# Two\n\n2")
        let page = lib.page(for: a)
        let revision = page.revision
        page.undoManager.undo()
        spin(0.3)
        lib.saveAll()
        XCTAssertGreaterThan(page.revision, revision)
        XCTAssertEqual(tv.string, try contents(a))
    }

    func testReturnInsideHeadingStylesSuffixAsBody() throws {
        let editor = RegressionEditor("## Hello world")
        defer { editor.close() }
        editor.caret("## Hello ".utf16.count)
        editor.type("\n")
        XCTAssertEqual(editor.text, "## Hello \nworld")
        let storage = try XCTUnwrap(editor.tv.textStorage)
        let start = (editor.text as NSString).range(of: "world").location
        let font = try XCTUnwrap(storage.attribute(.font, at: start, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, 16)
    }

    func testCopyDecodedImageToPrivatePasteboard() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = NSImage(size: NSSize(width: 100, height: 50), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        try XCTUnwrap(ImageStore.pngData(image)).write(to: url)
        let decoded = expectation(description: "Display bitmap ready")
        ImageCache.shared.decode(at: url) { _ in decoded.fulfill() }
        wait(for: [decoded], timeout: 5)
        XCTAssertNotNil(ImageCache.shared.decodedImage(at: url))
        let tv = TypeTextView(usingTextLayoutManager: false)
        tv.documentBaseURL = url.deletingLastPathComponent()
        let view = ImageBlockView(frame: .zero)
        view.textView = tv
        let spec = ImageSpec(alt: "", path: url.lastPathComponent, width: nil, displaySize: image.size)
        XCTAssertEqual(tv.resolveImageURL(spec.path), url)
        view.configure(image: try XCTUnwrap(tv.image(for: spec.path)), spec: spec, range: NSRange())
        let board = NSPasteboard(name: .init("TypeTests.\(UUID())"))
        defer { board.releaseGlobally() }
        view.copyImage(to: board)
        let copy = try XCTUnwrap(NSImage(pasteboard: board))
        XCTAssertEqual(copy.size.width / copy.size.height, 2, accuracy: 0.01)
    }

    func testCaretOutsideBoardDoesNotInvalidateBoard() throws {
        let editor = BoardKeys("Before\n\n<!-- board -->\n- Todo\n  - Card\n\nAfter\n")
        defer { editor.close() }
        let board = try XCTUnwrap(editor.tv.boardViews.first)
        var invalidations = 0
        let subscription = board.controller.objectWillChange.sink { invalidations += 1 }
        defer { subscription.cancel() }
        for i in 0..<40 {
            editor.tv.setSelectedRange(NSRange(location: i % 6, length: 0))
        }
        XCTAssertEqual(invalidations, 0)
        editor.tv.setSelectedRange(board.sourceRange)
        XCTAssertTrue(board.controller.isSelected)
        XCTAssertGreaterThan(invalidations, 0)
    }
}
