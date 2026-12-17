import XCTest
import SwiftUI
@testable import TypeApp

/// View state per page: kept by file path (not memory address), moved on rename/move,
/// and cleared before resetting the caret when leaving a zoomed page (E5, R2, N1).
@MainActor
final class ViewStateTests: XCTestCase {
    private var dirs: [URL] = []
    private var windows: [NSWindow] = []
    private var originalTrash: ((URL) throws -> URL?)?

    override func setUp() {
        super.setUp()
        let s = AppSettings.shared
        s.smartQuotes = false
        s.smartDashes = false
        s.smartEllipses = false
        s.smartArrows = false
        s.autoCapitalize = false
        s.typingSounds = false
        originalTrash = LibraryStore.shared.trash
    }

    override func tearDown() {
        for w in windows {
            w.contentView = nil
            w.close()
        }
        windows = []
        if let originalTrash { LibraryStore.shared.trash = originalTrash }
        originalTrash = nil
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
        LibraryStore.shared.refresh()
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 2.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func readFile(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "<gone>"
    }

    private func makeNotebook(prefix: String = "00-ViewState") throws -> URL {
        let lib = LibraryStore.shared
        XCTAssertFalse(lib.rootURL.path.contains("/Documents/"), "tests must never touch ~/Documents/Type")
        guard !lib.rootURL.path.contains("/Documents/") else { throw CocoaError(.fileNoSuchFile) }
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("vs-bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        dirs.append(bin)
        lib.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let nb = try lib.createNotebook(named: "\(prefix)-\(UUID().uuidString.prefix(6))")
        dirs.append(nb)
        return nb
    }

    private func findTextView(in view: NSView) -> TypeTextView? {
        if let tv = view as? TypeTextView { return tv }
        for sub in view.subviews {
            if let found = findTextView(in: sub) { return found }
        }
        return nil
    }

    /// Opens a real `LibraryWindow` at 1 % opacity, non-interactive and never key.
    private func openWindow(notebook: URL, page: URL) throws -> (LibraryWindowState, EditorController) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0.01
        w.ignoresMouseEvents = true
        w.contentView = NSHostingView(rootView: LibraryWindow().environmentObject(AppSettings.shared))
        w.layoutIfNeeded()
        windows.append(w)
        spin(until: { w.contentView.flatMap(self.findTextView(in:)) != nil }, timeout: 3.0)
        spin(0.25)
        let tv = try XCTUnwrap(w.contentView.flatMap(findTextView(in:)), "LibraryWindow did not mount TypeTextView")
        let coordinator = try XCTUnwrap(tv.delegate as? EditorTextView.Coordinator)
        let controller = coordinator.parent.controller
        let state = try XCTUnwrap(controller.navigation.window?.state)
        state.notebook = notebook
        state.page = page
        spin(until: {
            state.model?.url.standardizedFileURL == page.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.25)
        return (state, controller)
    }

    private func pageBody(_ name: String, paragraphs: Int = 25) -> String {
        "# \(name)\n\n## Part\n\n- item\n    - child\n- more\n\n"
            + String(repeating: "Some words in a line.\n\n", count: paragraphs)
            + "## Last\n\nend\n"
    }

    private func switchTo(_ url: URL, state: LibraryWindowState, controller: EditorController, wait: TimeInterval = 0.15) {
        state.page = url
        spin(until: {
            state.model?.url.standardizedFileURL == url.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        if wait > 0 { spin(wait) }
    }

    // MARK: 1. Reused memory address (E5, R2) — all four cases deterministically

    /// Deterministically tests all four reused-address hazards (folds, zoom, caret, parked diagram editor):
    /// view state must be filed under the page's standardized file URL, never `ObjectIdentifier(page)`.
    func testViewStateKeyedByFileURLNotMemoryAddress() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        // Same-length titles ("Alpha" / "Bravo") so fold and zoom offsets align on both pages.
        let a = try lib.createPage(in: nb, title: "Alpha", text: pageBody("Alpha"))
        let b = try lib.createPage(in: nb, title: "Bravo", text: pageBody("Bravo"))
        let short = try lib.createPage(in: nb, title: "Gamma", text: "# Gamma\n\nother words\n")
        let between = try lib.createPage(in: nb, title: "Between", text: "# Between\n")
        let (state, controller) = try openWindow(notebook: nb, page: between)

        /// Leaves `from` in the prepared state, switches through `between` (saving `from`'s view state),
        /// verifies the saved key is the standardized file URL (not `ObjectIdentifier`), hands any
        /// `ObjectIdentifier`-keyed entry to `to` (as the allocator does on address reuse), and opens `to`.
        func leaveAndSimulateReuse(from: URL, to: URL, label: String, prepare: (TypeTextView, NSString) -> Void) throws -> TypeTextView {
            controller.viewStates = [:]
            switchTo(from, state: state, controller: controller, wait: 0.2)
            let tv = try XCTUnwrap(controller.textView)
            prepare(tv, tv.string as NSString)
            spin(0.35)
            let oldAddressKey = AnyHashable(ObjectIdentifier(try XCTUnwrap(state.model)))
            let oldURLKey = AnyHashable(from.standardizedFileURL)

            switchTo(between, state: state, controller: controller, wait: 0.2)
            XCTAssertNil(controller.viewStates[oldAddressKey],
                         "\(label): view state must NOT be keyed by PageModel ObjectIdentifier")
            XCTAssertNotNil(controller.viewStates[oldURLKey],
                            "\(label): view state must be keyed by standardized file URL")

            // If shipped code saved under ObjectIdentifier, hand it to `to`'s model to simulate address reuse.
            let nextModel = lib.page(for: to)
            if let leaked = controller.viewStates[oldAddressKey] {
                controller.viewStates[AnyHashable(ObjectIdentifier(nextModel))] = leaked
            }
            switchTo(to, state: state, controller: controller, wait: 0.2)
            withExtendedLifetime(nextModel) {}
            return try XCTUnwrap(controller.textView)
        }

        // Case 1: Folds
        let bBefore = readFile(b)
        var tv = try leaveAndSimulateReuse(from: a, to: b, label: "folds") { tv, ns in
            tv.fold(ns.range(of: "- item").location)
        }
        XCTAssertTrue(tv.outlining.folds.isEmpty, "page Bravo must not inherit Alpha's folds")

        // Case 2: Zoom
        tv = try leaveAndSimulateReuse(from: a, to: b, label: "zoom") { tv, ns in
            tv.setSelectedRange(NSRange(location: ns.range(of: "end").location, length: 0))
            tv.zoomIntoSectionAtCaret()
        }
        XCTAssertNil(tv.outlining.zoom, "page Bravo must not inherit Alpha's zoom")
        XCTAssertLessThanOrEqual(tv.selectedRange().location, 2, "page Bravo must open at the top")

        // Case 3: Caret
        tv = try leaveAndSimulateReuse(from: a, to: b, label: "caret") { tv, ns in
            tv.setSelectedRange(NSRange(location: ns.range(of: "end").location, length: 0))
        }
        XCTAssertLessThanOrEqual(tv.selectedRange().location, 2, "page Bravo must not inherit Alpha's caret position")

        // Case 4: Parked diagram editor (the data-corruption case: Done must never write into Bravo's file)
        tv = try leaveAndSimulateReuse(from: short, to: b, label: "diagram") { _, ns in
            controller.newDiagram(at: ns.length, code: "graph TD; A-->B")
        }
        XCTAssertNil(controller.diagramEditor, "page Bravo must not open with Gamma's unfinished diagram editor")
        if controller.diagramEditor != nil {
            _ = controller.finishDiagram(code: "graph TD; A-->B")
            spin(0.15)
            lib.saveAll()
        }
        XCTAssertEqual(readFile(b), bBefore, "Gamma's unfinished diagram must never be written into Bravo's file")
    }

    /// Multi-page tour across 200 fresh pages (without manual state injection):
    /// no never-visited page may open with folds, zoom, or a displaced caret.
    func testNewlyOpenedPagesStartFresh() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        var pages: [URL] = []
        for i in 0..<200 {
            pages.append(try lib.createPage(in: nb, title: "P\(i)", text: pageBody("P\(i)", paragraphs: 40)))
        }
        let (state, controller) = try openWindow(notebook: nb, page: pages[0])
        var folded = 0, zoomed = 0, caret = 0, opened = 0
        var seen: [ObjectIdentifier: URL] = [:], reused = 0

        for (i, url) in pages.dropFirst().enumerated() {
            state.page = url
            spin(0.08)
            let tv = try XCTUnwrap(controller.textView)
            let ns = tv.string as NSString
            opened += 1
            if let m = state.model {
                if seen[ObjectIdentifier(m)] != nil { reused += 1 }
                seen[ObjectIdentifier(m)] = url
            }
            if !tv.outlining.folds.isEmpty { folded += 1 }
            if tv.outlining.zoom != nil { zoomed += 1 }
            if tv.selectedRange().location > 20 { caret += 1 }

            // Leave the page folded or zoomed, with the caret far down.
            if i % 2 == 0 {
                tv.fold(ns.range(of: "- item").location)
                tv.setSelectedRange(NSRange(location: ns.range(of: "## Last").location, length: 0))
            } else {
                tv.setSelectedRange(NSRange(location: ns.range(of: "## Last").location + 3, length: 0))
                tv.zoomIntoSectionAtCaret()
            }
            spin(0.04)
        }
        print("ViewStateTests newlyOpened: opened=\(opened) reused=\(reused) folded=\(folded) zoomed=\(zoomed) caret=\(caret)")
        XCTAssertEqual(folded + zoomed + caret, 0,
                       "fresh pages leaked state (folded=\(folded), zoomed=\(zoomed), caret=\(caret), reused=\(reused))")
    }

    /// Leaving an unfinished diagram editor open on one page must never pop up on another
    /// newly opened page (and pressing Done must never write into the wrong file), while
    /// returning to the original page reopens its own parked draft.
    func testADiagramStartedOnOnePageNeverLandsOnAnother() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        var pages: [URL] = []
        for i in 0..<60 {
            pages.append(try lib.createPage(in: nb, title: "D\(i)", text: "# D\(i)\n\nwords \(i)\n"))
        }
        let (state, controller) = try openWindow(notebook: nb, page: pages[0])
        var wrong = 0, changed = 0, opened = 0
        var seen: [ObjectIdentifier: URL] = [:], reused = 0

        for url in pages.dropFirst() {
            state.page = url
            spin(0.1)
            opened += 1
            if let m = state.model {
                if seen[ObjectIdentifier(m)] != nil { reused += 1 }
                seen[ObjectIdentifier(m)] = url
            }
            if controller.diagramEditor != nil {
                wrong += 1
                let before = readFile(url)
                _ = controller.finishDiagram(code: "graph TD; SECRET-->B")
                spin(0.05)
                lib.saveAll()
                if readFile(url) != before { changed += 1 }
            }
            let tv = try XCTUnwrap(controller.textView)
            controller.newDiagram(at: (tv.string as NSString).length, code: "graph TD; SECRET-->B")
            spin(0.03)
        }
        print("ViewStateTests diagramTour: opened=\(opened) reused=\(reused) wrong=\(wrong) changed=\(changed)")
        XCTAssertEqual(wrong, 0, "another page's diagram editor appeared on \(wrong) fresh page(s)")
        XCTAssertEqual(changed, 0, "Done wrote a diagram into \(changed) wrong file(s)")

        // Returning to a page that actually started a diagram reopens its parked editor.
        switchTo(pages[1], state: state, controller: controller, wait: 0.15)
        XCTAssertNotNil(controller.diagramEditor, "returning to the originating page should reopen its parked diagram editor")
    }

    // MARK: 2. Leaving a zoomed page (N1)

    /// Leaving a zoomed page and opening the next page must place the caret at the top,
    /// not clamped down into the previous page's zoomed section.
    func testLeavingAZoomedPageOpensNextPageAtTop() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        var pages: [URL] = []
        for i in 0..<24 {
            pages.append(try lib.createPage(in: nb, title: "Z\(i)", text: pageBody("Z\(i)", paragraphs: 40)))
        }
        let (state, controller) = try openWindow(notebook: nb, page: pages[0])
        var totalMoved = 0
        var totalOpened = 0

        for wait in [0.05, 0.2, 0.7] {
            var moved = 0, opened = 0
            for url in pages where url != state.page {
                // Clear saved view state so address reuse cannot confound N1.
                controller.viewStates = [:]
                state.page = url
                spin(0.12)
                opened += 1
                let tv = try XCTUnwrap(controller.textView)
                let ns = tv.string as NSString
                if tv.selectedRange().location > 20 { moved += 1 }
                tv.setSelectedRange(NSRange(location: ns.range(of: "## Last").location + 3, length: 0))
                tv.zoomIntoSectionAtCaret()
                spin(wait)
            }
            print("ViewStateTests N1 (wait \(wait)s): moved=\(moved) of \(opened)")
            totalMoved += moved
            totalOpened += opened
        }
        XCTAssertEqual(totalMoved, 0, "leaving a zoomed page displaced the next page's caret in \(totalMoved) of \(totalOpened) switches")
    }

