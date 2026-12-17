import XCTest
import SwiftUI
@testable import TypeApp

// MARK: - Pinned pages and hand-arranged order

@MainActor
final class PageArrangementTests: XCTestCase {
    private var dirs: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        for s in suites { UserDefaults().removePersistentDomain(forName: s) }
        dirs = []; suites = []
    }

    /// An arrangement kept in a defaults suite of its own, never the app's.
    private func fresh() -> (PageArrangement, UserDefaults) {
        let name = "type-tests-\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        return (PageArrangement(defaults: defaults), defaults)
    }

    @MainActor
    private struct Library {
        let store: LibraryStore
        let root: URL
        let notebook: URL
        let arrangement: PageArrangement
        func page(_ name: String, in notebook: URL? = nil) -> URL {
            (notebook ?? self.notebook).appendingPathComponent(name + ".md").standardizedFileURL
        }
        func names(_ sort: PageSort = .manual, in notebook: URL? = nil) -> [String] {
            store.pages(in: notebook ?? self.notebook, sort: sort).map(\.fileName)
        }
    }

    /// A library in a temporary folder, with a temporary "Trash" and its own tags and arrangement.
    private func makeLibrary(_ pages: [String], notebooks: [String] = ["Notes", "Other"]) throws -> Library {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("arrange-\(UUID().uuidString)", isDirectory: true)
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("arrange-bin-\(UUID().uuidString)", isDirectory: true)
        dirs += [root, bin]
        for nb in notebooks { try FileManager.default.createDirectory(at: root.appendingPathComponent(nb), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let notebook = root.appendingPathComponent(notebooks[0]).standardizedFileURL
        for (i, name) in pages.enumerated() {
            let url = notebook.appendingPathComponent(name + ".md")
            try "# \(name)\n".write(to: url, atomically: true, encoding: .utf8)
            // The first page is the newest.
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(i + 1) * 600)], ofItemAtPath: url.path)
        }
        let store = LibraryStore(rootURL: root, watch: false)
        store.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let tagSuite = "type-tests-\(UUID().uuidString)"
        suites.append(tagSuite)
        store.tags = PageTags(defaults: UserDefaults(suiteName: tagSuite)!)
        let (arrangement, _) = fresh()
        store.arrangement = arrangement
        store.refresh()
        return Library(store: store, root: root, notebook: notebook, arrangement: arrangement)
    }

    // MARK: Store

    func testEachNotebookHasItsOwnSortAndTheDefaultOtherwise() {
        let (a, defaults) = fresh()
        let research = URL(fileURLWithPath: "/lib/Research"), todos = URL(fileURLWithPath: "/lib/To Dos")
        XCTAssertEqual(a.sort(for: research, fallback: .name), .name, "a notebook never sorted uses the default")
        a.setSort(.modified, for: research)
        XCTAssertEqual(a.sort(for: research, fallback: .name), .modified)
        XCTAssertEqual(a.sort(for: todos, fallback: .name), .name, "other notebooks keep theirs")
        XCTAssertEqual(PageArrangement(defaults: defaults).sort(for: URL(fileURLWithPath: "/lib/x/../Research"), fallback: .name), .modified,
                       "kept in Type's settings, by the standardized path")
    }

    func testPinsAreKeptInSettings() {
        let (a, defaults) = fresh()
        let page = URL(fileURLWithPath: "/lib/Notes/A.md")
        XCTAssertFalse(a.isPinned(page))
        a.togglePin(page)
        XCTAssertTrue(a.isPinned(page))
        XCTAssertTrue(PageArrangement(defaults: defaults).isPinned(page))
        a.togglePin(page)
        XCTAssertEqual(defaults.stringArray(forKey: PageArrangement.pinsKey), [], "an unpinned page leaves nothing behind")
    }

    /// The test host shares the app's preferences: the shared arrangement must never write them.
    func testTheTestHostNeverWritesTheAppsArrangement() {
        let keys = [PageArrangement.pinsKey, PageArrangement.sortsKey, PageArrangement.ordersKey]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) as? NSObject }
        let a = PageArrangement(defaults: .standard)
        let page = URL(fileURLWithPath: "/nowhere-\(UUID().uuidString)/Notes/A.md")
        a.setPinned(true, page)
        a.arrange([page], in: page.deletingLastPathComponent())
        let after = keys.map { UserDefaults.standard.object(forKey: $0) as? NSObject }
        XCTAssertEqual(before, after)
    }

    func testManualOrderPutsPagesNeverArrangedFirstNewestFirst() {
        func info(_ name: String, _ age: TimeInterval) -> PageInfo {
            PageInfo(url: URL(fileURLWithPath: "/lib/N/\(name).md"), modified: Date(timeIntervalSince1970: 1_000_000 - age), heading: name)
        }
        let pages = [info("a", 5), info("b", 4), info("new", 1), info("c", 3), info("newer", 0)]
        let ordered = PageArrangement.manuallyOrdered(pages, by: ["c.md", "gone.md", "a.md", "b.md"])
        XCTAssertEqual(ordered.map(\.fileName), ["newer", "new", "c", "a", "b"])
    }

    // MARK: Following the library

    func testManualOrderFollowsTheLibrary() throws {
        let lib = try makeLibrary(["A", "B", "C"])
        XCTAssertEqual(lib.names(.modified), ["A", "B", "C"])
        lib.arrangement.arrange([lib.page("C"), lib.page("A"), lib.page("B")], in: lib.notebook)
        XCTAssertEqual(lib.arrangement.sort(for: lib.notebook, fallback: .name), .manual, "arranging a notebook shows it arranged")
        XCTAssertEqual(lib.names(), ["C", "A", "B"])

        // A new page goes to the top, and stays there while it's edited.
        let new = try lib.store.createPage(in: lib.notebook, title: "New")
        XCTAssertEqual(lib.names(), ["New", "C", "A", "B"])
        try "# New\nmore".write(to: new, atomically: true, encoding: .utf8)
        lib.store.refresh()
        XCTAssertEqual(lib.names(), ["New", "C", "A", "B"])

        // A renamed page keeps its place.
        _ = try lib.store.renamePage(lib.page("A"), to: "Apple")
        XCTAssertEqual(lib.names(), ["New", "C", "Apple", "B"])

        // A copy sits right after its original.
        _ = try lib.store.duplicatePage(lib.page("C"))
        XCTAssertEqual(lib.names(), ["New", "C", "C copy", "Apple", "B"])

        // Trashed and put back, a page returns to its place.
        let trashed = try XCTUnwrap(lib.store.deletePage(lib.page("Apple")))
        XCTAssertEqual(lib.names(), ["New", "C", "C copy", "B"])
        _ = try lib.store.restorePage(from: trashed, to: lib.page("Apple"))
        XCTAssertEqual(lib.names(), ["New", "C", "C copy", "Apple", "B"])
    }

    func testANewPageTakesTheTopEvenWhereATrashedOneHadItsPlace() throws {
        let lib = try makeLibrary(["A", "Untitled", "B"])
        lib.arrangement.arrange([lib.page("A"), lib.page("Untitled"), lib.page("B")], in: lib.notebook)
        _ = try lib.store.deletePage(lib.page("Untitled"))
        _ = try lib.store.createPage(in: lib.notebook)
        XCTAssertEqual(lib.names(), ["Untitled", "A", "B"])
    }

    func testMovedPagesTakeTheirPinAndLandAtTheTop() throws {
        let lib = try makeLibrary(["A", "B"])
        let other = lib.root.appendingPathComponent("Other").standardizedFileURL
        try "# X\n".write(to: other.appendingPathComponent("X.md"), atomically: true, encoding: .utf8)
        lib.store.refresh()
        lib.arrangement.arrange([lib.page("X", in: other)], in: other)
        lib.arrangement.arrange([lib.page("B"), lib.page("A")], in: lib.notebook)
        lib.arrangement.setPinned(true, lib.page("A"))

        let moved = try lib.store.movePage(lib.page("A"), to: other)
        XCTAssertTrue(lib.arrangement.isPinned(moved), "the pin goes with the page")
        XCTAssertFalse(lib.arrangement.isPinned(lib.page("A")))
        XCTAssertEqual(lib.names(in: other), ["A", "X"], "it lands at the top of a notebook arranged by hand")
        XCTAssertEqual(lib.arrangement.order(for: lib.notebook), ["B.md"], "and leaves the old arrangement")
    }

    func testPinsFollowRenamesCopiesAndTheTrash() throws {
        let lib = try makeLibrary(["A", "B"])
        lib.arrangement.setPinned(true, lib.page("A"))
        let renamed = try lib.store.renamePage(lib.page("A"), to: "Alpha")
        XCTAssertTrue(lib.arrangement.isPinned(renamed))
        let copy = try lib.store.duplicatePage(renamed)
        XCTAssertFalse(lib.arrangement.isPinned(copy), "a copy starts unpinned")

        let trashed = try XCTUnwrap(lib.store.deletePage(renamed))
        XCTAssertFalse(lib.arrangement.isPinned(renamed))
        _ = try lib.store.createPage(in: lib.notebook, title: "Alpha")
        XCTAssertFalse(lib.arrangement.isPinned(renamed), "a new page at the path starts unpinned")
        try lib.store.deletePage(lib.page("Alpha"))
        let back = try lib.store.restorePage(from: trashed, to: renamed)
        XCTAssertTrue(lib.arrangement.isPinned(back), "Undo of the trash brings the pin back")
    }

    func testNotebookRenamesCarryTheirArrangementAndNewOnesStartFresh() throws {
        let lib = try makeLibrary(["A", "B"])
        lib.arrangement.arrange([lib.page("B"), lib.page("A")], in: lib.notebook)
        lib.arrangement.setPinned(true, lib.page("B"))
        let renamed = try lib.store.renameNotebook(lib.notebook, to: "Renamed")
        XCTAssertEqual(lib.arrangement.sort(for: renamed, fallback: .name), .manual)
        XCTAssertEqual(lib.names(in: renamed), ["B", "A"])
        XCTAssertTrue(lib.arrangement.isPinned(lib.page("B", in: renamed)))
        XCTAssertEqual(lib.arrangement.sort(for: lib.notebook, fallback: .name), .name)

        try lib.store.deleteNotebook(renamed)
        let again = try lib.store.createNotebook(named: "Renamed")
        XCTAssertEqual(lib.arrangement.sort(for: again, fallback: .modified), .modified, "a new notebook at that path starts unsorted")
        XCTAssertTrue(lib.arrangement.order(for: again).isEmpty)
        XCTAssertFalse(lib.arrangement.isPinned(lib.page("B", in: again)))
    }

    // MARK: The list

    private func info(_ name: String) -> PageInfo {
        PageInfo(url: URL(fileURLWithPath: "/lib/N/\(name).md"), modified: .distantPast, heading: name)
    }

    func testPinnedPagesComeFirstEachGroupKeepingItsPlaces() {
        let sorted = ["d", "a", "b", "c"].map(info)  // "d" was just edited
        let previous = ["a", "b", "c", "d"].map { info($0).url }
        let pinned: Set<URL> = [info("c").url]
        let groups = LibrarySidebar.grouped(sorted, sort: .modified, isPinned: { pinned.contains($0) }, previous: previous)
        XCTAssertEqual(groups.pinned.map(\.fileName), ["c"])
        XCTAssertEqual(groups.rest.map(\.fileName), ["a", "b", "d"], "an edited page keeps its place in its group")

        // Pinning a page takes it up at once, under the pages already pinned (nothing else moves).
        let more: Set<URL> = [info("c").url, info("b").url]
        let after = LibrarySidebar.grouped(sorted, sort: .modified, isPinned: { more.contains($0) }, previous: groups.all.map(\.url))
        XCTAssertEqual(after.all.map(\.fileName), ["c", "b", "a", "d"])
        XCTAssertEqual(after.items(hairline: true).map(\.id).filter { $0 == "pinned-hairline" }.count, 1)
    }

    func testManualListsAreAlwaysInTheirArrangedOrder() {
        let arranged = ["b", "a", "c"].map(info)
        let groups = LibrarySidebar.grouped(arranged, sort: .manual, isPinned: { $0 == self.info("c").url },
                                            previous: ["a", "b", "c"].map { info($0).url })
        XCTAssertEqual(groups.all.map(\.fileName), ["c", "b", "a"], "a drop shows at once, not where the list last had it")

        // Pages never arranged (added from outside) come first, and keep their places while edited.
        let fresh = ["f2", "f1", "x", "y"].map(info)  // f2 was just edited, so it sorts first
        let kept = LibrarySidebar.grouped(fresh, sort: .manual, isPinned: { _ in false }, isArranged: { !$0.lastPathComponent.hasPrefix("f") },
                                          previous: ["f1", "f2", "x", "y"].map { info($0).url })
        XCTAssertEqual(kept.all.map(\.fileName), ["f1", "f2", "x", "y"])
    }
}

