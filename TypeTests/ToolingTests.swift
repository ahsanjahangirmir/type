import XCTest
import SwiftUI
@testable import TypeApp

/// Library search, the hairline scroll rail, the outline card's room, and the floating format bar.
@MainActor
final class ToolingTests: XCTestCase {
    private var dirs: [URL] = []

    override func tearDown() {
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        dirs = []
        super.tearDown()
    }

    private func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("tooling-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        dirs.append(u)
        return u
    }

    private func doc(_ name: String, notebook: String = "A", title: String? = nil, _ markdown: String, age: TimeInterval = 0) -> LibrarySearch.Document {
        LibrarySearch.Document(url: URL(fileURLWithPath: "/lib/\(notebook)/\(name).md"), notebook: URL(fileURLWithPath: "/lib/\(notebook)"),
                               title: title ?? name, text: LibrarySearch.plainText(markdown), modified: Date(timeIntervalSince1970: 1_000_000 - age))
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 3) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    // MARK: Search terms and plain text

    func testTermsKeepQuotedPhrasesAndDropRepeats() {
        XCTAssertEqual(LibrarySearch.terms("  hello \"brave new\" Hello world "), ["hello", "brave new", "world"])
        XCTAssertEqual(LibrarySearch.terms("“curly quotes” café CAFE"), ["curly quotes", "café"])
        XCTAssertEqual(LibrarySearch.terms("   "), [])
        XCTAssertEqual(LibrarySearch.terms("\"\""), [])
    }

    func testPlainTextReadsLikeThePage() {
        let md = """
        # Shopping

        - [ ] **Buy** [milk](https://example.com/milk) and `eggs`
        > A _quoted_ ~~old~~ ==note==
        1. First \\*not italic\\*

        ---
        | Item | Cost |
        | --- | ---: |
        | Tea | 3 |
        ```swift
        let x = 1
        ```
        """
        let plain = LibrarySearch.plainText(md)
        XCTAssertTrue(plain.hasPrefix("Shopping\n"), plain)
        XCTAssertTrue(plain.contains("Buy milk and eggs\n"), plain)
        XCTAssertTrue(plain.contains("A quoted old note\n"), plain)
        XCTAssertTrue(plain.contains("First *not italic*"), plain)
        XCTAssertTrue(plain.contains("let x = 1"), plain)
        XCTAssertFalse(plain.contains("example.com"), plain)
        XCTAssertFalse(plain.contains("```"), plain)
        XCTAssertFalse(plain.contains("---"), plain)
        // Table rows keep their own lines.
        XCTAssertTrue(plain.components(separatedBy: "\n").contains { $0.contains("Tea") && !$0.contains("Item") }, plain)
    }

    // MARK: Matching and ranking

    func testEveryWordMustMatchIgnoringCaseAndAccents() {
        let docs = [
            doc("one", "# One\n\nA brave little Café."),
            doc("two", "# Two\n\nOnly brave here."),
            doc("three", "# Three\n\nNothing of note."),
        ]
        XCTAssertEqual(LibrarySearch.search("BRAVE cafe", in: docs, notebookOrder: []).map(\.title), ["one"])
        XCTAssertEqual(Set(LibrarySearch.search("brave", in: docs, notebookOrder: []).map(\.title)), ["one", "two"])
        XCTAssertEqual(LibrarySearch.search("\"little café\"", in: docs, notebookOrder: []).map(\.title), ["one"])
        XCTAssertEqual(LibrarySearch.search("\"brave café\"", in: docs, notebookOrder: []), [])
        XCTAssertEqual(LibrarySearch.search("  ", in: docs, notebookOrder: []), [])
        // Link targets are not part of the page as read.
        XCTAssertEqual(LibrarySearch.search("example", in: [doc("link", "See [the site](https://example.com).")], notebookOrder: []), [])
    }

    func testTitleWordsCanComeFromTitleOrText() {
        let docs = [doc("Garden plans", "# Garden plans\n\nTomatoes and basil.")]
        let hits = LibrarySearch.search("garden basil", in: docs, notebookOrder: [])
        XCTAssertEqual(hits.count, 1)
        XCTAssertFalse(hits[0].inTitle)
        XCTAssertEqual(hits[0].titleMatches.map { (hits[0].title as NSString).substring(with: $0) }, ["Garden"])
    }

