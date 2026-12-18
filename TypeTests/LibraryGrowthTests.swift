import CoreServices
import XCTest
@testable import TypeApp

@MainActor
final class LibraryGrowthTests: XCTestCase {
    private let fm = FileManager.default

    private func makeStore(watch: Bool = false) throws -> LibraryStore {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bin = root.appendingPathComponent(".bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let suite = "growth-\(UUID().uuidString)"
        addTeardownBlock {
            try FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = LibraryStore(rootURL: root, watch: watch)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store.tags = PageTags(defaults: defaults)
        store.arrangement = PageArrangement(defaults: defaults)
        store.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        try store.createNotebook(named: "A")
        return store
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !ready(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ready())
    }

    func testRenamingOnlyTheCaseShowsThePageOnce() throws {
        let store = try makeStore(), nb = store.notebooks[0].url
        let url = try store.createPage(in: nb, title: "meeting notes")
        let model = store.page(for: url)
        let scans = store.scanCount
        let new = try store.renamePage(url, to: "Meeting Notes")
        XCTAssertEqual(store.scanCount, scans + 1)
        XCTAssertEqual(store.pages[nb]?.map(\.name), ["Meeting Notes.md"])
        XCTAssertTrue(store.page(for: new) === model)
        if fm.fileExists(atPath: url.path) { XCTAssertTrue(store.page(for: url) === model) }
        XCTAssertEqual(store.openModelsByURL.count, 1)
        let original = try store.renamePage(new, to: "meeting notes")
        XCTAssertTrue(store.page(for: original) === model)
        XCTAssertEqual(store.pages[nb]?.map(\.name), ["meeting notes.md"])
    }

    func testRenamingOnlyTheAccentsFormShowsThePageOnce() throws {
        let store = try makeStore(), nb = store.notebooks[0].url
        let url = try store.createPage(in: nb, title: "Café")
        let model = store.page(for: url)
        let dest = try store.renamePage(url, to: "Cafe\u{301}")
        XCTAssertTrue(store.page(for: dest) === model)
        // Swift treats canonical equivalents as the same title. Also deliver the
        // other spelling directly, as a file event or a window can do.
        store.refresh(changed: [nb.appendingPathComponent("Cafe\u{301}.md")])
        XCTAssertEqual(store.pages[nb]?.map(\.name), ["Café.md"])
        XCTAssertEqual(store.notebooks[0].pageCount, 1)
    }

    private struct Seeded: RandomNumberGenerator {
        var seed: UInt64 = 7
        mutating func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed
        }
    }

    func testListingMatchesTheFoldersThroughRandomChanges() async throws {
        let store = try makeStore()
        try store.createNotebook(named: "B")
        try store.createNotebook(named: "C")
        var rng = Seeded(), bin: [(URL, URL)] = []
        let names = ["foo", "Foo", "Café", "Cafe\u{301}", "x/y: z", "a.b", ".hidden", "notes", "Bar"]
        for step in 0..<900 {
            let nb = store.notebooks.randomElement(using: &rng)!.url
            let rows = store.notebooks.flatMap { store.pages[$0.url] ?? [] }
            let page = try rows.randomElement(using: &rng)?.url ?? store.createPage(in: nb)
            let name = names.randomElement(using: &rng)!
            let op = Int.random(in: 0..<12, using: &rng)
            switch op {
            case 2, 3:
                try store.renamePage(page, to: name)
            case 4:
                try store.movePage(page, to: nb)
            case 5:
                try store.duplicatePage(page)
            case 6:
                bin.append((try XCTUnwrap(store.deletePage(page)), page))
            case 7 where !bin.isEmpty:
                let (trash, original) = bin.removeLast()
                try store.restorePage(from: trash, to: original)
            case 8:
                let model = store.page(for: page)
                model.text = "# Edit \(step)\n"
                model.saveNow()
                store.refresh(changed: [model.url])
            case 9:
                let file = nb.appendingPathComponent("outside\(step % 5).txt")
                try Data("# Outside \(step)\n".utf8).write(to: file, options: .atomic)
                store.externalChange([file.path])
            case 10:
                try fm.removeItem(at: page)
                store.externalChange([page.path])
            case 11:
                let dest = store.rootURL.appendingPathComponent("Notebook \(step)", isDirectory: true)
                try fm.moveItem(at: nb, to: dest)
                bin = bin.map { trash, old in
                    (trash, old.deletingLastPathComponent().standardizedFileURL == nb ? dest.appendingPathComponent(old.lastPathComponent) : old)
                }
                store.externalChange([nb.path, dest.path])
            default:
                try store.createPage(in: nb, title: name, text: "# Created \(step)\n")
            }
            try await waitUntil { !store.scanning }
            let dirs = try fm.contentsOfDirectory(at: store.rootURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            XCTAssertEqual(Set(dirs.map(\.standardizedFileURL)), Set(store.pages.keys), "step \(step)")
            for dir in dirs {
                let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                let expected = files.map { $0.lastPathComponent + "|" + (LibraryStore.heading(of: $0) ?? "") }.sorted()
                let actual = store.pages[dir.standardizedFileURL]?.map { $0.name + "|" + ($0.heading ?? "") }.sorted()
                XCTAssertEqual(actual, expected, "step \(step), operation \(op)")
                XCTAssertEqual(store.notebooks.first { $0.url == dir.standardizedFileURL }?.pageCount, files.count)
            }
        }
    }

    func testHeadingReaderMatchesShippedForInvalidUTF8AndFrontMatter() throws {
        let store = try makeStore()
        let file = store.notebooks[0].url.appendingPathComponent("test.md")
        let cases = [
            Data("# Simple title\n".utf8) + Data([0xff]),
            Data("# Broken ".utf8) + Data([0xff, 0xfe, 10]),
            Data("# Truncated ".utf8) + Data([0xe2, 0x82]),
            Data(("# " + String(repeating: "a", count: 4093) + "日\n").utf8),
            Data(("---\n# Wrong\n" + String(repeating: "key: value\n", count: 9000) + "---\n# **Right**\n").utf8),
            Data("~~~\n# Wrong\n~~~\n# Right\n".utf8)
        ]
        for data in cases {
            try data.write(to: file)
            XCTAssertEqual(FolderListing.heading(of: file), LibraryStore.heading(of: file))
        }
    }

    func testWatcherMustScanSubDirsTriggersFullScan() async throws {
        let store = try makeStore()
        let watcher = DirectoryWatcher(url: store.rootURL.appendingPathComponent(".bin")) { paths, full in
            store.externalChange(paths, mustScan: full)
        }
        let file = store.notebooks[0].url.appendingPathComponent("missed.md")
        for flag in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                     kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagRootChanged] {
            let count = store.scanCount
            try Data("# Change \(flag)\n".utf8).write(to: file)
            [FSEventStreamEventFlags(flag)].withUnsafeBufferPointer { watcher.fire([], flags: $0) }
            [FSEventStreamEventFlags(0)].withUnsafeBufferPointer { watcher.fire([], flags: $0) }
            try await waitUntil { store.scanCount > count }
            XCTAssertEqual(store.pages.values.first?.first?.heading, "Change \(flag)")
        }
        withExtendedLifetime(watcher) {}
    }

    func testOutsideChangeBurstCoalescesScans() async throws {
        let store = try makeStore(), nb = store.notebooks[0].url
        let files = (0..<200).map { nb.appendingPathComponent("page\($0).md") }
        for file in files { try Data("# Before\n".utf8).write(to: file) }
        store.refresh()
        let before = store.backgroundScanCount
        for (index, file) in files.enumerated() {
            try Data("# After \(index)\n".utf8).write(to: file, options: .atomic)
            store.externalChange([file.path])
        }
        try store.createPage(in: nb, title: "Local", text: "# Local\n")
        try await waitUntil { !store.scanning }
        XCTAssertEqual(store.backgroundScanCount - before, 2)
        XCTAssertEqual(Set(store.pages[nb]!.map(\.title)), Set((0..<200).map { "After \($0)" } + ["Local"]))
    }

    func testWatcherFiresDuringSteadyOutsideChanges() async throws {
        let store = try makeStore(watch: true), nb = store.notebooks[0].url
        let open = try store.createPage(in: nb, title: "One", text: "# One\n")
        let page = store.page(for: open)
        // Drain initial creation events so the open page's mtime is distinct from later writes.
        try await Task.sleep(for: .milliseconds(1500))

        let start = Date()
        var pageUpdatedAt: TimeInterval?
        var listUpdatedAt: TimeInterval?
        var step = 0
        while Date().timeIntervalSince(start) < 5 {
            try Data("# Sync \(step)\n".utf8).write(to: nb.appendingPathComponent("sync\(step % 40).md"), options: .atomic)
            if step == 2 {
                try Data("# One\n\noutside\n".utf8).write(to: open, options: .atomic)
            }
            step += 1
            try await Task.sleep(for: .milliseconds(150))
            if pageUpdatedAt == nil, page.text.contains("outside") {
                pageUpdatedAt = Date().timeIntervalSince(start)
            }
            if listUpdatedAt == nil, (store.pages[nb]?.count ?? 0) > 1 {
                listUpdatedAt = Date().timeIntervalSince(start)
            }
            if pageUpdatedAt != nil && listUpdatedAt != nil { break }
        }
        XCTAssertNotNil(pageUpdatedAt, "open page did not reload while external sync stream was active")
        XCTAssertNotNil(listUpdatedAt, "sidebar listing did not update while external sync stream was active")
        if let pageUpdatedAt {
            XCTAssertLessThan(pageUpdatedAt, 3.0, "open page took too long to reload under steady stream")
        }
        if let listUpdatedAt {
            XCTAssertLessThan(listUpdatedAt, 3.0, "sidebar listing took too long to update under steady stream")
        }
    }

    func testBackgroundRenameLinkSearchFindsExactSameLinksAndIgnoresStaleCallback() async throws {
        let store = LibraryStore.shared, directory = PageDirectory.shared
        let tag = UUID().uuidString
        let nb = try store.createNotebook(named: tag)
        defer {
            try? fm.removeItem(at: nb)
            store.refresh()
        }
        let old = "Old \(tag)", new = "New \(tag)"
        let url = try store.createPage(in: nb, title: new, text: "# \(new)\n")
        let model = store.page(for: url)
        try store.createPage(in: nb, title: "Disk", text: "[[\(old)]] [[\(old)#Part|alias]] \n`[[\(old)]]`")
        let live = store.page(for: try store.createPage(in: nb, title: "Live"))
        live.text = "[[\(old)]]"
        defer { live.saveNow() }
        directory.rebuild()
        let page = try XCTUnwrap(directory.page(for: url))
        let expected = PageLinks.links(to: page, titled: old, in: PageDirectory.read(directory.pendingDocuments()),
                                       pages: directory.pages, notebookOrder: directory.notebookOrder)
            .map { RenamePrompt.Change(page: $0.0.page, count: $0.1.count) }
        let state = LibraryWindowState(), editor = EditorController()
        state.editor = editor
        state.navigation.offerLinkUpdate(for: model, from: old)
        try await waitUntil { editor.navigation.renamePrompt != nil }
        let prompt = try XCTUnwrap(editor.navigation.renamePrompt)
        XCTAssertEqual(prompt.changes, expected)
        XCTAssertEqual(prompt.linkCount, 3)
        state.navigation.dismissRename()
        model.setHeading("Renamed again")
        state.navigation.presentLinkUpdate(for: model, page: page, from: old, changes: expected)
        XCTAssertNil(editor.navigation.renamePrompt)
        model.setHeading(new)
        model.saveNow()
        try fm.removeItem(at: url)
        state.navigation.presentLinkUpdate(for: model, page: page, from: old, changes: expected)
        XCTAssertNil(editor.navigation.renamePrompt)
    }
}