// MARK: - Dragging pages into order

final class PageReorderTests: XCTestCase {
    private func u(_ name: String) -> URL { URL(fileURLWithPath: "/lib/N/\(name).md") }

    /// Rows 30 high, 1 apart, as the sidebar lays them out; the hairline is 9 high.
    private func layout(pinned: [String] = [], rest: [String]) -> PageReorder.Layout {
        var frames: [URL: CGRect] = [:]
        var y: CGFloat = 0
        var hairline: CGRect?
        for name in pinned { frames[u(name)] = CGRect(x: 0, y: y, width: 250, height: 30); y += 31 }
        if !pinned.isEmpty && !rest.isEmpty { hairline = CGRect(x: 0, y: y, width: 250, height: 9); y += 10 }
        for name in rest { frames[u(name)] = CGRect(x: 0, y: y, width: 250, height: 30); y += 31 }
        return PageReorder.Layout(pinned: pinned.map(u), rest: rest.map(u), frames: frames, hairline: hairline)
    }

    func testTheGapFollowsThePointerPastEachRowsMiddle() {
        let l = layout(rest: ["A", "B", "C", "D"])
        // A 0-30, B 31-61, C 62-92, D 93-123.
        func at(_ y: CGFloat) -> Int { PageReorder.target(for: u("B"), at: y, in: l).index }
        XCTAssertEqual(at(10), 0, "above A's middle: first")
        for y in stride(from: 31, through: 61, by: 5) {
            XCTAssertEqual(at(CGFloat(y)), 1, "anywhere over its own row (\(y)): it stays, so a page let go where it was picked up never moves")
        }
        XCTAssertEqual(at(70), 1, "over C's top half: still before C")
        XCTAssertEqual(at(80), 2, "past C's middle: after C")
        XCTAssertEqual(at(500), 3, "below everything: last")
        XCTAssertFalse(PageReorder.target(for: u("B"), at: 50, in: l).pinned)
    }

