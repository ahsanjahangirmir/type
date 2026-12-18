import SwiftUI
import XCTest
@testable import TypeApp

@MainActor
final class SidebarPerformanceTests: XCTestCase {
    func testOnlyTypingRollsTheWordCount() async throws {
        let controller = EditorController()
        func check(_ text: String, words: Int, rolls: Bool) async throws {
            controller.scheduleAnalysis(text)
            for _ in 0..<100 where controller.stats.words != words {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(controller.stats.words, words)
            XCTAssertEqual(controller.rollsWordCount, rolls)
        }
        try await check("one", words: 1, rolls: false)
        try await check("one two", words: 2, rolls: true)
        controller.documentWillLoad()
        controller.scheduleAnalysis("cancelled")
        try await check("another page here", words: 3, rolls: false)
        try await check("another page here now", words: 4, rolls: true)
    }

    private struct Seeded: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func makeStore() throws -> LibraryStore {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("Library", isDirectory: true)
        let bin = base.appendingPathComponent("Bin", isDirectory: true)
        let suite = "SidebarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: base)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        for folder in [root.appendingPathComponent("A"), root.appendingPathComponent("B"), bin] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let store = LibraryStore(rootURL: root)
        store.tags = PageTags(defaults: defaults)
        store.arrangement = PageArrangement(defaults: defaults)
        store.trash = { url in
            let destination = bin.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: url, to: destination)
            return destination
        }
        return store
    }

    func testDragPlacesMatchTheShippedRules() {
        var g = Seeded(s: 3), checked = 0
        for _ in 0..<4_000 {
            let n = Int.random(in: 1...14, using: &g), p = Int.random(in: 0...n, using: &g)
            let pages = (0..<n).map { PageInfo(url: URL(fileURLWithPath: "/lib/A/\($0).md"), modified: .now, heading: nil) }
            let groups = PageGroups(pinned: Array(pages.prefix(p)), rest: Array(pages.dropFirst(p)))
            let frames = RowFrames()
            for page in pages where Bool.random(using: &g) { frames.rows[page.url] = CGRect(x: 0, y: 0, width: 200, height: CGFloat(Int.random(in: 24...60, using: &g))) }
            if Bool.random(using: &g) { frames.hairline = CGRect(x: 0, y: 0, width: 200, height: 11) }
            let lists = PageListModel.Lists(all: groups, shown: groups, urls: pages.map(\.url), inUse: [], stamp: 1, items: groups.placed())
            let places = RowPlaces(lists, frames: frames)
            let layout = PageReorder.Layout(pinned: groups.pinned.map(\.url), rest: groups.rest.map(\.url), frames: frames.rows, hairline: frames.hairline)
            for _ in 0..<4 {
                let page = pages.randomElement(using: &g)!.url, y = CGFloat.random(in: -40...CGFloat(n * 50), using: &g)
                let a = PageReorder.target(for: page, at: y, in: layout), b = places.target(for: page, at: y)
                XCTAssertEqual(a, b)
                let o = PageReorder.offsets(for: page, target: a, in: layout), s = places.shift(for: page, target: a)!
                for placed in lists.items {
                    switch placed.item {
                    case .page(let q, _): XCTAssertEqual(o.rows[q.url] ?? 0, s.offset(placed.index), accuracy: 0.01)
                    case .hairline: XCTAssertEqual(o.hairline, s.offset(placed.index), accuracy: 0.01)
                    }
                }
                checked += 1
            }
        }
        XCTAssertEqual(checked, 16_000)
    }

    /// Compare with the original grouping, stable ordering and filtering after every mutation.
    func testPageListMatchesTheShippedOne() throws {
        let store = try makeStore()
        var g = Seeded(s: 11), compared = 0, wrong: [String: Int] = [:]
        let nbs = store.notebooks.map(\.url)
        for i in 0..<30 { _ = try store.createPage(in: nbs[i % 2], title: "p\(i)", text: "# Page \(Int.random(in: 0..<40, using: &g))\n") }
        let model = PageListModel()
        var notebook = nbs[0], sort = PageSort.modified, filter: PageTag? = nil, order: [URL] = []
        func shipped() -> (PageGroups, PageGroups) {
            let arranged = Set(store.arrangement.order(for: notebook))
            let sorted: [PageInfo]
            if sort == .manual {
                let names = store.arrangement.order(for: notebook)
                let rank = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                let pages = store.pages[notebook] ?? []
                let placed = pages.filter { rank[$0.url.lastPathComponent] != nil }
                    .sorted { rank[$0.url.lastPathComponent]! < rank[$1.url.lastPathComponent]! }
                let fresh = pages.filter { rank[$0.url.lastPathComponent] == nil }
                    .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                sorted = fresh + placed
            } else {
                sorted = store.pages(in: notebook, sort: sort)
            }
            let all = LibrarySidebar.grouped(sorted, sort: sort, isPinned: store.arrangement.isPinned,
                                            isArranged: { arranged.contains($0.lastPathComponent) },
                                            previous: order, renames: store.renames)
            return (all, PageGroups(pinned: LibrarySidebar.filter(all.pinned, by: filter, tags: store.tags), rest: LibrarySidebar.filter(all.rest, by: filter, tags: store.tags)))
        }
        for step in 0..<1_500 {
            let op: String
            func any() -> URL { store.pages[notebook]!.randomElement(using: &g)!.url }
            switch Int.random(in: 0..<10, using: &g) {
            case 0:
                op = "notebook"
                let next = nbs.randomElement(using: &g)!
                if next != notebook { notebook = next; order = [] }
            case 1:
                op = "sort"
                let next = PageSort.allCases.randomElement(using: &g)!
                if next != sort { sort = next; order = [] }
                if sort == .manual {
                    store.arrangement.arrange(store.pages(in: notebook, sort: .name).map(\.url), in: notebook)
                }
            case 2:
                op = "pin"
                store.arrangement.togglePin(any())
            case 3:
                op = "tag"
                store.tags.set([PageTag.allCases.randomElement(using: &g)!], for: any())
            case 4:
                op = "filter"
                filter = Bool.random(using: &g) ? PageTag.allCases.randomElement(using: &g)! : nil
            case 5:
                op = "create"
                try store.createPage(in: notebook, title: "n\(step)", text: "# New \(step)\n")
            case 6:
                op = "rename"
                try store.renamePage(any(), to: "r\(step)")
            case 7:
                op = "trash"
                let page = any()
                if (store.pages[notebook]?.count ?? 0) > 6 { try store.deletePage(page) }
            case 8:
                op = "arrange"
                if sort == .manual {
                    let urls = store.pages(in: notebook, sort: .manual).map(\.url)
                    store.arrangement.arrange(urls.shuffled(using: &g), in: notebook)
                }
            default:
                op = "edit"
                let page = store.page(for: any())
                page.text = "# Edited \(step)\n"
                page.saveNow()
                store.refresh()
            }
            let (all, shown) = shipped()
            let new = model.lists(library: store, notebook: notebook, sort: sort, filter: filter)
            if new.all.pinned != all.pinned || new.all.rest != all.rest
                || new.shown.pinned != shown.pinned || new.shown.rest != shown.rest
                || new.urls != shown.all.map(\.url) || new.inUse != store.tags.inUse(among: all.all.map(\.url)) {
                wrong[op, default: 0] += 1
            }
            let cached = model.lists(library: store, notebook: notebook, sort: sort, filter: filter)
            XCTAssertEqual(cached.stamp, new.stamp)
            order = all.all.map(\.url); compared += 1
        }
        XCTAssertEqual(compared, 1_500)
        XCTAssertEqual(wrong, [:])
    }