    // MARK: 3. Rename, move, and history preservation

    /// Renaming the currently open page must keep its `PageModel` (no document switch),
    /// its folds, its caret, and its undo stack, and migrate its view state key to the new URL.
    func testRenamingActivePageKeepsPlaceAndUndoWithoutDocumentSwitch() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        let a = try lib.createPage(in: nb, title: "Active", text: pageBody("Active"))
        let b = try lib.createPage(in: nb, title: "Other", text: pageBody("Other"))
        let (state, controller) = try openWindow(notebook: nb, page: a)

        let tvBefore = try XCTUnwrap(controller.textView)
        let modelBefore = try XCTUnwrap(state.model)
        let ns = tvBefore.string as NSString
        let foldAnchor = ns.range(of: "- item").location
        tvBefore.fold(foldAnchor, animated: false)
        spin(0.15)
        XCTAssertTrue(tvBefore.outlining.folds.contains(foldAnchor), "precondition: fold applied")

        // Type something at the end in its own undo group so the page's undo stack has a prior entry.
        tvBefore.setSelectedRange(NSRange(location: (tvBefore.string as NSString).length, length: 0))
        tvBefore.insertText("tail", replacementRange: NSRange(location: NSNotFound, length: 0))
        tvBefore.breakUndoCoalescing()
        if modelBefore.undoManager.groupingLevel > 0 { modelBefore.undoManager.endUndoGrouping() }
        XCTAssertTrue(modelBefore.undoManager.canUndo)