    /// Rows the list hasn't drawn since the order changed still report where they used to be:
    /// only their heights count.
    func testStalePlacesOfRowsDontMoveTheGap() {
        var l = layout(rest: ["A", "B", "C", "D"])
        l.frames[u("A")] = CGRect(x: 0, y: 900, width: 250, height: 30)
        l.frames[u("D")] = nil
        XCTAssertEqual(PageReorder.target(for: u("B"), at: 10, in: l).index, 0)
        XCTAssertEqual(PageReorder.target(for: u("B"), at: 80, in: l).index, 2)
        XCTAssertEqual(PageReorder.target(for: u("B"), at: 115, in: l).index, 3, "an unmeasured row is taken as a usual one")
    }

    func testRowsPartToOpenTheGap() {
        let l = layout(rest: ["A", "B", "C", "D"])
        let (rows, _) = PageReorder.offsets(for: u("B"), target: .init(pinned: false, index: 2), in: l)
        XCTAssertEqual(rows[u("A")], 0)
        XCTAssertEqual(rows[u("C")], -31, "C closes up into B's place")
        XCTAssertEqual(rows[u("D")], 0, "D stays below the gap")
        XCTAssertEqual(rows[u("B")], 31, "B waits (unseen) in the gap, where it lands")

        let none = PageReorder.offsets(for: u("B"), target: nil, in: l)
        XCTAssertTrue(none.rows.isEmpty, "nothing moves until the landing place is known")
    }