    func testScanPreservesPinTagAndDrop() async throws {
        let store = try makeStore()
        let notebook = try XCTUnwrap(store.notebooks.first?.url)
        let a = try store.createPage(in: notebook, title: "A")
        let b = try store.createPage(in: notebook, title: "B")
        let c = try store.createPage(in: notebook, title: "C")
        let model = PageListModel()
        let before = model.lists(library: store, notebook: notebook, sort: .name, filter: nil)
        let outside = notebook.appendingPathComponent("Outside.md")
        try Data("# Outside".utf8).write(to: outside)
        let scans = store.scanCount
        store.externalChange([outside.path])

        // Stay on the main actor until all three changes are made, before the scan can apply.
        store.arrangement.setPinned(true, b)
        store.tags.toggle(.blue, for: c)
        let drop = PageReorder.drop(c, at: .init(pinned: false, index: 0), shownPinned: [b], shownRest: [a, c],
                                    allPinned: [b], allRest: [a, c])
        store.arrangement.arrange(names: drop.order.map(\.lastPathComponent), in: notebook)
        let pending = model.lists(library: store, notebook: notebook, sort: .manual, filter: nil)
        XCTAssertEqual(before.urls, [a, b, c])
        XCTAssertEqual(pending.urls, [b, c, a])
        for _ in 0..<200 where store.scanCount == scans {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.scanCount, scans + 1)
        let after = model.lists(library: store, notebook: notebook, sort: .manual, filter: nil)
        XCTAssertEqual(after.shown.pinned.map(\.url), [b])
        XCTAssertEqual(after.shown.rest.map(\.url), [outside, c, a])
        XCTAssertEqual(store.arrangement.order(for: notebook), ["B.md", "C.md", "A.md"])
        XCTAssertEqual(store.tags.tags(for: c), [.blue])
        XCTAssertEqual(after.inUse, [.blue])
    }

    func testDrawingRetiredSelectionDoesNotReopenTrashedPage() throws {
        let store = try makeStore()
        let notebook = try XCTUnwrap(store.notebooks.first?.url)
        let url = try store.createPage(in: notebook, title: "Selected")
        let state = LibraryWindowState(library: store)
        state.notebook = notebook
        let model = PageListModel()
        let stale = model.lists(library: store, notebook: notebook, sort: .name, filter: nil)
        // Capture the outgoing selection directly. Setting state.page also opens it in
        // WindowNavigation's shared store, independently of this test's private library.
        let original = store.page(for: url)
        try store.deletePage(url)
        XCTAssertNil(store.openModel(for: url))
        XCTAssertNil(LibraryStore.shared.openModel(for: url))
        XCTAssertTrue(model.lists(library: store, notebook: notebook, sort: .name, filter: nil).urls.isEmpty)

        // SwiftUI can still draw the outgoing list while the selection transitions.
        let frames = RowFrames()
        let view = RetiredList(stale: stale, state: state, original: original, frames: frames, tags: store.tags)
        let host = NSHostingView(rootView: view.environmentObject(AppSettings.shared))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        XCTAssertNotNil(frames.rows[url])
        XCTAssertTrue(original.isDeleted)
        XCTAssertNil(store.openModel(for: url))
        XCTAssertNil(LibraryStore.shared.openModel(for: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    private struct RetiredList: View {
        let stale: PageListModel.Lists
        let state: LibraryWindowState
        let original: PageModel
        let frames: RowFrames
        let tags: PageTags
        @Namespace private var selection

        var body: some View {
            PageListView(lists: stale, rows: RowState(), frames: frames, fit: ListFit(), state: state,
                         selected: original.url, live: original, renaming: nil, tags: tags,
                         tint: .blue, selectionSpace: selection, autoscroll: { _ in },
                         commit: { _, _ in }, select: { _ in })
        }
    }
}