    func testResultsAreGroupedByNotebookThenTitleThenNewest() {
        let a = URL(fileURLWithPath: "/lib/A"), b = URL(fileURLWithPath: "/lib/B")
        let docs = [
            doc("old", notebook: "A", "# Old\n\nA tea party.", age: 500),
            doc("new", notebook: "A", "# New\n\nAnother tea.", age: 10),
            doc("Tea notes", notebook: "A", "# Tea notes\n\nLeaves.", age: 900),
            doc("other", notebook: "B", "# Other\n\nTea too.", age: 0),
        ]
        XCTAssertEqual(LibrarySearch.search("tea", in: docs, notebookOrder: [b, a]).map(\.title), ["other", "Tea notes", "new", "old"])
        XCTAssertEqual(LibrarySearch.search("tea", in: docs, notebookOrder: [a, b]).map(\.title), ["Tea notes", "new", "old", "other"])
    }

    func testSnippetPrefersTheBodyAndMarksMatches() {
        let hit = LibrarySearch.search("plans", in: [doc("Plans", "# Plans\n\nIntro line.\nThe plans for spring.\n")], notebookOrder: [])[0]
        XCTAssertEqual(hit.snippet, "The plans for spring.")
        XCTAssertEqual(hit.snippetMatches.map { (hit.snippet as NSString).substring(with: $0) }, ["plans"])
        XCTAssertEqual(hit.count, 2)

        // A title-only match shows the start of the body.
        let titleOnly = LibrarySearch.search("recipes", in: [doc("Recipes", "# Recipes\n\n\nSoup first.\n")], notebookOrder: [])[0]
        XCTAssertEqual(titleOnly.snippet, "Soup first.")
        XCTAssertTrue(titleOnly.snippetMatches.isEmpty)
    }

    func testLongLinesAreTrimmedAroundTheMatch() {
        let filler = Array(repeating: "lorem ipsum dolor", count: 20).joined(separator: " ")
        let hit = LibrarySearch.search("needle", in: [doc("Long", "# Long\n\n\(filler) needle \(filler)\n")], notebookOrder: [])[0]
        XCTAssertTrue(hit.snippet.hasPrefix("…"), hit.snippet)
        XCTAssertTrue(hit.snippet.hasSuffix("…"), hit.snippet)
        XCTAssertLessThanOrEqual(hit.snippet.count, 114)
        XCTAssertEqual(hit.snippetMatches.map { (hit.snippet as NSString).substring(with: $0) }, ["needle"])
    }

    // MARK: The search model reads the library without changing it

    func testSearchingReadsPagesWithoutChangingThem() throws {
        let root = tmp()
        let fm = FileManager.default
        var before: [URL: (Data, Date)] = [:]
        for (nb, page, text) in [("Work", "Plan", "# Plan\n\nShip the needle feature.\n"),
                                 ("Work", "Notes", "# Notes\n\nNothing here.\n"),
                                 ("Home", "Garden", "# Garden\n\nA needle in the haystack.\n")] {
            let dir = root.appendingPathComponent(nb, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(page).md")
            try Data(text.utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        }
        for url in try fm.subpathsOfDirectory(atPath: root.path).map({ root.appendingPathComponent($0) }) where url.pathExtension == "md" {
            before[url.standardizedFileURL] = (try Data(contentsOf: url), try fm.attributesOfItem(atPath: url.path)[.modificationDate] as! Date)
        }
        let store = LibraryStore(rootURL: root, watch: false)
        let model = LibrarySearchModel(library: store)
        model.query = "needle"
        spin { !model.isSearching && model.resultsQuery == "needle" }
        XCTAssertEqual(Set(model.results.map(\.title)), ["Plan", "Garden"])
        XCTAssertEqual(model.selection, model.results.first?.url)
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selection, model.results.last?.url)
        model.moveSelection(by: 5)
        XCTAssertEqual(model.selection, model.results.last?.url)

        model.clear()
        XCTAssertFalse(model.isActive)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNil(model.selection)

        for (url, (data, date)) in before {
            XCTAssertEqual(try Data(contentsOf: url), data, url.lastPathComponent)
            XCTAssertEqual(try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, date, url.lastPathComponent)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }.sorted(), ["Home", "Work"])
    }

