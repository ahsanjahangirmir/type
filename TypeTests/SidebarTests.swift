import XCTest
import SwiftUI
@testable import TypeApp

@MainActor
final class SidebarTests: XCTestCase {
    private func u(_ name: String) -> URL { URL(fileURLWithPath: "/lib/NB/\(name).md") }

    // MARK: Stable page order

    func testStableOrderKeepsEditedPageInPlace() {
        // "b" was just edited, so a fresh sort by date puts it first; the list keeps it where it was.
        let order = LibrarySidebar.stableOrder(previous: [u("a"), u("b"), u("c")], sorted: [u("b"), u("a"), u("c")])
        XCTAssertEqual(order, [u("a"), u("b"), u("c")])
    }

    func testStableOrderInsertsNewPagesWhereSortPutsThem() {
        let order = LibrarySidebar.stableOrder(previous: [u("a"), u("b")], sorted: [u("new"), u("a"), u("b")])
        XCTAssertEqual(order, [u("new"), u("a"), u("b")])
    }

    func testStableOrderDropsRemovedPages() {
        let order = LibrarySidebar.stableOrder(previous: [u("a"), u("b"), u("c")], sorted: [u("c"), u("a")])
        XCTAssertEqual(order, [u("a"), u("c")])
    }

    func testStableOrderFollowsRenames() {
        let renames = [u("Untitled"): u("Draft"), u("Draft"): u("Plan")]
        let order = LibrarySidebar.stableOrder(previous: [u("a"), u("Untitled"), u("c")],
                                               sorted: [u("Plan"), u("a"), u("c")], renames: renames)
        XCTAssertEqual(order, [u("a"), u("Plan"), u("c")])
    }

    func testStableOrderWithNoHistoryIsTheSort() {
        XCTAssertEqual(LibrarySidebar.stableOrder(previous: [], sorted: [u("b"), u("a")]), [u("b"), u("a")])
    }

    // MARK: Notebook order

    private func nb(_ name: String) -> Notebook { Notebook(url: URL(fileURLWithPath: "/lib/\(name)"), pageCount: 0) }

    func testNotebooksWithoutOrderStayAlphabetical() {
        let list = [nb("A"), nb("B"), nb("C")]
        XCTAssertEqual(AppSettings.ordered(list, by: []).map(\.name), ["A", "B", "C"])
    }

    func testArrangedNotebooksComeFirstThenTheRest() {
        let list = [nb("A"), nb("B"), nb("C"), nb("D")]
        XCTAssertEqual(AppSettings.ordered(list, by: ["C", "Gone", "A"]).map(\.name), ["C", "A", "B", "D"])
    }

    func testMoveNotebookUpAndDown() {
        let settings = AppSettings.shared
        let saved = settings.notebookOrder
        defer { settings.notebookOrder = saved }
        let list = [nb("A"), nb("B"), nb("C"), nb("D")]
        settings.notebookOrder = []
        settings.moveNotebook("D", to: "B", in: list)   // up: lands before B
        XCTAssertEqual(settings.ordered(list).map(\.name), ["A", "D", "B", "C"])
        settings.moveNotebook("A", to: "B", in: list)   // down: lands after B
        XCTAssertEqual(settings.ordered(list).map(\.name), ["D", "B", "A", "C"])
        settings.renameNotebookInOrder(from: "B", to: "Bee")
        XCTAssertEqual(settings.ordered([nb("A"), nb("Bee"), nb("C"), nb("D")]).map(\.name), ["D", "Bee", "A", "C"])
    }

    // MARK: Dates

    func testCompactDates() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15))!
        func s(_ seconds: TimeInterval) -> String { CompactDate.string(for: now.addingTimeInterval(-seconds), now: now, calendar: cal) }
        XCTAssertEqual(s(20), "Now")
        XCTAssertEqual(s(5 * 60), "5m")
        XCTAssertEqual(s(2 * 3600), "2h")
        XCTAssertEqual(s(26 * 3600), "1d")
        XCTAssertEqual(s(3 * 86400), "3d")
        XCTAssertFalse(s(40 * 86400).hasSuffix("d"), "older dates show the month and day")
    }

    // MARK: New notebook

    func testNewNotebookCreatesNothingUntilNamed() throws {
        let state = LibraryWindowState()
        let library = LibraryStore.shared
        let before = library.notebooks.map(\.url)
        state.newNotebook()
        XCTAssertTrue(state.creatingNotebook)
        XCTAssertTrue(state.notebookListOpen)
        XCTAssertEqual(library.notebooks.map(\.url), before, "opening the name field must not create a folder")
        state.createNotebook(named: "   ")
        XCTAssertEqual(library.notebooks.map(\.url), before, "an empty name creates nothing")
        XCTAssertFalse(state.creatingNotebook)
    }
}

/// Renders the sidebar off-screen to PNGs for visual review (only with TEST_RUNNER_TYPE_SNAPSHOT_DIR).
@MainActor
final class SidebarSnapshotTests: XCTestCase {
    func testRenderSidebarStates() throws {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        let library = LibraryStore.shared
        var made: [URL] = []
        defer { for url in made { try? FileManager.default.removeItem(at: url) }; library.refresh() }
        for (name, pages) in [("Backend Engineering", ["API design", "DB migrations", "Caching notes"]), ("Planning", ["Q1 goals"]), ("Research", [])] {
            let nb = try library.createNotebook(named: name)
            made.append(nb)
            for (i, title) in pages.enumerated() {
                let url = try library.createPage(in: nb, title: title, text: "# \(title)\n\nBody")
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(i + 1) * 5400)], ofItemAtPath: url.path)
            }
        }
        library.refresh()
        let notebook = made[0]
        let first = library.pages(in: notebook, sort: .modified)[1].url

        func render(_ name: String, dark: Bool, theme: PaperTheme = .slate, setup: (LibraryWindowState) -> Void) throws {
            let settings = AppSettings.shared
            let savedTheme = settings.theme
            settings.theme = theme
            defer { settings.theme = savedTheme }
            let state = LibraryWindowState()
            state.notebook = notebook
            state.page = first
            setup(state)
            let view = LibrarySidebar(state: state)
                .environmentObject(settings)
                .frame(width: 270, height: 420)
                .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 270, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            for _ in 0..<8 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("sidebar-\(name).png"))
            window.orderOut(nil)
        }

        try render("closed-dark", dark: true) { _ in }
        try render("closed-light-sepia", dark: false, theme: .sepia) { _ in }
        try render("open-dark", dark: true) { $0.notebookListOpen = true }
        try render("new-notebook-dark", dark: true) { $0.notebookListOpen = true; $0.creatingNotebook = true }
        try render("rename-page-dark", dark: true) { $0.renaming = first }
        try render("empty-notebook-dark", dark: true) { $0.notebook = made[2] }

        // The editor's empty state, with Type's own button style.
        for (name, dark, theme) in [("empty-state-dark", true, PaperTheme.slate), ("empty-state-light", false, PaperTheme.paper)] {
            let settings = AppSettings.shared
            let savedTheme = settings.theme
            settings.theme = theme
            defer { settings.theme = savedTheme }
            let state = LibraryWindowState()
            state.notebook = notebook
            let host = NSHostingView(rootView: LibraryEmptyState(state: state).environmentObject(settings).frame(width: 520, height: 360))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
        }
    }
}