    func testDraggingAcrossTheHairlinePinsAndUnpins() {
        let l = layout(pinned: ["P1", "P2"], rest: ["R1", "R2"])
        // P1 0-30, P2 31-61, hairline 62-71, R1 72-102, R2 103-133.
        XCTAssertEqual(PageReorder.target(for: u("R1"), at: 40, in: l), .init(pinned: true, index: 1))
        XCTAssertEqual(PageReorder.target(for: u("R1"), at: 60, in: l), .init(pinned: true, index: 2), "just above the hairline: last pinned")
        XCTAssertEqual(PageReorder.target(for: u("R1"), at: 70, in: l), .init(pinned: false, index: 0), "past the hairline's middle: first unpinned")
        XCTAssertEqual(PageReorder.target(for: u("P1"), at: 70, in: l), .init(pinned: false, index: 0))
        XCTAssertEqual(PageReorder.target(for: u("P1"), at: 90, in: l), .init(pinned: false, index: 1), "past R1's middle: after R1")
        // The last pinned page, taken by its lower half, stays pinned and in place until the pointer
        // passes the hairline's middle.
        XCTAssertEqual(PageReorder.target(for: u("P2"), at: 60, in: l), .init(pinned: true, index: 1))
        XCTAssertEqual(PageReorder.target(for: u("P2"), at: 65, in: l), .init(pinned: true, index: 1))
        XCTAssertEqual(PageReorder.target(for: u("P2"), at: 68, in: l), .init(pinned: false, index: 0))

        let (rows, hairline) = PageReorder.offsets(for: u("R1"), target: .init(pinned: true, index: 1), in: l)
        XCTAssertEqual(rows[u("P1")], 0)
        XCTAssertEqual(rows[u("P2")], 31)
        XCTAssertEqual(hairline, 31, "the hairline moves down to make room above it")
        XCTAssertEqual(rows[u("R2")], 0, "R2 closes up into R1's place, then makes room: it stays")
        XCTAssertEqual(rows[u("R1")], -41, "R1 waits in the gap between P1 and P2")

        let drop = PageReorder.drop(u("R1"), at: .init(pinned: true, index: 1), shownPinned: [u("P1"), u("P2")], shownRest: [u("R1"), u("R2")],
                                    allPinned: [u("P1"), u("P2")], allRest: [u("R1"), u("R2")])
        XCTAssertEqual(drop.order, [u("P1"), u("R1"), u("P2"), u("R2")])
        XCTAssertTrue(drop.pinned)

        let unpin = PageReorder.drop(u("P2"), at: .init(pinned: false, index: 1), shownPinned: [u("P1"), u("P2")], shownRest: [u("R1"), u("R2")],
                                     allPinned: [u("P1"), u("P2")], allRest: [u("R1"), u("R2")])
        XCTAssertEqual(unpin.order, [u("P1"), u("R1"), u("P2"), u("R2")])
        XCTAssertFalse(unpin.pinned)
    }