    func testSearchSeesTheOpenPagesUnsavedText() throws {
        let root = tmp()
        let dir = root.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Draft.md")
        try Data("# Draft\n\nFirst words.\n".utf8).write(to: url)
        let store = LibraryStore(rootURL: root, watch: false)
        let page = store.page(for: url)
        page.text = "# Draft\n\nFirst words. Then a zebra.\n"
        let model = LibrarySearchModel(library: store)
        model.query = "zebra"
        spin { !model.isSearching && model.resultsQuery == "zebra" }
        XCTAssertEqual(model.results.map(\.title), ["Draft"])
        withExtendedLifetime(page) {}
    }

    // MARK: Search highlights on the page

    func testHighlightsTintMatchesWithoutTouchingTheText() {
        let e = LiveEditor("# Title\n\nThe **brave** dog. A Brave cat.\n")
        defer { e.close() }
        let undoable = e.tv.undoManager?.canUndo ?? false
        e.controller.setSearchHighlight("brave")
        let matches = e.tv.searchMatches
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.map { (e.text as NSString).substring(with: $0).lowercased() }, ["brave", "brave"])
        XCTAssertNotNil(e.tv.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: matches[0].location, effectiveRange: nil))
        XCTAssertEqual(e.text, "# Title\n\nThe **brave** dog. A Brave cat.\n")
        XCTAssertEqual(e.tv.undoManager?.canUndo ?? false, undoable)
        e.spin(0.05)
        XCTAssertEqual(e.controller.rail.matches.count, 2)

        // Edits keep the highlights on the words.
        e.caret(at: (e.text as NSString).length)
        e.type("brave")
        e.spin()
        XCTAssertEqual(e.tv.searchMatches.count, 3)

        e.controller.setSearchHighlight("")
        XCTAssertTrue(e.tv.searchMatches.isEmpty)
        XCTAssertNil(e.tv.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: matches[0].location, effectiveRange: nil))
        e.spin(0.05)
        XCTAssertTrue(e.controller.rail.matches.isEmpty)
    }

    func testOpeningAResultGoesToTheFirstMatch() {
        var long = "# Title\n\n"
        for i in 0..<120 { long += "Paragraph \(i) with ordinary words.\n\n" }
        long += "The hidden quokka lives here.\n"
        let e = LiveEditor(long)
        defer { e.close() }
        e.controller.setSearchHighlight("quokka")
        e.controller.revealSearchPending = true
        e.controller.documentLoaded()
        e.spin(0.6)
        let target = (e.text as NSString).range(of: "quokka")
        XCTAssertEqual(e.tv.selectedRange().location, target.location)
        XCTAssertFalse(e.controller.revealSearchPending)
        let visible = e.tv.visibleRect
        XCTAssertTrue(visible.intersects(e.tv.caretRect(at: target.location)), "match scrolled into view")
    }

    // MARK: Rail maths

    func testRailKnobIsProportionalAndRoundTrips() {
        let m = RailMetrics(content: 4000, visible: 1000, offset: 1500)
        XCTAssertTrue(m.scrollable)
        XCTAssertEqual(m.maxOffset, 3000)
        XCTAssertEqual(m.progress, 0.5, accuracy: 0.0001)
        let knob = m.knob(track: 800, minLength: 28)
        XCTAssertEqual(knob.length, 200, accuracy: 0.5)
        XCTAssertEqual(knob.y, 300, accuracy: 0.5)
        XCTAssertEqual(m.offset(forKnobY: knob.y, track: 800, minLength: 28), 1500, accuracy: 0.5)
        XCTAssertEqual(m.offset(forKnobY: -50, track: 800, minLength: 28), 0, accuracy: 0.001)
        XCTAssertEqual(m.offset(forKnobY: 10_000, track: 800, minLength: 28), 3000, accuracy: 0.001)
        XCTAssertEqual(m.trackY(forContentY: 2000, track: 800), 400, accuracy: 0.5)
        XCTAssertEqual(m.offset(centering: 0.5), 1500, accuracy: 0.5)
        XCTAssertEqual(m.offset(centering: 0), 0, accuracy: 0.001)

        // Long pages keep a knob you can grab.
        let long = RailMetrics(content: 400_000, visible: 800, offset: 0)
        XCTAssertEqual(long.knob(track: 700, minLength: 28).length, 28, accuracy: 0.001)
        let end = RailMetrics(content: 400_000, visible: 800, offset: long.maxOffset)
        let k = end.knob(track: 700, minLength: 28)
        XCTAssertEqual(k.y + k.length, 700, accuracy: 0.5)

        XCTAssertFalse(RailMetrics(content: 500, visible: 800, offset: 0).scrollable)
    }

    // MARK: Outline card

    func testTextMakesRoomForTheOutlineCardOnlyWhenItWouldBeCovered() {
        func rightEdge(_ width: CGFloat, _ textWidth: CGFloat?, reserve: CGFloat) -> CGFloat {
            let layout = TypeTextView.columnLayout(width: width - reserve, textWidth: textWidth)
            return layout.side + layout.column
        }
        // Wide window, medium column: the card sits in the margin.
        XCTAssertEqual(OutlineLayout.trailingReserve(width: 1600, textWidth: 700), 0)
        for (width, textWidth) in [(1000, 700), (1200, 880), (900, 560), (1400, nil), (800, 700)] as [(CGFloat, CGFloat?)] {
            let reserve = OutlineLayout.trailingReserve(width: width, textWidth: textWidth)
            XCTAssertGreaterThan(reserve, 0, "\(width) \(String(describing: textWidth))")
            XCTAssertLessThanOrEqual(rightEdge(width, textWidth, reserve: reserve), width - OutlineLayout.space + 0.5)
            // No more than needed.
            XCTAssertGreaterThan(rightEdge(width, textWidth, reserve: reserve - 2), width - OutlineLayout.space)
        }
        // A tiny window keeps a usable page.
        XCTAssertEqual(OutlineLayout.trailingReserve(width: 500, textWidth: 700), 180)
        XCTAssertEqual(OutlineLayout.trailingReserve(width: 0, textWidth: 700), 0)
    }

    // MARK: Format bar

    func testFormatBarShowsForASelectionWithWhatItHas() {
        let e = LiveEditor("# Title\n\nSome **bold** and plain words.\n")
        defer { e.close() }
        e.window.makeFirstResponder(e.tv)
        e.select("plain")
        e.controller.showFormatBar()
        let bar = try? XCTUnwrap(e.controller.formatBar)
        XCTAssertEqual(bar?.selection, (e.text as NSString).range(of: "plain"))
        XCTAssertEqual(bar?.active, [])
        XCTAssertEqual(bar?.heading, 0)
        XCTAssertLessThanOrEqual(bar?.top.minY ?? 0, bar?.bottom.minY ?? 0)

        e.select("bold")
        e.controller.showFormatBar()
        XCTAssertEqual(e.controller.formatBar?.active, [.bold])

        e.select("Title")
        e.controller.showFormatBar()
        XCTAssertEqual(e.controller.formatBar?.heading, 1)

        // A caret with nothing selected puts it away.
        e.caret(at: (e.text as NSString).length)
        e.spin(0.05)
        XCTAssertNil(e.controller.formatBar)
    }

    func testFormatBarHidesWhenTyping() {
        let e = LiveEditor("Hello brave world\n")
        defer { e.close() }
        e.window.makeFirstResponder(e.tv)
        e.select("brave")
        e.controller.showFormatBar()
        XCTAssertNotNil(e.controller.formatBar)
        e.type("x")
        e.spin(0.05)
        XCTAssertNil(e.controller.formatBar)
    }

    func testFormatBarActsOnTheSelectionItWasShownFor() {
        let e = LiveEditor("Hello brave world\n")
        defer { e.close() }
        e.window.makeFirstResponder(e.tv)
        e.select("brave")
        e.controller.showFormatBar()
        // The selection moved (say, focus went elsewhere and came back with the caret somewhere else).
        e.caret(at: 0)
        e.controller.formatBarAction { e.controller.bold() }
        XCTAssertEqual(e.text, "Hello **brave** world\n")
        e.tv.undoManager?.undo()
        XCTAssertEqual(e.text, "Hello brave world\n")
    }

    func testNoFormatBarWithoutASelectionOrWhileTheSlashMenuIsOpen() {
        let e = LiveEditor("Hello brave world\n")
        defer { e.close() }
        e.window.makeFirstResponder(e.tv)
        e.caret(at: 3)
        e.controller.showFormatBar()
        XCTAssertNil(e.controller.formatBar)
        e.select("brave")
        e.tv.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertNotNil(e.controller.slash)
        e.controller.showFormatBar()
        XCTAssertNil(e.controller.formatBar)
    }

    func testHeadingLevel() {
        let text = "# One\n## Two\n###### Six\n####### Seven\n#Tag\nPlain\n" as NSString
        func level(_ line: String) -> Int { EditorController.headingLevel(of: text, at: text.range(of: line).location) }
        XCTAssertEqual(level("# One"), 1)
        XCTAssertEqual(level("## Two"), 2)
        XCTAssertEqual(level("###### Six"), 6)
        XCTAssertEqual(level("####### Seven"), 0)
        XCTAssertEqual(level("#Tag"), 0)
        XCTAssertEqual(level("Plain"), 0)
        XCTAssertEqual(EditorController.headingLevel(of: "" as NSString, at: 0), 0)
    }
}