        // Rename the active page from the sidebar in its own undo group.
        modelBefore.undoManager.beginUndoGrouping()
        state.rename(a, to: "Active Renamed", isNotebook: false)
        modelBefore.undoManager.endUndoGrouping()
        spin(0.25)

        let renamedURL = try XCTUnwrap(state.page)
        XCTAssertEqual(renamedURL.deletingPathExtension().lastPathComponent, "Active Renamed")
        XCTAssertTrue(state.model === modelBefore, "renaming the open page must keep the same PageModel (no switchDocument)")
        XCTAssertTrue(controller.textView === tvBefore)
        XCTAssertFalse(tvBefore.outlining.folds.isEmpty, "folds must survive renaming the active page")
        XCTAssertTrue(modelBefore.undoManager.canUndo, "undo stack must survive renaming the active page")

        // Undo reverts the rename heading edit while preserving the earlier typed text.
        modelBefore.undoManager.undo()
        spin(0.15)
        XCTAssertTrue(tvBefore.string.hasPrefix("# Active\n"), "first undo reverts the rename heading edit")
        XCTAssertTrue(tvBefore.string.hasSuffix("tail"), "earlier typing remains intact on the undo stack")
        // Redo so the file heading matches "Active Renamed" before leaving.
        modelBefore.undoManager.redo()
        spin(0.15)
        let expectedFolds = tvBefore.outlining.folds
        let lastLoc = (tvBefore.string as NSString).range(of: "end").location
        tvBefore.setSelectedRange(NSRange(location: lastLoc, length: 0))
        let expectedCaret = tvBefore.selectedRange().location
        spin(0.1)

        // Switch away and come back: view state must be stored under the renamed URL, not the old URL.
        switchTo(b, state: state, controller: controller, wait: 0.2)
        XCTAssertNil(controller.viewStates[AnyHashable(a.standardizedFileURL)], "no stale view state at old URL")
        XCTAssertNotNil(controller.viewStates[AnyHashable(renamedURL.standardizedFileURL)], "view state saved at new URL")