    func testTheOnlyPinnedPageCanStillBeDraggedOut() {
        let l = layout(pinned: ["P"], rest: ["A", "B"])
        // P 0-30, hairline 31-40, A 41-71, B 72-102. Dragged, P leaves the hairline at the top.
        XCTAssertEqual(PageReorder.target(for: u("P"), at: 2, in: l), .init(pinned: true, index: 0))
        XCTAssertEqual(PageReorder.target(for: u("P"), at: 28, in: l), .init(pinned: true, index: 0), "over its own row: stays")
        XCTAssertEqual(PageReorder.target(for: u("P"), at: 40, in: l), .init(pinned: false, index: 0))
        XCTAssertEqual(PageReorder.target(for: u("P"), at: 60, in: l), .init(pinned: false, index: 1))
        let stay = PageReorder.drop(u("P"), at: .init(pinned: true, index: 0), shownPinned: [u("P")], shownRest: [u("A"), u("B")],
                                    allPinned: [u("P")], allRest: [u("A"), u("B")])
        XCTAssertEqual(stay.order, [u("P"), u("A"), u("B")])
        XCTAssertTrue(stay.pinned, "dropped where it was: unchanged")
    }

    func testTheListScrollsWhileAPageIsDraggedNearItsEdges() {
        XCTAssertNil(PageReorder.autoscroll(pointer: 200, height: 400, offset: 100, maxOffset: 600), "away from the edges: still")
        XCTAssertEqual(PageReorder.autoscroll(pointer: 390, height: 400, offset: 100, maxOffset: 600) ?? 0, 111, accuracy: 0.01)
        XCTAssertEqual(PageReorder.autoscroll(pointer: 0, height: 400, offset: 100, maxOffset: 600) ?? 0, 84, accuracy: 0.01, "faster at the very edge")
        XCTAssertNil(PageReorder.autoscroll(pointer: 5, height: 400, offset: 0, maxOffset: 600), "at the top already")
        XCTAssertNil(PageReorder.autoscroll(pointer: 395, height: 400, offset: 600, maxOffset: 600), "at the bottom already")
        XCTAssertEqual(PageReorder.autoscroll(pointer: 399, height: 400, offset: 595, maxOffset: 600), 600, "never past the end")
        // A scroll view with a top inset rests at minus that inset.
        XCTAssertEqual(PageReorder.autoscroll(pointer: 0, height: 400, offset: -20, minOffset: -28, maxOffset: 600), -28)
        XCTAssertNil(PageReorder.autoscroll(pointer: 5, height: 400, offset: -28, minOffset: -28, maxOffset: 600))
        XCTAssertNil(PageReorder.autoscroll(pointer: 395, height: 400, offset: 0, maxOffset: -10), "a list shorter than what shows never scrolls")
    }

    /// With the list filtered by a tag, a page lands next to the rows it was dropped between,
    /// and the hidden pages keep their places.
    func testDroppingInAFilteredList() {
        let all = ["a", "B", "c", "D", "e"].map(u), shown = [u("B"), u("D")]
        let up = PageReorder.drop(u("D"), at: .init(pinned: false, index: 0), shownPinned: [], shownRest: shown, allPinned: [], allRest: all)
        XCTAssertEqual(up.order, ["a", "D", "B", "c", "e"].map(u))
        let down = PageReorder.drop(u("B"), at: .init(pinned: false, index: 1), shownPinned: [], shownRest: shown, allPinned: [], allRest: all)
        XCTAssertEqual(down.order, ["a", "c", "D", "B", "e"].map(u))
    }

    /// A page row's drag data is made when a drag starts, never as the row is drawn (or the page
    /// list would open a gap for whichever row was drawn last).
    @MainActor
    func testARowsDragDataIsMadeOnlyWhenADragStarts() {
        LibraryDrag.page = nil
        let view = VStack {
            ForEach(["A", "B"], id: \.self) { name in
                Text(name).draggable(LibraryDrag.item(forPage: self.u(name)))
            }
        }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(LibraryDrag.page)
        _ = LibraryDrag.item(forPage: u("A"))
        XCTAssertEqual(LibraryDrag.page, u("A"))
        _ = LibraryDrag.item(forNotebook: URL(fileURLWithPath: "/lib/N"))
        XCTAssertNil(LibraryDrag.page, "a notebook's drag isn't a page's")
    }
}

// MARK: - Open Quickly finds pages by their text

@MainActor
final class OpenQuicklyTextTests: XCTestCase {
    private func page(_ title: String, age: TimeInterval = 0) -> LinkablePage {
        LinkablePage(url: URL(fileURLWithPath: "/lib/Notes/\(title).md"), notebook: URL(fileURLWithPath: "/lib/Notes"),
                     title: title, modified: Date(timeIntervalSince1970: 1_000_000 - age))
    }

    private lazy var hunt = page("Job Hunt", age: 30)
    private lazy var roadmap = page("Backend Roadmap", age: 10)
    private lazy var plan = page("Quarterly Plan", age: 20)
    private lazy var groceries = page("Groceries")
    private lazy var texts: [URL: String] = [
        hunt.url: "# Job Hunt\n\nRemember to send the **quarterly plan** to Sam.\n",
        roadmap.url: "# Backend Roadmap\n\nThe plan for Q3: quarterly reviews of every service.\n",
        plan.url: "# Quarterly Plan\n\nGoals.\n",
        groceries.url: "# Groceries\n\n- Milk\n",
    ]