/// The heading dashes in the page's margin.
@MainActor
final class HeadingRailTests: XCTestCase {
    private func marks(_ levels: [Int]) -> [RailMark] {
        levels.enumerated().map { RailMark(id: $0.offset, y: CGFloat($0.offset) * 400, title: "H\($0.offset)", level: $0.element, location: $0.offset * 100) }
    }

    func testEveryHeadingGetsADashWhenThereIsRoom() {
        let (shown, pitch) = HeadingRail.layout(marks([1, 2, 2, 3, 2]), height: 300)
        XCTAssertEqual(shown.count, 5)
        XCTAssertEqual(pitch, 11)
    }

    func testCrowdedPagesDropTheDeepestLevelsFirst() {
        let levels = Array(repeating: [2, 3, 3, 3], count: 20).flatMap { $0 }   // 80 headings
        let (shown, pitch) = HeadingRail.layout(marks(levels), height: 200)
        XCTAssertEqual(Set(shown.map(\.level)), [2])
        XCTAssertEqual(shown.count, 20)
        XCTAssertGreaterThanOrEqual(pitch, 5)

        // Too many even at the top level: an even sample that keeps the first and last.
        let many = marks(Array(repeating: 1, count: 200))
        let (sampled, samplePitch) = HeadingRail.layout(many, height: 100)
        XCTAssertEqual(sampled.count, 20)
        XCTAssertEqual(sampled.first?.id, 0)
        XCTAssertEqual(sampled.last?.id, 199)
        XCTAssertEqual(samplePitch, 5)
    }

