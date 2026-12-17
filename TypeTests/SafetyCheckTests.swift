import XCTest
import SwiftUI
import CryptoKit
@testable import TypeApp

/// Data-safety regression checks:
/// 1. Opening and switching through every page in a real `LibraryWindow` never modifies any file.
/// 2. A deterministic scripted session across real library/editor operations produces byte-identical
///    files and normalized settings across runs and across builds (`TYPE_SAFETY_DUMP_DIR`).
/// 3. The cross-build manifest comparator (`scripts/perf/compare-safety.py`) catches any 1-byte
///    file change, extra/missing file, or settings drift.
@MainActor
final class SafetyCheckTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        tempDirs = []
        suites = []
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeIsolatedDefaults(_ prefix: String) throws -> (String, UserDefaults) {
        let suite = "\(prefix)-\(UUID().uuidString)"
        suites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    private func spin(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func waitUntil(timeout: TimeInterval = 3.0, step: TimeInterval = 0.05, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            spin(step)
        }
        return condition()
    }

    private func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = findSubview(ofType: type, in: child) { return match }
        }
        return nil
    }

    /// Deterministic valid 16x16 sRGB PNG bytes (never depends on system colors or timestamps).
    private static func deterministicPNGData() throws -> Data {
        let width = 16, height = 16
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ))
        let ptr = try XCTUnwrap(rep.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                ptr[offset + 0] = UInt8((x * 16) & 0xFF)
                ptr[offset + 1] = UInt8((y * 16) & 0xFF)
                ptr[offset + 2] = UInt8(((x + y) * 8) & 0xFF)
                ptr[offset + 3] = 255
            }
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct FileFingerprint: Equatable {
        let sha256: String
        let modified: Date
    }

    private func snapshotFiles(under root: URL) throws -> [String: FileFingerprint] {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard let enumerator = fm.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else {
            return [:]
        }
        var out: [String: FileFingerprint] = [:]
        for case let item as URL in enumerator {
            let resolved = item.resolvingSymlinksInPath().standardizedFileURL
            let values = try resolved.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            guard resolved.path.hasPrefix(prefix) else { continue }
            let rel = String(resolved.path.dropFirst(prefix.count))
            let data = try Data(contentsOf: resolved)
            let attrs = try fm.attributesOfItem(atPath: resolved.path)
            let mtime = (attrs[.modificationDate] as? Date) ?? .distantPast
            out[rel] = FileFingerprint(sha256: Self.sha256Hex(data), modified: mtime)
        }
        return out
    }

    /// Populates a deterministic synthetic library with multiple notebooks, rich Markdown,
    /// front matter, lists, tables, tags, pins, manual order, goals, and an image asset.
    /// Every page with an H1 heading uses a matching filename so opening/switching never renames.
    private struct SyntheticFixture {
        let root: URL
        let alpha: URL
        let beta: URL
        let archive: URL
        let alphaOverview: URL
        let alphaSpecs: URL
        let alphaDiagram: URL
        let betaChecklist: URL
        let betaPlain: URL
        let archiveFrontMatter: URL
        let allPages: [URL]
    }

    private func buildSyntheticLibrary(
        at root: URL,
        tags: PageTags,
        arrangement: PageArrangement
    ) throws -> SyntheticFixture {
        let fm = FileManager.default
        let alpha = root.appendingPathComponent("Alpha", isDirectory: true).standardizedFileURL
        let beta = root.appendingPathComponent("Beta", isDirectory: true).standardizedFileURL
        let archive = root.appendingPathComponent("Archive", isDirectory: true).standardizedFileURL
        for dir in [alpha, beta, archive, alpha.appendingPathComponent(".assets", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let pngURL = alpha.appendingPathComponent(".assets/diagram.png").standardizedFileURL
        try Self.deterministicPNGData().write(to: pngURL, options: .atomic)

        let pagesToWrite: [(URL, String)] = [
            (
                alpha.appendingPathComponent("Architecture Overview.md").standardizedFileURL,
                """
                # Architecture Overview

                This synthetic page exercises **bold**, *italic*, `inline code`, ==highlights==, and [links](https://example.com).

                ## Components

                - Storage layer
                    - Plain Markdown files
                    - Per-notebook `.assets` folder
                - Editor layer
                    1. Text layout
                    2. Live Markdown styling

                > Keep files untouched when merely reading.

                """
            ),
            (
                alpha.appendingPathComponent("API Specification.md").standardizedFileURL,
                """
                # API Specification

                | Endpoint | Method | Retries |
                | --- | --- | --- |
                | `/v1/notes` | `GET` | 3 |
                | `/v1/notes` | `POST` | 0 |

                ```json
                { "status": "ok", "version": 1 }
                ```

                ---

                <!-- synthetic internal comment -->
                End of specification.

                """
            ),
            (
                alpha.appendingPathComponent("System Diagram.md").standardizedFileURL,
                """
                # System Diagram

                Visual reference stored alongside the notebook:

                ![System Diagram](.assets/diagram.png "width=320")

                Paragraph after image.

                """
            ),
            (
                beta.appendingPathComponent("Release Checklist.md").standardizedFileURL,
                """
                # Release Checklist

                - [x] Verify deterministic fixtures
                - [ ] Confirm zero-byte drift
                - [ ] Run visual comparison

                """
            ),
            (
                beta.appendingPathComponent("Plain Scratch.md").standardizedFileURL,
                """
                A headingless page with plain paragraphs.

                Second paragraph with a footnote-like reference [1].

                """
            ),
            (
                archive.appendingPathComponent("Front Matter Note.md").standardizedFileURL,
                """
                ---
                author: synthetic
                category: reference
                tags:
                  - alpha/nested
                  - beta/nested
                ---

                # Front Matter Note

                Body text below YAML front matter.

                """
            ),
        ]

        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
        for (idx, (url, content)) in pagesToWrite.enumerated() {
            try Data(content.utf8).write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate: baseTime.addingTimeInterval(Double(idx + 1) * 60)], ofItemAtPath: url.path)
        }
        try fm.setAttributes([.modificationDate: baseTime], ofItemAtPath: pngURL.path)

        let alphaOverview = pagesToWrite[0].0
        let alphaSpecs = pagesToWrite[1].0
        let alphaDiagram = pagesToWrite[2].0
        let betaChecklist = pagesToWrite[3].0
        let betaPlain = pagesToWrite[4].0
        let archiveFrontMatter = pagesToWrite[5].0

        tags.set([.blue, .green], for: alphaOverview)
        tags.set([.orange], for: alphaSpecs)
        tags.set([.purple], for: betaChecklist)
        tags.set([.gray], for: archiveFrontMatter)

        arrangement.setPinned(true, alphaOverview)
        arrangement.arrange([alphaSpecs, alphaDiagram, alphaOverview], in: alpha)
        GoalStore.set(500, for: alphaOverview)

        return SyntheticFixture(
            root: root,
            alpha: alpha,
            beta: beta,
            archive: archive,
            alphaOverview: alphaOverview,
            alphaSpecs: alphaSpecs,
            alphaDiagram: alphaDiagram,
            betaChecklist: betaChecklist,
            betaPlain: betaPlain,
            archiveFrontMatter: archiveFrontMatter,
            allPages: pagesToWrite.map(\.0)
        )
    }

    /// Runs `body` with `LibraryStore.shared` pointed at an isolated temp root, isolated
    /// `UserDefaults` suite, isolated temp trash bin, and deterministic typing settings,
    /// then restores every global in `defer` (never touching `~/Documents/Type` or `com.ajm.type`).
    private func withIsolatedLibrary<T>(
        _ prefix: String,
        body: (LibraryStore, URL, URL, String, UserDefaults, AppSettings) throws -> T
    ) throws -> T {
        let lib = LibraryStore.shared
        XCTAssertFalse(lib.rootURL.path.contains("/Documents/"), "never touch the real library")
        guard !lib.rootURL.path.contains("/Documents/") else { throw CocoaError(.fileNoSuchFile) }

        let root = try makeTempDir("\(prefix)-root")
        let bin = try makeTempDir("\(prefix)-bin")
        let (suite, defaults) = try makeIsolatedDefaults(prefix)

        let savedRoot = lib.rootURL
        let savedTags = lib.tags
        let savedArrangement = lib.arrangement
        let savedTrash = lib.trash
        let savedGoalDefaults = GoalStore.defaults
        let settings = AppSettings.shared
        let savedSettings = (
            settings.smartQuotes,
            settings.smartDashes,
            settings.smartEllipses,
            settings.smartArrows,
            settings.autoCapitalize,
            settings.typingSounds,
            settings.smoothTyping,
            settings.notebookOrder,
            settings.pageSort
        )

        settings.smartQuotes = false
        settings.smartDashes = false
        settings.smartEllipses = false
        settings.smartArrows = false
        settings.autoCapitalize = false
        settings.typingSounds = false
        settings.smoothTyping = false
        settings.notebookOrder = []
        settings.pageSort = .name

        lib.tags = PageTags(defaults: defaults)
        lib.arrangement = PageArrangement(defaults: defaults)
        lib.trash = { url in
            let dst = bin.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.moveItem(at: url, to: dst)
            return dst
        }
        GoalStore.defaults = defaults
        lib.setRoot(root)

        defer {
            lib.saveAll()
            lib.tags = savedTags
            lib.arrangement = savedArrangement
            lib.trash = savedTrash
            GoalStore.defaults = savedGoalDefaults
            (
                settings.smartQuotes,
                settings.smartDashes,
                settings.smartEllipses,
                settings.smartArrows,
                settings.autoCapitalize,
                settings.typingSounds,
                settings.smoothTyping,
                settings.notebookOrder,
                settings.pageSort
            ) = savedSettings
            lib.setRoot(savedRoot)
        }

        return try body(lib, root, bin, suite, defaults, settings)
    }

    private func openLibraryWindow(settings: AppSettings) throws -> (NSWindow, LibraryWindowState, EditorController, TypeTextView) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.alphaValue = 0.01
        win.ignoresMouseEvents = true
        win.contentView = NSHostingView(rootView: LibraryWindow().environmentObject(settings))
        win.layoutIfNeeded()

        var foundTV: TypeTextView?
        XCTAssertTrue(waitUntil(timeout: 3.0) {
            if let rootView = win.contentView, let tv = self.findSubview(ofType: TypeTextView.self, in: rootView) {
                foundTV = tv
                return true
            }
            return false
        }, "LibraryWindow should mount a live TypeTextView")

        let tv = try XCTUnwrap(foundTV)
        let coordinator = try XCTUnwrap(tv.delegate as? EditorTextView.Coordinator)
        let controller = coordinator.parent.controller
        let state = try XCTUnwrap(controller.navigation.window?.state)
        return (win, state, controller, tv)
    }

    // MARK: - Canonical Manifest

    private struct SafetyManifest {
        let files: [String: String]
        let settings: [String: Any]

        func jsonData() throws -> Data {
            let payload: [String: Any] = [
                "version": 1,
                "files": files,
                "settings": settings,
            ]
            return try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        }
    }

    private func normalize(_ value: Any, replacements: [(String, String)]) -> Any {
        func replaceInString(_ s: String) -> String {
            var out = s
            for (needle, token) in replacements where !needle.isEmpty {
                out = out.replacingOccurrences(of: needle, with: token)
            }
            return out
        }

        if let s = value as? String {
            return replaceInString(s)
        } else if let arr = value as? [Any] {
            return arr.map { normalize($0, replacements: replacements) }
        } else if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                out[replaceInString(k)] = normalize(v, replacements: replacements)
            }
            return out
        } else {
            return value
        }
    }

    private func captureManifest(
        root: URL,
        bin: URL,
        suite: String,
        defaults: UserDefaults
    ) throws -> SafetyManifest {
        let snapshots = try snapshotFiles(under: root)
        let files = snapshots.mapValues(\.sha256)

        let rawDomain = defaults.persistentDomain(forName: suite) ?? [:]
        var replacements: [(String, String)] = []
        for candidate in [root.resolvingSymlinksInPath().standardizedFileURL.path, root.standardizedFileURL.path, root.path] {
            if !replacements.contains(where: { $0.0 == candidate }) {
                replacements.append((candidate, "<LIB>"))
            }
        }
        for candidate in [bin.resolvingSymlinksInPath().standardizedFileURL.path, bin.standardizedFileURL.path, bin.path] {
            if !replacements.contains(where: { $0.0 == candidate }) {
                replacements.append((candidate, "<BIN>"))
            }
        }
        // Longer paths first so prefix replacement is unambiguous.
        replacements.sort { $0.0.count > $1.0.count }

        let normalized = (normalize(rawDomain, replacements: replacements) as? [String: Any]) ?? [:]
        return SafetyManifest(files: files, settings: normalized)
    }

    /// Runs the full deterministic scripted session and returns its canonical manifest.
    private func runScriptedSession() throws -> (SafetyManifest, [String]) {
        try withIsolatedLibrary("safety-session") { lib, root, bin, suite, defaults, settings in
            let fixture = try buildSyntheticLibrary(at: root, tags: lib.tags, arrangement: lib.arrangement)
            lib.refresh()

            let (win, state, _, tv) = try openLibraryWindow(settings: settings)
            defer {
                win.contentView = nil
                win.close()
                spin(0.1)
            }

            // 1. Create a new notebook and pages.
            let scratchpad = try lib.createNotebook(named: "Scratchpad")
            let meetingURL = try lib.createPage(in: scratchpad, title: "meeting notes", text: "# meeting notes\n\nInitial agenda.\n")
            let draftURL = try lib.createPage(in: scratchpad, title: "Draft Note", text: "# Draft Note\n\nOpening line.\n")

            // 2. Open and switch pages in the real LibraryWindow.
            state.notebook = fixture.alpha
            state.page = fixture.alphaOverview
            XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string.contains("Architecture Overview") })
            state.notebook = scratchpad
            state.page = draftURL
            XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string == "# Draft Note\n\nOpening line.\n" })

            // 3. Type into the live editor and wait for autosave to disk.
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            for ch in "Typed in editor.\n" {
                tv.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            let expectedTyped = "# Draft Note\n\nOpening line.\nTyped in editor.\n"
            XCTAssertTrue(waitUntil(timeout: 3.0) {
                (try? String(contentsOf: draftURL, encoding: .utf8)) == expectedTyped
            }, "typed text should autosave to disk")

            // 4. Rename the open page through the window state.
            state.rename(draftURL, to: "Final Draft", isNotebook: false)
            spin(0.2)
            let finalDraftURL = scratchpad.appendingPathComponent("Final Draft.md").standardizedFileURL
            XCTAssertEqual(state.page, finalDraftURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: finalDraftURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: draftURL.path))

            // 5. Case-only rename on an existing page.
            state.page = meetingURL
            XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string == "# meeting notes\n\nInitial agenda.\n" })
            state.rename(meetingURL, to: "Meeting Notes", isNotebook: false)
            spin(0.2)
            let casedURL = scratchpad.appendingPathComponent("Meeting Notes.md").standardizedFileURL
            let scratchNames = (lib.pages[scratchpad] ?? []).map { $0.url.lastPathComponent }.sorted()
            XCTAssertEqual(scratchNames, ["Final Draft.md", "Meeting Notes.md"])

            // 6. Move a page with an image asset, tags, pin, and goal between notebooks.
            lib.tags.set([.blue, .green], for: fixture.alphaDiagram)
            lib.arrangement.setPinned(true, fixture.alphaDiagram)
            GoalStore.set(800, for: fixture.alphaDiagram)
            let movedDiagram = try lib.movePage(fixture.alphaDiagram, to: fixture.beta)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.beta.appendingPathComponent(".assets/diagram.png").path))
            XCTAssertEqual(lib.tags.tags(for: movedDiagram), [.green, .blue])
            XCTAssertTrue(lib.arrangement.isPinned(movedDiagram))
            XCTAssertEqual(GoalStore.goal(for: movedDiagram), 800)

            // 7. Duplicate a page.
            lib.tags.set([.red, .yellow], for: finalDraftURL)
            let duplicatedURL = try lib.duplicatePage(finalDraftURL)
            XCTAssertEqual(lib.tags.tags(for: duplicatedURL), [.red, .yellow])

            // 8. Pin/unpin and manual reorder.
            lib.arrangement.setPinned(true, duplicatedURL)
            XCTAssertTrue(lib.arrangement.isPinned(duplicatedURL))
            lib.arrangement.togglePin(duplicatedURL)
            XCTAssertFalse(lib.arrangement.isPinned(duplicatedURL))
            lib.arrangement.setPinned(true, casedURL)
            lib.arrangement.arrange([duplicatedURL, casedURL, finalDraftURL], in: scratchpad)

            // 9. Tag/untag and filter.
            lib.tags.toggle(.yellow, for: duplicatedURL)
            XCTAssertEqual(lib.tags.tags(for: duplicatedURL), [.red])
            state.notebook = fixture.beta
            state.tagFilter = .blue
            let filteredBlue = LibrarySidebar.filter(lib.pages(in: fixture.beta, sort: .name), by: state.tagFilter, tags: lib.tags)
            XCTAssertEqual(filteredBlue.map(\.url), [movedDiagram])
            state.tagFilter = nil

            // 10. Trash and restore.
            let trashedURL = try XCTUnwrap(try lib.deletePage(duplicatedURL))
            XCTAssertFalse(FileManager.default.fileExists(atPath: duplicatedURL.path))
            let restoredURL = try lib.restorePage(from: trashedURL, to: duplicatedURL)
            XCTAssertEqual(restoredURL, duplicatedURL)
            XCTAssertEqual(lib.tags.tags(for: restoredURL), [.red])

            // 11. Outside edit to an open, clean page reloads live TypeTextView and model.
            state.notebook = scratchpad
            state.page = finalDraftURL
            XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string.contains("# Final Draft") })
            lib.saveAll()
            spin(0.3)

            let outsideEdited = "# Final Draft\n\nOpening line.\nTyped in editor.\nUpdated externally.\n"
            try outsideEdited.write(to: finalDraftURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(5)],
                ofItemAtPath: finalDraftURL.path
            )
            lib.externalChange([finalDraftURL.path])
            XCTAssertTrue(waitUntil(timeout: 3.0) {
                tv.string == outsideEdited && lib.page(for: finalDraftURL).text == outsideEdited
            }, "outside edit should reach open editor and model")

            // 12. Save all and close cleanly.
            lib.saveAll()
            win.contentView = nil
            win.close()
            spin(0.1)

            let manifest = try captureManifest(root: root, bin: bin, suite: suite, defaults: defaults)
            return (manifest, scratchNames)
        }
    }

    // MARK: - Tests

    func testOpeningEveryPageNeverModifiesFiles() throws {
        try withIsolatedLibrary("safety-readonly") { lib, root, _, _, _, settings in
            let fixture = try buildSyntheticLibrary(at: root, tags: lib.tags, arrangement: lib.arrangement)
            lib.refresh()

            let before = try snapshotFiles(under: root)
            XCTAssertEqual(before.count, fixture.allPages.count + 1, "should include all synthetic pages plus image asset")

            let (win, state, _, tv) = try openLibraryWindow(settings: settings)
            defer {
                win.contentView = nil
                win.close()
                spin(0.1)
            }

            let orderedNotebooks = [fixture.alpha, fixture.beta, fixture.archive]
            for nb in orderedNotebooks {
                state.notebook = nb
                spin(0.1)
                let nbPages = fixture.allPages
                    .filter { $0.deletingLastPathComponent().standardizedFileURL == nb }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for pageURL in nbPages {
                    let expected = try String(contentsOf: pageURL, encoding: .utf8)
                    state.page = pageURL
                    XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string == expected },
                                  "editor should display \(pageURL.lastPathComponent)")
                    spin(0.15)
                }
            }

            win.contentView = nil
            win.close()
            spin(0.15)

            let after = try snapshotFiles(under: root)
            XCTAssertEqual(Set(after.keys), Set(before.keys), "opening pages must never add or remove files")
            for (relPath, beforeFP) in before.sorted(by: { $0.key < $1.key }) {
                let afterFP = try XCTUnwrap(after[relPath], "missing file after read-only tour: \(relPath)")
                XCTAssertEqual(afterFP.sha256, beforeFP.sha256, "bytes changed for \(relPath)")
                XCTAssertEqual(afterFP.modified, beforeFP.modified, "modification time changed for \(relPath)")
            }
        }
    }

    func testScriptedSessionProducesDeterministicFilesAndSettings() throws {
        let (manifestA, _) = try runScriptedSession()
        let dataA = try manifestA.jsonData()

        // Core invariants on the resulting library & settings.
        XCTAssertNotNil(manifestA.files["Alpha/.assets/diagram.png"])
        XCTAssertNotNil(manifestA.files["Beta/.assets/diagram.png"])
        XCTAssertNotNil(manifestA.files["Beta/System Diagram.md"])
        XCTAssertNil(manifestA.files["Alpha/System Diagram.md"])
        XCTAssertNotNil(manifestA.files["Scratchpad/Final Draft.md"])
        XCTAssertNotNil(manifestA.files["Scratchpad/Final Draft copy.md"])
        XCTAssertNotNil(manifestA.files["Scratchpad/Meeting Notes.md"])
        XCTAssertNil(manifestA.files["Scratchpad/Draft Note.md"])
        XCTAssertNotNil(manifestA.settings["pageTags"])
        XCTAssertNotNil(manifestA.settings["pinnedPages"])
        XCTAssertNotNil(manifestA.settings["notebookPageOrders"])
        XCTAssertNotNil(manifestA.settings["writingGoals"])

        let jsonText = try XCTUnwrap(String(data: dataA, encoding: .utf8))
        XCTAssertTrue(jsonText.contains("<LIB>"), "settings paths must be normalized to <LIB>")
        XCTAssertFalse(jsonText.contains("safety-session-root-"), "temp root path must never leak into manifest")

        if let dumpDir = ProcessInfo.processInfo.environment["TYPE_SAFETY_DUMP_DIR"], !dumpDir.isEmpty {
            let outDir = URL(fileURLWithPath: dumpDir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            try dataA.write(to: outDir.appendingPathComponent("manifest.json"), options: .atomic)
        } else {
            // Prove two independent sessions on separate temp paths produce byte-identical manifests.
            let (manifestB, _) = try runScriptedSession()
            let dataB = try manifestB.jsonData()
            XCTAssertEqual(dataA, dataB, "two runs on different temp roots must yield byte-identical manifest.json")
        }
    }

    func testComparatorDetectsSingleByteCorruptionOrSettingsDrift() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // TypeTests
            .deletingLastPathComponent() // repo root
        let script = repoRoot.appendingPathComponent("scripts/perf/compare-safety.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path), "comparator script must exist at \(script.path)")

        let dir = try makeTempDir("safety-compare")
        let baseFiles: [String: String] = [
            "Alpha/Architecture Overview.md": Self.sha256Hex(Data("# Architecture Overview\n\nBody.\n".utf8)),
            "Alpha/API Specification.md": Self.sha256Hex(Data("# API Specification\n\nDetails.\n".utf8)),
        ]
        let baseSettings: [String: Any] = [
            "notebookPageOrders": ["<LIB>/Alpha": ["Architecture Overview.md", "API Specification.md"]],
            "notebookPageSorts": ["<LIB>/Alpha": "manual"],
            "pageTags": ["<LIB>/Alpha/Architecture Overview.md": ["blue"]],
            "pinnedPages": ["<LIB>/Alpha/Architecture Overview.md"],
            "writingGoals": ["<LIB>/Alpha/Architecture Overview.md": 500],
        ]

        func writeManifest(_ name: String, files: [String: String], settings: [String: Any]) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try SafetyManifest(files: files, settings: settings).jsonData().write(to: url, options: .atomic)
            return url
        }

        func runComparator(_ a: URL, _ b: URL) throws -> (Int32, String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [script.path, a.path, b.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, output)
        }

        let baseline = try writeManifest("baseline.json", files: baseFiles, settings: baseSettings)
        let identical = try writeManifest("identical.json", files: baseFiles, settings: baseSettings)

        // 1. Identical manifests pass with exit 0.
        let (okCode, okOut) = try runComparator(baseline, identical)
        XCTAssertEqual(okCode, 0, "identical manifests must exit 0, output: \(okOut)")
        XCTAssertTrue(okOut.contains("OK:"), okOut)

        // 2. Single-byte file corruption is caught.
        var oneByteFiles = baseFiles
        oneByteFiles["Alpha/Architecture Overview.md"] = Self.sha256Hex(Data("# Architecture Overview\n\nBody!\n".utf8))
        let corrupted = try writeManifest("corrupted.json", files: oneByteFiles, settings: baseSettings)
        let (corruptCode, corruptOut) = try runComparator(baseline, corrupted)
        XCTAssertNotEqual(corruptCode, 0, "1-byte file corruption must fail")
        XCTAssertTrue(corruptOut.contains("Modified files"), corruptOut)
        XCTAssertTrue(corruptOut.contains("Alpha/Architecture Overview.md"), corruptOut)

        // 3. Extra file is caught.
        var extraFiles = baseFiles
        extraFiles["Alpha/Unexpected.md"] = Self.sha256Hex(Data("# Unexpected\n".utf8))
        let withExtra = try writeManifest("extra.json", files: extraFiles, settings: baseSettings)
        let (extraCode, extraOut) = try runComparator(baseline, withExtra)
        XCTAssertNotEqual(extraCode, 0, "extra file must fail")
        XCTAssertTrue(extraOut.contains("Extra files"), extraOut)
        XCTAssertTrue(extraOut.contains("Alpha/Unexpected.md"), extraOut)

        // 4. Missing file is caught.
        var missingFiles = baseFiles
        missingFiles.removeValue(forKey: "Alpha/API Specification.md")
        let withMissing = try writeManifest("missing.json", files: missingFiles, settings: baseSettings)
        let (missingCode, missingOut) = try runComparator(baseline, withMissing)
        XCTAssertNotEqual(missingCode, 0, "missing file must fail")
        XCTAssertTrue(missingOut.contains("Missing files"), missingOut)
        XCTAssertTrue(missingOut.contains("Alpha/API Specification.md"), missingOut)

        // 5. Settings drift is caught.
        var driftedSettings = baseSettings
        driftedSettings["pageTags"] = ["<LIB>/Alpha/Architecture Overview.md": ["blue", "red"]]
        let withDrift = try writeManifest("drift.json", files: baseFiles, settings: driftedSettings)
        let (driftCode, driftOut) = try runComparator(baseline, withDrift)
        XCTAssertNotEqual(driftCode, 0, "settings drift must fail")
        XCTAssertTrue(driftOut.contains("Settings drift"), driftOut)
        XCTAssertTrue(driftOut.contains("pageTags"), driftOut)
    }
}