    private func documents() -> [(page: LinkablePage, text: String)] {
        [hunt, roadmap, plan, groceries].map { ($0, LibrarySearch.plainText(texts[$0.url]!)) }
    }

    func testTextSearchStartsAtTwoLettersOfAPageQuery() {
        XCTAssertFalse(QuickOpen.searchesText("q"))
        XCTAssertFalse(QuickOpen.searchesText(" q  "))
        XCTAssertTrue(QuickOpen.searchesText("qu"))
        XCTAssertTrue(QuickOpen.searchesText("quarterly plan"))
        XCTAssertFalse(QuickOpen.searchesText("#plan"), "headings of this page")
        XCTAssertFalse(QuickOpen.searchesText("Trip#pack"), "headings of a page")
    }

    func testPagesWithTheWordsTogetherComeFirst() throws {
        let found = QuickOpen.textMatches("quarterly plan", in: documents(), excluding: [plan.url])
        XCTAssertEqual(found.map(\.page.title), ["Job Hunt", "Backend Roadmap"],
                       "the exact phrase first, then all the words anywhere; a page listed by its name isn't repeated")
        let hit = try XCTUnwrap(found.first?.found)
        XCTAssertTrue(hit.isPhrase)
        XCTAssertEqual(hit.snippet, "Remember to send the quarterly plan to Sam.", "the line as it reads, without Markdown")
        XCTAssertEqual(hit.snippetMatches.map { (hit.snippet as NSString).substring(with: $0) }, ["quarterly plan"])
        XCTAssertEqual(found[1].found?.isPhrase, false)
        XCTAssertTrue(found.allSatisfy { $0.id.hasPrefix("text|") }, "a page's text row never shares its name row's id")

        XCTAssertTrue(QuickOpen.textMatches("milk bread", in: documents()).isEmpty, "every word must be there")

        // A match far along a long line still shows in the row's one line.
        let long = page("Long")
        let text = "Long\n\n" + String(repeating: "filler words here ", count: 8) + "the quarterly plan is due"
        let far = try XCTUnwrap(QuickOpen.textMatches("quarterly plan", in: [(long, text)]).first?.found)
        XCTAssertTrue(far.snippet.hasPrefix("…"))
        XCTAssertLessThanOrEqual((far.snippet as NSString).length, QuickOpen.snippetWidth + 2)
        XCTAssertLessThanOrEqual(NSMaxRange(try XCTUnwrap(far.snippetMatches.first)), QuickOpen.snippetWidth + 1)
        XCTAssertEqual(QuickOpen.textMatches("MILK", in: documents()).map(\.page.title), ["Groceries"], "case never matters")
    }

    func testRecentlyVisitedPagesRankHigherAmongEquals() {
        let found = QuickOpen.textMatches("plan quarterly", in: documents(), excluding: [plan.url], recent: [hunt.url])
        XCTAssertEqual(found.map(\.page.title), ["Job Hunt", "Backend Roadmap"])
        let newest = QuickOpen.textMatches("plan quarterly", in: documents(), excluding: [plan.url])
        XCTAssertEqual(newest.map(\.page.title), ["Backend Roadmap", "Job Hunt"], "otherwise the newest first")
    }

    private func model() -> OpenQuicklyModel {
        let quick = OpenQuicklyModel()
        let pages = [hunt, roadmap, plan, groceries]
        let texts = self.texts
        quick.source = { (pages, nil, []) }
        quick.documents = { pages.map { ($0, texts[$0.url]) } }
        return quick
    }

    func testNamesThenTextMatchesArriveInTheList() {
        let quick = model()
        quick.open()
        quick.query = "quarterly plan"
        XCTAssertEqual(quick.results.first?.page.title, "Quarterly Plan", "names show at once")
        XCTAssertTrue(quick.searchingText)
        let deadline = Date().addingTimeInterval(3)
        while quick.searchingText, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertFalse(quick.searchingText)
        XCTAssertEqual(quick.results.map(\.page.title), ["Quarterly Plan", "Job Hunt", "Backend Roadmap"])
        XCTAssertEqual(quick.results.map { $0.found != nil }, [false, true, true])
        XCTAssertEqual(quick.selection, quick.results.first?.id, "the best name match stays highlighted")

        // Return on a page matched by its name opens it at once: text matches only come after it.
        quick.query = "quarterly plans"
        quick.query = "quarterly plan"
        XCTAssertTrue(quick.searchingText)
        quick.finishSearching()
        XCTAssertTrue(quick.searchingText, "not searched there and then")
        XCTAssertEqual(quick.selected?.page.title, "Quarterly Plan")

        quick.query = "milk"
        quick.finishSearching()
        XCTAssertEqual(quick.results.map(\.page.title), ["Groceries"], "Return before the search is done finishes it first")
        XCTAssertEqual(quick.selected?.page.title, "Groceries")

        quick.query = "m"
        XCTAssertFalse(quick.searchingText, "one letter looks at names only")
        XCTAssertTrue(quick.results.allSatisfy { $0.found == nil })
        quick.close()
    }