    func testDashesSwellAroundThePointerAndTaperOff() {
        let pitch: CGFloat = 10
        let center = HeadingRail.padding + pitch * 5.5   // on row 5
        let widths = (0..<11).map { HeadingRail.width(row: $0, focus: center, pitch: pitch) }
        XCTAssertEqual(widths[5], HeadingRail.maxWidth, accuracy: 0.01)
        XCTAssertEqual(widths[4], widths[6], accuracy: 0.01)
        XCTAssertGreaterThan(widths[5], widths[6])
        XCTAssertGreaterThan(widths[6], widths[7])
        XCTAssertGreaterThan(widths[7], widths[8])
        XCTAssertEqual(widths[0], HeadingRail.restWidth, accuracy: 0.01)
        XCTAssertEqual(widths[10], HeadingRail.restWidth, accuracy: 0.01)
        XCTAssertEqual(HeadingRail.width(row: 3, focus: nil, pitch: pitch), HeadingRail.restWidth)
    }

    func testPointerRowIsClampedToTheColumn() {
        XCTAssertEqual(HeadingRail.index(at: -40, count: 6, pitch: 10), 0)
        XCTAssertEqual(HeadingRail.index(at: HeadingRail.padding + 25, count: 6, pitch: 10), 2)
        XCTAssertEqual(HeadingRail.index(at: 10_000, count: 6, pitch: 10), 5)
    }

    func testSectionsOnScreenAreTheOnesBetweenTheirHeadingAndTheNext() {
        // Headings at 0, 400, 800, 1200 in a 2000-point page.
        let m = marks([1, 2, 2, 2])
        let top = RailMetrics(content: 2000, visible: 500, offset: 0)
        XCTAssertEqual(HeadingRail.sectionsInView(m, metrics: top, topInset: 52), [0, 1])
        let middle = RailMetrics(content: 2000, visible: 500, offset: 500)
        XCTAssertEqual(HeadingRail.sectionsInView(m, metrics: middle, topInset: 52), [1, 2])
        let end = RailMetrics(content: 2000, visible: 500, offset: 1500)
        XCTAssertEqual(HeadingRail.sectionsInView(m, metrics: end, topInset: 52), [3])
    }
}