        switchTo(renamedURL, state: state, controller: controller, wait: 0.2)
        let tvAfter = try XCTUnwrap(controller.textView)
        XCTAssertEqual(tvAfter.outlining.folds, expectedFolds, "folds restored when returning to renamed page")
        XCTAssertEqual(tvAfter.selectedRange().location, expectedCaret, "caret restored when returning to renamed page")
    }

    /// Renaming or moving an inactive previously-visited page, renaming its notebook,
    /// or renaming via heading edit on leave must all preserve its saved view state.
    func testRenamingOrMovingInactivePageKeepsSavedViewState() throws {
        let lib = LibraryStore.shared
        let nb1 = try makeNotebook(prefix: "00-VS-One")
        let nb2 = try makeNotebook(prefix: "01-VS-Two")
        let a = try lib.createPage(in: nb1, title: "Parked", text: pageBody("Parked"))
        let b = try lib.createPage(in: nb1, title: "Stay", text: pageBody("Stay"))
        let c = try lib.createPage(in: nb1, title: "EditHeading", text: pageBody("EditHeading"))
        let (state, controller) = try openWindow(notebook: nb1, page: a)

        // 1. Park page A with a fold and caret inside the body, then switch to B.
        let tv = try XCTUnwrap(controller.textView)
        let nsA = tv.string as NSString
        let foldAnchor = nsA.range(of: "- item").location
        tv.fold(foldAnchor, animated: false)
        tv.setSelectedRange(NSRange(location: nsA.range(of: "Some words in a line.").location + 180, length: 0))
        let caretLoc = tv.selectedRange().location
        spin(0.2)
        switchTo(b, state: state, controller: controller, wait: 0.2)

        // 2. Rename inactive page A while staying on B.
        state.rename(a, to: "Stored", isNotebook: false)
        spin(0.25)
        let renamedA = nb1.appendingPathComponent("Stored.md").standardizedFileURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedA.path))
        XCTAssertNil(controller.viewStates[AnyHashable(a.standardizedFileURL)], "old key removed after inactive rename")
        XCTAssertNotNil(controller.viewStates[AnyHashable(renamedA)], "view state migrated to renamed key")

        switchTo(renamedA, state: state, controller: controller, wait: 0.2)
        XCTAssertFalse(tv.outlining.folds.isEmpty, "folds survive inactive rename")
        XCTAssertEqual(tv.selectedRange().location, caretLoc, "caret survives inactive rename")

        // 3. Move inactive page to another notebook while staying on B.
        switchTo(b, state: state, controller: controller, wait: 0.2)
        state.move(renamedA, to: nb2)
        spin(0.25)
        let movedA = nb2.appendingPathComponent("Stored.md").standardizedFileURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedA.path))
        XCTAssertNil(controller.viewStates[AnyHashable(renamedA)], "old key removed after inactive move")
        XCTAssertNotNil(controller.viewStates[AnyHashable(movedA)], "view state migrated after inactive move")

        // 4. Rename the notebook holding the inactive page while staying on B in nb1.
        let renamedNB2Name = "01-VS-Two-Moved-\(UUID().uuidString.prefix(4))"
        state.rename(nb2, to: renamedNB2Name, isNotebook: true)
        spin(0.25)
        let renamedNB2 = nb2.deletingLastPathComponent().appendingPathComponent(renamedNB2Name, isDirectory: true).standardizedFileURL
        dirs.append(renamedNB2)
        let movedWithNB = renamedNB2.appendingPathComponent("Stored.md").standardizedFileURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedWithNB.path))
        XCTAssertNil(controller.viewStates[AnyHashable(movedA)], "old notebook path key removed")
        XCTAssertNotNil(controller.viewStates[AnyHashable(movedWithNB)], "view state migrated across notebook rename")

        state.notebook = renamedNB2
        switchTo(movedWithNB, state: state, controller: controller, wait: 0.2)
        XCTAssertFalse(tv.outlining.folds.isEmpty, "folds survive move and notebook rename")
        XCTAssertEqual(tv.selectedRange().location, caretLoc, "caret survives move and notebook rename")

        // 5. Edit heading of active page C, then leave it so syncFileName renames the file on leave.
        state.notebook = nb1
        switchTo(c, state: state, controller: controller, wait: 0.2)
        let nsC = tv.string as NSString
        let cFold = nsC.range(of: "- item").location
        tv.fold(cFold, animated: false)
        let headingRange = nsC.range(of: "# EditHeading")
        _ = tv.replaceUndoably(headingRange, with: "# Heading Changed On Leave")
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "end").location, length: 0))
        let cCaret = tv.selectedRange().location
        spin(0.15)

        switchTo(b, state: state, controller: controller, wait: 0.3)
        let renamedC = nb1.appendingPathComponent("Heading Changed On Leave.md").standardizedFileURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedC.path))
        XCTAssertNil(controller.viewStates[AnyHashable(c.standardizedFileURL)], "old key removed when renamed on leave")
        XCTAssertNotNil(controller.viewStates[AnyHashable(renamedC)], "view state filed under new name after rename on leave")

        switchTo(renamedC, state: state, controller: controller, wait: 0.2)
        XCTAssertFalse(tv.outlining.folds.isEmpty, "folds survive heading-edit rename on leave")
        XCTAssertEqual(tv.selectedRange().location, cCaret, "caret survives heading-edit rename on leave")
    }

    /// Back and Forward restore the history entry's caret and scroll position while keeping
    /// the page's own folds and zoom, and never introduce `ObjectIdentifier` keys into `viewStates`.
    func testBackAndForwardRestoreCaretAndScrollWhileKeepingFoldsAndZoom() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook()
        let a = try lib.createPage(in: nb, title: "HistoryA", text: pageBody("HistoryA", paragraphs: 60))
        let b = try lib.createPage(in: nb, title: "HistoryB", text: pageBody("HistoryB", paragraphs: 30))
        let (state, controller) = try openWindow(notebook: nb, page: a)

        let tv = try XCTUnwrap(controller.textView)
        let scroll = try XCTUnwrap(tv.enclosingScrollView)
        let nsA = tv.string as NSString
        let foldAnchor = nsA.range(of: "- item").location
        tv.fold(foldAnchor, animated: false)
        tv.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: nsA.length))
        tv.setSelectedRange(NSRange(location: nsA.range(of: "end").location, length: 0))
        let caretA = tv.selectedRange().location
        let targetScrollA: CGFloat = 320
        scroll.contentView.scroll(to: NSPoint(x: 0, y: targetScrollA))
        scroll.reflectScrolledClipView(scroll.contentView)
        spin(0.2)
        let scrollA = scroll.contentView.bounds.origin.y
        XCTAssertEqual(scrollA, targetScrollA, accuracy: 20, "precondition: page A is scrolled down")

        // Leave A for B (pushes A onto Back history).
        switchTo(b, state: state, controller: controller, wait: 0.2)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "end").location, length: 0))
        let caretB = tv.selectedRange().location
        spin(0.15)
        XCTAssertTrue(state.navigation.canGoBack)

        // Go Back to A: folds, caret, and scroll must all return, and viewStates must only contain URL keys.
        state.navigation.goBack()
        spin(until: {
            state.page?.standardizedFileURL == a.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.25)

        XCTAssertEqual(state.page?.standardizedFileURL, a.standardizedFileURL)
        XCTAssertTrue(tv.outlining.folds.contains(foldAnchor), "Back keeps page A's folds")
        XCTAssertEqual(tv.selectedRange().location, caretA, "Back restores page A's caret")
        let restoredScrollA = scroll.contentView.bounds.origin.y
        XCTAssertEqual(restoredScrollA, scrollA, accuracy: 20, "Back restores page A's scroll position")
        for key in controller.viewStates.keys {
            XCTAssertFalse(key.base is ObjectIdentifier, "viewStates must never store ObjectIdentifier keys (found \(key))")
        }

        // Go Forward to B: returns to B's caret.
        XCTAssertTrue(state.navigation.canGoForward)
        state.navigation.goForward()
        spin(until: {
            state.page?.standardizedFileURL == b.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.25)
        XCTAssertEqual(state.page?.standardizedFileURL, b.standardizedFileURL)
        XCTAssertEqual(tv.selectedRange().location, caretB, "Forward restores page B's caret")

        // Zoom on A, visit B, go Back to A: zoom stays active.
        state.navigation.goBack()
        spin(until: { state.page?.standardizedFileURL == a.standardizedFileURL }, timeout: 2.0)
        spin(0.2)
        tv.setSelectedRange(NSRange(location: nsA.range(of: "## Last").location + 3, length: 0))
        tv.zoomIntoSectionAtCaret()
        spin(0.35)
        XCTAssertNotNil(tv.outlining.zoom)

        switchTo(b, state: state, controller: controller, wait: 0.2)
        XCTAssertNil(tv.outlining.zoom, "leaving zoomed A leaves B unzoomed")

        state.navigation.goBack()
        spin(until: {
            state.page?.standardizedFileURL == a.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.25)
        XCTAssertNotNil(tv.outlining.zoom, "Back keeps page A's zoom")
    }

    // MARK: 4. Trashed paths and empty-selection dismantle (B1, B2)

    /// Trashing an open page must not re-save its folds, caret, or parked diagram editor under the
    /// deleted path when SwiftUI switches away, and duplicating or creating an outside file at that
    /// path must start completely clean with no leaked draft.
    func testTrashedPageStateDoesNotLeakToReusedPath() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook(prefix: "00-VS-B1")
        let alpha = try lib.createPage(in: nb, title: "Alpha", text: pageBody("Alpha"))
        let bravo = try lib.createPage(in: nb, title: "Bravo", text: pageBody("Bravo"))
        let (state, controller) = try openWindow(notebook: nb, page: bravo)
        let undoManager = UndoManager()

        // 1. Duplicate Alpha -> open copy -> fold + start unfinished diagram -> trash copy (switching to Bravo).
        let copy1 = try lib.duplicatePage(alpha)
        switchTo(copy1, state: state, controller: controller, wait: 0.2)
        var tv = try XCTUnwrap(controller.textView)
        var ns = tv.string as NSString
        tv.fold(ns.range(of: "- item").location, animated: false)
        tv.setSelectedRange(NSRange(location: ns.range(of: "end").location, length: 0))
        controller.newDiagram(at: ns.length, code: "graph TD; TRASHED-->LEAK")
        controller.diagramDraft = "graph TD; TRASHED_DRAFT-->LEAK"
        spin(0.15)
        XCTAssertFalse(tv.outlining.folds.isEmpty, "precondition: fold applied on copy")
        XCTAssertNotNil(controller.diagramEditor, "precondition: diagram editor open on copy")

        state.trashPage(copy1, selecting: bravo, undoManager: undoManager)
        spin(until: {
            state.model?.url.standardizedFileURL == bravo.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.2)
        XCTAssertNil(controller.viewStates[AnyHashable(copy1.standardizedFileURL)],
                     "trashing an open page must not re-save view state under the deleted path")
        XCTAssertNil(controller.diagramEditor, "diagram editor must close when switching away from trashed copy")

        // Duplicate Alpha again: reuses the trashed path and must start completely clean.
        let copy2 = try lib.duplicatePage(alpha)
        XCTAssertEqual(copy2.standardizedFileURL, copy1.standardizedFileURL, "precondition: second duplicate reuses trashed path")
        let copy2Before = readFile(copy2)
        switchTo(copy2, state: state, controller: controller, wait: 0.2)
        tv = try XCTUnwrap(controller.textView)
        XCTAssertTrue(tv.outlining.folds.isEmpty, "new duplicate at trashed path must not inherit folds")
        XCTAssertLessThanOrEqual(tv.selectedRange().location, 2, "new duplicate at trashed path must open at the top")
        XCTAssertNil(controller.diagramEditor, "new duplicate at trashed path must not reopen trashed diagram editor")
        if controller.diagramEditor != nil {
            _ = controller.finishDiagram(code: controller.diagramDraft ?? "graph TD; LEAK-->BAD")
            spin(0.15)
            lib.saveAll()
        }
        XCTAssertEqual(readFile(copy2), copy2Before, "trashed diagram draft must never leak into new duplicate")

        // 2. Outside file placed at a trashed path must also start completely clean.
        ns = tv.string as NSString
        tv.fold(ns.range(of: "- item").location, animated: false)
        tv.setSelectedRange(NSRange(location: ns.range(of: "end").location, length: 0))
        controller.newDiagram(at: ns.length, code: "graph TD; OUTSIDE-->LEAK")
        controller.diagramDraft = "graph TD; OUTSIDE_DRAFT-->LEAK"
        spin(0.15)

        state.trashPage(copy2, selecting: bravo, undoManager: undoManager)
        spin(until: {
            state.model?.url.standardizedFileURL == bravo.standardizedFileURL
                && controller.textView?.string == state.model?.text
        }, timeout: 2.0)
        spin(0.2)
        XCTAssertNil(controller.viewStates[AnyHashable(copy2.standardizedFileURL)],
                     "deleted path must remain absent from viewStates")

        let outsideText = pageBody("Alpha copy")
        try Data(outsideText.utf8).write(to: copy2)
        lib.refresh()
        switchTo(copy2, state: state, controller: controller, wait: 0.2)
        tv = try XCTUnwrap(controller.textView)
        XCTAssertTrue(tv.outlining.folds.isEmpty, "outside file at trashed path must not inherit folds")
        XCTAssertLessThanOrEqual(tv.selectedRange().location, 2, "outside file at trashed path must open at the top")
        XCTAssertNil(controller.diagramEditor, "outside file at trashed path must not inherit diagram editor")
        XCTAssertEqual(readFile(copy2), outsideText, "no draft may leak into outside file at trashed path")

        // 3. Path removed externally while view state was already parked, then reused by duplicatePage.
        ns = tv.string as NSString
        tv.fold(ns.range(of: "- item").location, animated: false)
        controller.newDiagram(at: ns.length, code: "graph TD; EXT-->LEAK")
        controller.diagramDraft = "graph TD; EXT_DRAFT-->LEAK"
        spin(0.15)
        switchTo(bravo, state: state, controller: controller, wait: 0.2)
        XCTAssertNotNil(controller.viewStates[AnyHashable(copy2.standardizedFileURL)], "precondition: parked state exists")
        try FileManager.default.removeItem(at: copy2)
        let copy3 = try lib.duplicatePage(alpha)
        XCTAssertEqual(copy3.standardizedFileURL, copy2.standardizedFileURL)
        let copy3Before = readFile(copy3)
        switchTo(copy3, state: state, controller: controller, wait: 0.2)
        tv = try XCTUnwrap(controller.textView)
        XCTAssertTrue(tv.outlining.folds.isEmpty, "duplicatePage must clear any prior view state at destination")
        XCTAssertNil(controller.diagramEditor, "duplicatePage must not reopen prior parked diagram editor")
        XCTAssertEqual(readFile(copy3), copy3Before, "no prior draft may leak into duplicatePage output")
    }

    /// Deleting the last open page (or its whole notebook) dismantles the editor and must park any
    /// open diagram editor so it never stays open on the next page; meanwhile, deselecting to `nil`
    /// without deleting and returning to the same page must still restore its parked diagram draft.
    func testDeletingLastPageOrNotebookParksDiagramEditorAndNilPreservesDraft() throws {
        let lib = LibraryStore.shared
        let nb1 = try makeNotebook(prefix: "00-VS-B2-One")
        let nb2 = try makeNotebook(prefix: "01-VS-B2-Two")
        let nb3 = try makeNotebook(prefix: "02-VS-B2-Three")
        let only1 = try lib.createPage(in: nb1, title: "Only1", text: "# Only1\n\nfirst notebook\n")
        let other2 = try lib.createPage(in: nb2, title: "Other2", text: "# Other2\n\nsecond notebook\n")
        let only3 = try lib.createPage(in: nb3, title: "Only3", text: "# Only3\n\nthird notebook\n")
        let (state, controller) = try openWindow(notebook: nb1, page: only1)

        // (a) Delete the only page in nb1 -> open a new page in the same notebook.
        var tv = try XCTUnwrap(controller.textView)
        controller.newDiagram(at: (tv.string as NSString).length, code: "graph TD; ONLY1-->LEAK")
        controller.diagramDraft = "graph TD; ONLY1_DRAFT-->LEAK"
        spin(0.15)
        XCTAssertNotNil(controller.diagramEditor, "precondition: diagram editor open on only page")

        state.deletePage(only1)
        XCTAssertNil(state.page, "precondition: no page remains open")
        spin(0.3)
        XCTAssertNil(controller.diagramEditor, "dismantling editor after deleting last page must park diagram editor")
        XCTAssertNil(controller.diagramDraft)

        let freshSame = try lib.createPage(in: nb1, title: "FreshSame", text: "# FreshSame\n\nbrand new\n")
        let freshSameBefore = readFile(freshSame)
        switchTo(freshSame, state: state, controller: controller, wait: 0.25)
        XCTAssertNil(controller.diagramEditor, "(a) new page in same notebook must not inherit deleted page's diagram editor")
        if controller.diagramEditor != nil {
            _ = controller.finishDiagram(code: controller.diagramDraft ?? "graph TD; LEAK-->A")
            spin(0.15)
            lib.saveAll()
        }
        XCTAssertEqual(readFile(freshSame), freshSameBefore, "(a) no draft may leak into new page in same notebook")

        // (b) Delete the only page in nb1 -> open a page in another notebook (nb2).
        tv = try XCTUnwrap(controller.textView)
        controller.newDiagram(at: (tv.string as NSString).length, code: "graph TD; CROSS-->LEAK")
        controller.diagramDraft = "graph TD; CROSS_DRAFT-->LEAK"
        spin(0.15)
        XCTAssertNotNil(controller.diagramEditor)

        state.deletePage(freshSame)
        XCTAssertNil(state.page)
        spin(0.3)
        XCTAssertNil(controller.diagramEditor, "dismantling editor must park diagram editor before switching notebooks")

        let other2Before = readFile(other2)
        state.notebook = nb2
        switchTo(other2, state: state, controller: controller, wait: 0.25)
        XCTAssertNil(controller.diagramEditor, "(b) page in another notebook must not inherit deleted page's diagram editor")
        if controller.diagramEditor != nil {
            _ = controller.finishDiagram(code: controller.diagramDraft ?? "graph TD; LEAK-->B")
            spin(0.15)
            lib.saveAll()
        }
        XCTAssertEqual(readFile(other2), other2Before, "(b) no draft may leak into page in another notebook")

        // (c) Delete a whole notebook (nb3) -> open a page in another notebook (nb2).
        state.notebook = nb3
        switchTo(only3, state: state, controller: controller, wait: 0.2)
        tv = try XCTUnwrap(controller.textView)
        controller.newDiagram(at: (tv.string as NSString).length, code: "graph TD; DELNB-->LEAK")
        controller.diagramDraft = "graph TD; DELNB_DRAFT-->LEAK"
        spin(0.15)
        XCTAssertNotNil(controller.diagramEditor)

        state.deleteNotebook(nb3)
        XCTAssertNil(state.notebook)
        XCTAssertNil(state.page)
        spin(0.3)
        XCTAssertNil(controller.diagramEditor, "(c) deleting whole notebook must park diagram editor")

        let other2BeforeC = readFile(other2)
        state.notebook = nb2
        switchTo(other2, state: state, controller: controller, wait: 0.25)
        XCTAssertNil(controller.diagramEditor, "(c) opening another notebook after deleting a notebook must not show old diagram editor")
        if controller.diagramEditor != nil {
            _ = controller.finishDiagram(code: controller.diagramDraft ?? "graph TD; LEAK-->C")
            spin(0.15)
            lib.saveAll()
        }
        XCTAssertEqual(readFile(other2), other2BeforeC, "(c) no draft may leak after deleting whole notebook")

        // (d) Deselecting to nil without deleting and returning to the SAME page restores its parked draft.
        tv = try XCTUnwrap(controller.textView)
        let savedDraft = "graph TD; KEEP-->MINE"
        controller.newDiagram(at: (tv.string as NSString).length, code: "graph TD; INIT-->A")
        controller.diagramDraft = savedDraft
        spin(0.15)
        XCTAssertNotNil(controller.diagramEditor)

        state.page = nil
        spin(0.3)
        XCTAssertNil(controller.diagramEditor, "diagram editor parks while no page is selected")

        switchTo(other2, state: state, controller: controller, wait: 0.25)
        XCTAssertNotNil(controller.diagramEditor, "returning to the same page after nil must reopen its parked diagram editor")
        XCTAssertEqual(controller.diagramEditor?.draft, savedDraft, "parked diagram draft must survive switching through nil")
        XCTAssertEqual(controller.diagramDraft, savedDraft)
        XCTAssertTrue(controller.finishDiagram(code: savedDraft), "Done must write the restored draft into its own page")
        XCTAssertTrue(controller.textView?.string.contains(savedDraft) == true)
    }

    // MARK: 5. Rapid rebuilds, external deletion, and queued trash+new edge cases

    private func startDiagramDraft(_ controller: EditorController, tag: String) {
        let len = ((controller.textView?.string ?? "") as NSString).length
        controller.newDiagram(at: len, code: "graph TD; \(tag)-->X")
        controller.diagramDraft = "graph TD; \(tag)DRAFT-->X"
        spin(0.1)
    }

    /// Pumps `steps` through AppKit's event queue on the main run loop at `interval` spacing.
    private func pumpEvents(interval: TimeInterval, steps: [() -> Void]) {
        var done = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            let idx = event.data1 - 9000
            if idx >= 0 && idx < steps.count {
                steps[idx]()
                done += 1
                return nil
            }
            return event
        }
        let count = steps.count
        DispatchQueue.global(qos: .userInteractive).async {
            for i in 0..<count {
                if let event = NSEvent.otherEvent(
                    with: .applicationDefined, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                    data1: 9000 + i, data2: 0
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
                if interval > 0 { Thread.sleep(forTimeInterval: interval) }
            }
        }
        let deadline = Date().addingTimeInterval(interval * Double(count) + 0.6)
        while Date() < deadline || done < count {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02),
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Rapidly switching through `nil` (e.g. `nil -> F1 -> F2` before `makeNSView`'s deferred restore runs)
    /// must not overwrite F1's parked diagram draft or caret with an un-restored editor state.
    func testRapidSwitchThroughNilPreservesParkedDiagramDrafts() throws {
        let lib = LibraryStore.shared
        let sequences: [([Int], String)] = [
            ([-1, 1, 2], "nil->F1->F2"),
            ([-1, 1, -1], "nil->F1->nil"),
            ([-1, 1, -1, 2], "nil->F1->nil->F2"),
        ]
        for (seq, label) in sequences {
            for interval in [0.0, 0.01, 0.05] {
                let nb = try makeNotebook(prefix: "00-VS-R2-Nil")
                var pages: [URL] = []
                for i in 0..<3 {
                    pages.append(try lib.createPage(in: nb, title: "F\(i)", text: "# F\(i)\n\nwords here\n"))
                }
                let before = pages.map(readFile)
                let (state, controller) = try openWindow(notebook: nb, page: pages[2])
                for i in [2, 1, 0] {
                    switchTo(pages[i], state: state, controller: controller, wait: 0.15)
                    startDiagramDraft(controller, tag: "F\(i)")
                    controller.textView?.setSelectedRange(NSRange(location: 8, length: 0))
                }

                pumpEvents(interval: interval, steps: seq.map { k in { state.page = k < 0 ? nil : pages[k] } })
                state.page = nil
                spin(0.3)

                for i in 0..<3 {
                    switchTo(pages[i], state: state, controller: controller, wait: 0.2)
                    XCTAssertEqual(controller.diagramEditor?.draft, "graph TD; F\(i)DRAFT-->X",
                                   "\(label) @ \(interval)s: F\(i) lost or corrupted its parked diagram draft")
                    XCTAssertEqual(controller.diagramDraft, "graph TD; F\(i)DRAFT-->X",
                                   "\(label) @ \(interval)s: F\(i) diagramDraft mismatch")
                    XCTAssertEqual(controller.textView?.selectedRange().location, 8,
                                   "\(label) @ \(interval)s: F\(i) lost its saved caret")
                }
                lib.saveAll()
                XCTAssertEqual(pages.map(readFile), before,
                               "\(label) @ \(interval)s: parked drafts must never write to disk")
                let w = windows.removeLast()
                w.contentView = nil
                w.close()
            }
        }
    }

    /// Canceling a previously parked diagram editor and then removing the file externally while open
    /// must clear the stale cached view state on leave so a new file at that path starts clean.
    func testExternalRemovalAfterCancelingDiagramClearsStaleViewState() throws {
        let lib = LibraryStore.shared
        let nb = try makeNotebook(prefix: "00-VS-R2-Ext")
        let a = try lib.createPage(in: nb, title: "A", text: "# A\n\nwords\n")
        let b = try lib.createPage(in: nb, title: "B", text: "# B\n\nwords\n")
        let (state, controller) = try openWindow(notebook: nb, page: a)

        startDiagramDraft(controller, tag: "STALE")
        switchTo(b, state: state, controller: controller, wait: 0.2)
        XCTAssertNotNil(controller.viewStates[AnyHashable(a.standardizedFileURL)]?.diagramEditor,
                        "precondition: parked diagram state cached for A")

        switchTo(a, state: state, controller: controller, wait: 0.2)
        XCTAssertNotNil(controller.diagramEditor, "precondition: diagram editor reopened on A")
        controller.cancelDiagram()
        spin(0.2)
        XCTAssertNil(controller.diagramEditor, "precondition: user canceled diagram draft")

        // File removed externally while still open, then user switches away.
        try FileManager.default.removeItem(at: a)
        lib.refresh()
        spin(0.15)
        switchTo(b, state: state, controller: controller, wait: 0.2)
        XCTAssertNil(controller.viewStates[AnyHashable(a.standardizedFileURL)],
                     "leaving an externally deleted page must drop its stale cached view state")

        // New outside file created at the same path must not resurrect the canceled draft.
        let fresh = "# A\n\nfresh words\n"
        try Data(fresh.utf8).write(to: a)
        lib.refresh()
        switchTo(a, state: state, controller: controller, wait: 0.25)
        XCTAssertNil(controller.diagramEditor, "fresh file at removed path must not reopen canceled diagram draft")
        XCTAssertEqual(readFile(a), fresh)
    }

    /// Rapidly trashing an open `Untitled.md` and creating a new page at the exact same path
    /// (same tick, one run-loop pass, or queued events) must never re-save or restore the trashed draft.
    func testQueuedTrashThenNewPageAtSamePathDoesNotLeakTrashedDraft() throws {
        let lib = LibraryStore.shared
        let cases: [(String, (@escaping () -> Void, @escaping () -> Void) -> Void)] = [
            ("sameTick", { trash, create in trash(); create() }),
            ("oneRunLoopPass", { trash, create in
                trash()
                RunLoop.main.run(mode: .default, before: Date())
                create()
            }),
            ("queuedEvents", { trash, create in
                self.pumpEvents(interval: 0.0, steps: [trash, create])
            }),
            ("spacedEvents", { trash, create in
                self.pumpEvents(interval: 0.01, steps: [trash, create])
            }),
        ]

        for (label, run) in cases {
            let nb = try makeNotebook(prefix: "00-VS-R2-TN")
            let other = try lib.createPage(in: nb, title: "Other", text: pageBody("Other"))
            let untitled = try lib.createPage(in: nb, title: "Untitled", text: "# \n\n- item\n    - child\n\nend\n")
            let (state, controller) = try openWindow(notebook: nb, page: untitled)
            startDiagramDraft(controller, tag: "TRASHED")
            let undoManager = UndoManager()

            run(
                { state.trashPage(untitled, selecting: other, undoManager: undoManager) },
                { state.newPage() }
            )
            spin(0.5)

            XCTAssertEqual(state.page?.standardizedFileURL, untitled.standardizedFileURL,
                           "\(label): precondition — newPage reuses Untitled.md path")
            XCTAssertNil(controller.diagramEditor,
                         "\(label): new page at trashed path must not inherit trashed diagram editor")
            XCTAssertNil(controller.diagramDraft,
                         "\(label): new page at trashed path must not inherit trashed diagram draft")
            lib.saveAll()
            XCTAssertFalse(readFile(untitled).contains("TRASHED"),
                           "\(label): trashed draft must never leak into new Untitled.md")
            let w = windows.removeLast()
            w.contentView = nil
            w.close()
        }
    }
}