    /// A title with every word typed, just not in that order, is found by its name (not listed
    /// among the text matches, where its line would be the start of the page).
    func testATitleWithTheWordsInAnotherOrderIsFoundByName() throws {
        let found = QuickOpen.pages("plan quarterly", in: [hunt, roadmap, plan, groceries], recent: [])
        XCTAssertEqual(found.map(\.page.title), ["Quarterly Plan"])
        let title = "Quarterly Plan" as NSString
        XCTAssertEqual(try XCTUnwrap(found.first).matches.map { title.substring(with: $0) }, ["Quarterly", "Plan"])
        XCTAssertEqual(QuickOpen.pages("qplan", in: [plan, groceries], recent: []).map(\.page.title), ["Quarterly Plan"], "as typed, as before")
    }

    func testOpeningATextMatchGoesToTheMatchBelowTheTitle() {
        let e = LiveEditor("# Quarterly Plan\n\nIntro.\n\nWe will send the **quarterly plan** soon.\n")
        e.controller.revealText("quarterly plan", terms: ["quarterly", "plan"])
        let expected = (e.text as NSString).range(of: "quarterly", options: [], range: NSRange(location: 20, length: (e.text as NSString).length - 20))
        XCTAssertEqual(e.tv.selectedRange().location, expected.location, "the match in the body, not the title")

        e.controller.revealText("plan quarterly", terms: ["plan", "quarterly"])
        XCTAssertEqual(e.tv.selectedRange().location, expected.location, "words apart: the first of them below the title")

        let only = LiveEditor("# Quarterly Plan\n\nNothing else.\n")
        only.controller.revealText("quarterly plan", terms: ["quarterly", "plan"])
        XCTAssertEqual(only.tv.selectedRange().location, 2, "only in the title: the title")
    }
}

// MARK: - Snapshots

/// Renders the sidebar's pinned pages and a drag in progress to PNGs for visual review (only with
/// TEST_RUNNER_TYPE_SNAPSHOT_DIR). Open Quickly isn't here: its glass doesn't draw into a bitmap.
// MARK: - The notebook list over a scrolled list

@MainActor
final class SidebarNotebookListTests: XCTestCase {
    private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The page list's scroll view: the one holding the most.
    private func pageList(in view: NSView) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private func offset(_ list: NSScrollView) -> CGFloat { list.documentVisibleRect.minY - (list.documentView?.bounds.minY ?? 0) }

    /// Opened with the pages scrolled down, the notebook list shows from the top (it sits above
    /// the pages); opened at the top, the list is left as it is.
    func testTheNotebookListOpensInView() throws {
        let library = LibraryStore.shared, arrangement = PageArrangement.shared
        let nb = try library.createNotebook(named: "Long \(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: nb); arrangement.forgetNotebook(nb); library.refresh() }
        for i in 1...40 { _ = try library.createPage(in: nb, title: String(format: "Page %02d", i), text: "# Page \(i)\n") }
        library.refresh()

        let state = LibraryWindowState()
        state.notebook = nb
        let host = NSHostingView(rootView: LibrarySidebar(state: state).environmentObject(AppSettings.shared).frame(width: 270, height: 380))
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 270, height: 380), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        settle(0.6)

        // At the top: the list just opens.
        let first = try XCTUnwrap(pageList(in: host))
        SwiftUI.withAnimation(LibrarySidebar.spring) { state.notebookListOpen = true }
        settle(0.8)
        XCTAssertTrue(pageList(in: host) === first, "nothing to scroll: the same list")
        XCTAssertEqual(offset(first), 0, accuracy: 1)
        SwiftUI.withAnimation(LibrarySidebar.spring) { state.notebookListOpen = false }
        settle(0.8)

        // Scrolled down: back at the top, the notebooks in view.
        let list = try XCTUnwrap(pageList(in: host))
        list.contentView.scroll(to: NSPoint(x: 0, y: (list.documentView?.bounds.minY ?? 0) + 600))
        list.reflectScrolledClipView(list.contentView)
        settle(0.4)
        XCTAssertGreaterThan(offset(list), 500)
        SwiftUI.withAnimation(LibrarySidebar.spring) { state.notebookListOpen = true }
        settle(0.8)
        let reopened = try XCTUnwrap(pageList(in: host))
        XCTAssertEqual(offset(reopened), 0, accuracy: 1, "the notebooks show, from the top")
        XCTAssertTrue(state.notebookListOpen)
    }
}

// MARK: - Hover around a drag

@MainActor
final class SidebarHoverTests: XCTestCase {
    private func send(_ type: NSEvent.EventType) {
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: -500, y: -500), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        NSApp.sendEvent(event)
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }

    /// A drag from the sidebar holds rows' hover until the pointer next moves: what a row heard
    /// before (or during) the drag is stale until then.
    func testHoverIsHeldFromADragUntilThePointerMoves() {
        let hover = SidebarHover()
        XCTAssertFalse(hover.held)
        hover.dragStarted()
        XCTAssertTrue(hover.held)
        settle()
        XCTAssertTrue(hover.held, "nothing has moved yet")
        hover.dragStarted()
        XCTAssertTrue(hover.held, "a second drag before the pointer moved keeps it held")
        send(.mouseMoved)
        settle()
        XCTAssertFalse(hover.held, "the pointer moved after the drag")
        send(.mouseMoved)
        settle()
        XCTAssertFalse(hover.held)

        hover.dragStarted()
        XCTAssertTrue(hover.held, "held again for the next drag")
        hover.release()
        XCTAssertFalse(hover.held)
    }
}

@MainActor
final class SidebarOrderSnapshotTests: XCTestCase {
    private func snapshot(_ view: some View, size: CGSize, dark: Bool, to url: URL, settle: TimeInterval = 0.8, after: (() -> Void)? = nil) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        // Far off any screen: the window is only drawn into a bitmap.
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        if let after {
            after()
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
        }
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        window.orderOut(nil)
    }

    func testRenderPinnedPagesAndADrag() throws {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let library = LibraryStore.shared, arrangement = PageArrangement.shared
        let nb = try library.createNotebook(named: "Research \(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: nb); arrangement.forgetNotebook(nb); library.refresh() }
        var urls: [URL] = []
        for (i, title) in ["Quarterly Plan", "Reading List", "Interview Prep", "Notes on Caching", "Papers to Read"].enumerated() {
            let url = try library.createPage(in: nb, title: title, text: "# \(title)\n\nBody")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(i + 1) * 9000)], ofItemAtPath: url.path)
            urls.append(url)
        }
        library.refresh()
        arrangement.setPinned(true, urls[0])
        arrangement.setPinned(true, urls[1])
        defer { for url in urls { arrangement.setPinned(false, url) } }

        let settings = AppSettings.shared
        let savedTheme = settings.theme
        defer { settings.theme = savedTheme }
        for (name, dark, theme) in [("dark", true, PaperTheme.slate), ("light", false, PaperTheme.paper)] {
            settings.theme = theme
            let state = LibraryWindowState()
            state.notebook = nb
            state.page = urls[2]
            let view = LibrarySidebar(state: state).environmentObject(settings).background(Color(nsColor: .windowBackgroundColor))
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("order-pinned-\(name).png"))
            #if DEBUG
            // "Notes on Caching" dragged up between the two pinned pages; "Interview Prep" down a row.
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("order-drag-pin-\(name).png")) {
                state.previewDrag = PageListDrag(page: urls[3], target: .init(pinned: true, index: 1))
            }
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("order-drag-rest-\(name).png")) {
                state.previewDrag = PageListDrag(page: urls[2], target: .init(pinned: false, index: 1))
            }
            #endif
        }
    }

    /// A list longer than the sidebar fades out above the bottom bar's hairline, and nothing shows
    /// under the bar; the search results do the same, and the last result, selected, scrolls in clear of the fade.
    func testRenderListsFadingIntoTheBottomBar() throws {
        guard let dir = ProcessInfo.processInfo.environment["TYPE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_SNAPSHOT_DIR to render snapshots")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let library = LibraryStore.shared, arrangement = PageArrangement.shared
        let nb = try library.createNotebook(named: "Long \(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: nb); arrangement.forgetNotebook(nb); library.refresh() }
        let word = "zq" + UUID().uuidString.prefix(6).lowercased()
        for i in 1...16 {
            let url = try library.createPage(in: nb, title: String(format: "Page %02d", i), text: "# Page \(i)\n\nAbout \(word) and more")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(i) * 600)], ofItemAtPath: url.path)
        }
        library.refresh()

        let settings = AppSettings.shared
        let savedTheme = settings.theme
        defer { settings.theme = savedTheme }
        for (name, dark, theme) in [("dark", true, PaperTheme.slate), ("light", false, PaperTheme.paper)] {
            settings.theme = theme
            let state = LibraryWindowState()
            state.notebook = nb
            let view = LibrarySidebar(state: state).environmentObject(settings).background(Color(nsColor: .windowBackgroundColor))
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("fade-list-\(name).png"))
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("fade-search-\(name).png"), settle: 1.2) {
                state.search.query = word
            }
            try snapshot(view, size: CGSize(width: 270, height: 380), dark: dark, to: dir.appendingPathComponent("fade-search-last-\(name).png"), settle: 1.2) {
                state.search.query = word
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                state.search.moveSelection(by: 100)
            }
            state.search.clear()
        }
    }
}
