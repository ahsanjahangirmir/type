import XCTest
import SwiftUI
import AppKit
@testable import TypeApp

/// Deterministic reference screenshots and strict pixel-comparison checks for Type's main screens
/// (standalone editor view and library snapshot hosting the real `LibrarySidebar` + `EditorPane`
/// side-by-side; split view, toolbar, and Liquid Glass window chrome are checked separately)
/// across Light & Dark appearances and every `PaperTheme`.
///
/// - Normal `xcodebuild test` always runs `testVisualComparatorSelfTest` (fast, temp dir only),
///   proving identical renders pass and both 1-pixel edits and theme swaps fail the comparator.
/// - Set `TEST_RUNNER_TYPE_REFERENCE_DIR=/path/to/dir`:
///     - with `TEST_RUNNER_TYPE_REFERENCE_RECORD=1`: records reference PNGs for all themes x light/dark.
///     - without `RECORD=1`: compares newly rendered PNGs against existing references and writes
///       `<name>.actual.png` + `<name>.diff.png` under `<dir>/diffs/` on any pixel drift.
@MainActor
final class VisualReferenceTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var suites: [String] = []

    /// Strict channel tolerance (0...255). Verified at 0 (bit-exact) across repeat runs.
    nonisolated static let defaultMaxChannelTolerance = 0

    override func tearDown() {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        tempDirs = []
        suites = []
        Motion.overrideReduced = nil
        super.tearDown()
    }

    // MARK: - Pixel Comparator

    struct PixelDiffResult {
        let matchesDimensions: Bool
        let widthA: Int
        let heightA: Int
        let widthB: Int
        let heightB: Int
        let totalPixels: Int
        let changedPixels: Int
        let pixelsAboveTolerance: Int
        let meanRGBDelta: Double
        let maxChannelDelta: Int
        let diffPNGData: Data?

        func passed(maxChannelTolerance: Int) -> Bool {
            matchesDimensions && maxChannelDelta <= maxChannelTolerance && pixelsAboveTolerance == 0
        }

        var summary: String {
            if !matchesDimensions {
                return "dimensions mismatch: \(widthA)x\(heightA) vs \(widthB)x\(heightB)"
            }
            return String(
                format: "dims=%dx%d changedPixels=%d/%d pixelsAboveTol=%d meanRGBDelta=%.4f maxChannelDelta=%d",
                widthA, heightA, changedPixels, totalPixels, pixelsAboveTolerance, meanRGBDelta, maxChannelDelta
            )
        }
    }

    enum PixelComparator {
        struct RGBAImage {
            let width: Int
            let height: Int
            let bytes: [UInt8] // RGBA premultipliedLast, sRGB, 4 bytes/pixel
        }

        static func decodePNG(_ data: Data) throws -> RGBAImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw NSError(domain: "PixelComparator", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to decode PNG data"])
            }
            let width = cgImage.width
            let height = cgImage.height
            let bytesPerRow = width * 4
            var bytes = [UInt8](repeating: 0, count: height * bytesPerRow)
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: &bytes,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw NSError(domain: "PixelComparator", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create sRGB CGContext"])
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return RGBAImage(width: width, height: height, bytes: bytes)
        }

        static func encodePNG(_ image: RGBAImage) throws -> Data {
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: Data(image.bytes) as CFData),
                  let cgImage = CGImage(
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    bytesPerRow: image.width * 4,
                    space: colorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: false,
                    intent: .defaultIntent
                  ) else {
                throw NSError(domain: "PixelComparator", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to construct CGImage"])
            }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "PixelComparator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
            }
            return png
        }

        static func compare(
            expectedPNG: Data,
            actualPNG: Data,
            maxChannelTolerance: Int = VisualReferenceTests.defaultMaxChannelTolerance
        ) throws -> PixelDiffResult {
            let a = try decodePNG(expectedPNG)
            let b = try decodePNG(actualPNG)
            guard a.width == b.width, a.height == b.height else {
                return PixelDiffResult(
                    matchesDimensions: false,
                    widthA: a.width, heightA: a.height,
                    widthB: b.width, heightB: b.height,
                    totalPixels: a.width * a.height,
                    changedPixels: a.width * a.height,
                    pixelsAboveTolerance: a.width * a.height,
                    meanRGBDelta: 255.0,
                    maxChannelDelta: 255,
                    diffPNGData: nil
                )
            }

            let totalPixels = a.width * a.height
            var changedPixels = 0
            var pixelsAboveTolerance = 0
            var rgbDeltaSum: Double = 0
            var maxDelta = 0
            var diffBytes = [UInt8](repeating: 0, count: a.bytes.count)

            for p in 0..<totalPixels {
                let i = p * 4
                let dr = abs(Int(a.bytes[i]) - Int(b.bytes[i]))
                let dg = abs(Int(a.bytes[i + 1]) - Int(b.bytes[i + 1]))
                let db = abs(Int(a.bytes[i + 2]) - Int(b.bytes[i + 2]))
                let da = abs(Int(a.bytes[i + 3]) - Int(b.bytes[i + 3]))

                let pixelMax = max(max(dr, dg), max(db, da))
                if pixelMax > maxDelta { maxDelta = pixelMax }
                rgbDeltaSum += Double(dr + dg + db) / 3.0

                if pixelMax > 0 {
                    changedPixels += 1
                }
                if pixelMax > maxChannelTolerance {
                    pixelsAboveTolerance += 1
                    // Highlight regressions in bright magenta.
                    diffBytes[i] = 255
                    diffBytes[i + 1] = 0
                    diffBytes[i + 2] = 255
                    diffBytes[i + 3] = 255
                } else {
                    // Dimmed grayscale backdrop so diff location is immediately legible.
                    let luma = UInt8((Int(b.bytes[i]) + Int(b.bytes[i + 1]) + Int(b.bytes[i + 2])) / 6)
                    diffBytes[i] = luma
                    diffBytes[i + 1] = luma
                    diffBytes[i + 2] = luma
                    diffBytes[i + 3] = 255
                }
            }

            let meanRGB = totalPixels > 0 ? rgbDeltaSum / Double(totalPixels) : 0
            let diffPNG: Data? = changedPixels > 0
                ? try encodePNG(RGBAImage(width: a.width, height: a.height, bytes: diffBytes))
                : nil

            return PixelDiffResult(
                matchesDimensions: true,
                widthA: a.width, heightA: a.height,
                widthB: b.width, heightB: b.height,
                totalPixels: totalPixels,
                changedPixels: changedPixels,
                pixelsAboveTolerance: pixelsAboveTolerance,
                meanRGBDelta: meanRGB,
                maxChannelDelta: maxDelta,
                diffPNGData: diffPNG
            )
        }

        /// Returns a copy of `pngData` with a single pixel mutated by `delta` in the red channel.
        static func mutateSinglePixel(_ pngData: Data, x: Int, y: Int, delta: Int = 24) throws -> Data {
            var img = try decodePNG(pngData)
            let clampedX = min(max(0, x), img.width - 1)
            let clampedY = min(max(0, y), img.height - 1)
            let i = (clampedY * img.width + clampedX) * 4
            var bytes = img.bytes
            let orig = Int(bytes[i])
            bytes[i] = UInt8(orig >= delta ? orig - delta : min(255, orig + delta))
            bytes[i + 3] = 255
            img = RGBAImage(width: img.width, height: img.height, bytes: bytes)
            return try encodePNG(img)
        }

        /// Number of distinct RGB colors sampled in the image (sanity check that render isn't blank).
        static func distinctRGBCount(_ pngData: Data) throws -> Int {
            let img = try decodePNG(pngData)
            var colors = Set<UInt32>()
            let stride = max(1, (img.width * img.height) / 10_000)
            var p = 0
            while p < img.width * img.height {
                let i = p * 4
                let rgb = (UInt32(img.bytes[i]) << 16) | (UInt32(img.bytes[i + 1]) << 8) | UInt32(img.bytes[i + 2])
                colors.insert(rgb)
                p += stride
            }
            return colors.count
        }
    }

    // MARK: - Deterministic Fixtures & Rendering

    private let referenceMarkdown = """
    # Field Notes

    Clear prose with **strong emphasis**, *italics*, `inline_code`, ==highlights==, and [a reference](https://example.com).

    ## Checklist

    - Gather synthetic fixtures
    - Compare rendered pixels across themes
        - Verify light and dark palettes
    1. First ordered item
    2. Second ordered item
    - [x] Confirm deterministic layout
    - [ ] Review visual diffs

    > Typography and spacing must stay identical across refactors.

    | Screen | Light | Dark |
    | --- | --- | --- |
    | Editor | Checked | Checked |
    | Library | Checked | Checked |

    ```swift
    let status = "identical"
    ```

    ---

    Closing paragraph.
    """

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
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

    private func capturePNG(of host: NSView) throws -> Data {
        host.layoutSubtreeIfNeeded()
        let rect = host.bounds
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private static func pinnedEditorConfig(theme: PaperTheme) -> EditorConfig {
        EditorConfig(
            fontChoice: .serif,
            customFontFamily: "Charter",
            fontSize: 17,
            lineHeight: 1.45,
            paragraphSpacing: true,
            textWidth: .medium,
            direction: .natural,
            caretColor: .theme,
            hideCaret: true,
            selectionColor: .theme,
            selectionCustomHex: "#FF9F0A59",
            focusMode: false,
            focusOpacity: 0.25,
            typewriterScrolling: false,
            smartQuotes: false,
            smartDashes: false,
            smartEllipses: false,
            smartArrows: false,
            autoCapitalize: false,
            continueLists: true,
            typingSounds: false,
            commentTint: .green,
            smoothTyping: false,
            theme: theme,
            headingFamily: "",
            codeFamily: "",
            bodyWeight: .regular,
            fontCatalogueVersion: 0
        )
    }

    private func renderEditor(theme: PaperTheme, dark: Bool) throws -> Data {
        Motion.overrideReduced = true
        let config = Self.pinnedEditorConfig(theme: theme)

        let controller = EditorController()
        let size = CGSize(width: 820, height: 960)
        let view = EditorTextView(text: .constant(referenceMarkdown), config: config, controller: controller, baseURL: nil)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: theme.nsColor))
            .preferredColorScheme(dark ? .dark : .light)

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.layoutIfNeeded()
        defer {
            window.contentView = nil
            window.close()
            spin(0.05)
        }

        XCTAssertTrue(waitUntil(timeout: 2.0) { controller.textView != nil }, "editor text view must mount")
        for _ in 0..<5 { spin(0.05) }
        return try capturePNG(of: host)
    }

    private struct VisualLibraryContext {
        let root: URL
        let alpha: URL
        let openPage: URL
        let pinnedPage: URL
    }

    private struct SavedAppSettings {
        let theme: PaperTheme
        let appearance: AppearanceChoice
        let autoHideChrome: Bool
        let fontChoice: FontChoice
        let customFontFamily: String
        let headingFontFamily: String
        let codeFontFamily: String
        let bodyWeight: BodyWeight
        let fontSize: Double
        let zoom: Double
        let lineHeight: Double
        let paragraphSpacing: Bool
        let textWidth: TextWidth
        let direction: WritingDirection
        let caretColor: CaretColor
        let hideCaret: Bool
        let selectionColor: SelectionColor
        let selectionCustomHex: String
        let smoothTyping: Bool
        let commentTint: CommentTint
        let focusMode: Bool
        let focusOpacity: Double
        let typewriterScrolling: Bool
        let smartQuotes: Bool
        let smartDashes: Bool
        let smartEllipses: Bool
        let smartArrows: Bool
        let autoCapitalize: Bool
        let continueLists: Bool
        let typingSounds: Bool
        let pageSort: PageSort
        let notebookOrder: [String]
        let showStats: Bool
        let showCharacters: Bool
        let countSpaces: Bool
        let showReadingTime: Bool
        let wordsPerMinute: Double
        let fontNotice: (name: String, id: Int)?

        init(from settings: AppSettings) {
            theme = settings.theme
            appearance = settings.appearance
            autoHideChrome = settings.autoHideChrome
            fontChoice = settings.fontChoice
            customFontFamily = settings.customFontFamily
            headingFontFamily = settings.headingFontFamily
            codeFontFamily = settings.codeFontFamily
            bodyWeight = settings.bodyWeight
            fontSize = settings.fontSize
            zoom = settings.zoom
            lineHeight = settings.lineHeight
            paragraphSpacing = settings.paragraphSpacing
            textWidth = settings.textWidth
            direction = settings.direction
            caretColor = settings.caretColor
            hideCaret = settings.hideCaret
            selectionColor = settings.selectionColor
            selectionCustomHex = settings.selectionCustomHex
            smoothTyping = settings.smoothTyping
            commentTint = settings.commentTint
            focusMode = settings.focusMode
            focusOpacity = settings.focusOpacity
            typewriterScrolling = settings.typewriterScrolling
            smartQuotes = settings.smartQuotes
            smartDashes = settings.smartDashes
            smartEllipses = settings.smartEllipses
            smartArrows = settings.smartArrows
            autoCapitalize = settings.autoCapitalize
            continueLists = settings.continueLists
            typingSounds = settings.typingSounds
            pageSort = settings.pageSort
            notebookOrder = settings.notebookOrder
            showStats = settings.showStats
            showCharacters = settings.showCharacters
            countSpaces = settings.countSpaces
            showReadingTime = settings.showReadingTime
            wordsPerMinute = settings.wordsPerMinute
            fontNotice = settings.fontNotice
        }

        func restore(to settings: AppSettings) {
            settings.theme = theme
            settings.appearance = appearance
            settings.autoHideChrome = autoHideChrome
            settings.fontChoice = fontChoice
            settings.customFontFamily = customFontFamily
            settings.headingFontFamily = headingFontFamily
            settings.codeFontFamily = codeFontFamily
            settings.bodyWeight = bodyWeight
            settings.fontSize = fontSize
            settings.zoom = zoom
            settings.lineHeight = lineHeight
            settings.paragraphSpacing = paragraphSpacing
            settings.textWidth = textWidth
            settings.direction = direction
            settings.caretColor = caretColor
            settings.hideCaret = hideCaret
            settings.selectionColor = selectionColor
            settings.selectionCustomHex = selectionCustomHex
            settings.smoothTyping = smoothTyping
            settings.commentTint = commentTint
            settings.focusMode = focusMode
            settings.focusOpacity = focusOpacity
            settings.typewriterScrolling = typewriterScrolling
            settings.smartQuotes = smartQuotes
            settings.smartDashes = smartDashes
            settings.smartEllipses = smartEllipses
            settings.smartArrows = smartArrows
            settings.autoCapitalize = autoCapitalize
            settings.continueLists = continueLists
            settings.typingSounds = typingSounds
            settings.pageSort = pageSort
            settings.notebookOrder = notebookOrder
            settings.showStats = showStats
            settings.showCharacters = showCharacters
            settings.countSpaces = countSpaces
            settings.showReadingTime = showReadingTime
            settings.wordsPerMinute = wordsPerMinute
            settings.fontNotice = fontNotice
        }
    }

    /// Sets up an isolated temporary library for rendering `LibraryScreenHost`.
    /// Note: `PageArrangement.shared` skips `UserDefaults.standard` when `AppSettings.isTestHost`
    /// is true, so pinning pages here never writes to `com.ajm.type`. `PageTags.shared` lacks that
    /// guard, so we intentionally do NOT mutate `PageTags.shared` (keeping `com.ajm.type` untouched).
    private func withVisualLibrary<T>(_ body: (VisualLibraryContext) throws -> T) throws -> T {
        let lib = LibraryStore.shared
        XCTAssertFalse(lib.rootURL.path.contains("/Documents/"), "never touch the real library")
        guard !lib.rootURL.path.contains("/Documents/") else { throw CocoaError(.fileNoSuchFile) }

        let root = try makeTempDir("visual-ref-lib")
        let suite = "type-visual-ref-\(UUID().uuidString)"
        suites.append(suite)
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))

        let alpha = root.appendingPathComponent("Alpha", isDirectory: true).standardizedFileURL
        let beta = root.appendingPathComponent("Beta", isDirectory: true).standardizedFileURL
        let archive = root.appendingPathComponent("Archive", isDirectory: true).standardizedFileURL
        let pinnedPage = alpha.appendingPathComponent("Pinned Summary.md").standardizedFileURL
        let openPage = alpha.appendingPathComponent("Field Notes.md").standardizedFileURL
        let thirdPage = alpha.appendingPathComponent("Reading Queue.md").standardizedFileURL
        let betaPage = beta.appendingPathComponent("Roadmap.md").standardizedFileURL
        let archivePage = archive.appendingPathComponent("Changelog.md").standardizedFileURL

        let savedRoot = lib.rootURL
        let savedTags = lib.tags
        let savedArrangement = lib.arrangement
        let savedTrash = lib.trash
        let savedGoalDefaults = GoalStore.defaults
        let settings = AppSettings.shared
        let savedSettings = SavedAppSettings(from: settings)

        // Register teardown BEFORE mutating any globals or writing fixtures so an early throw
        // can never leak state. Restore the root and settle open windows BEFORE restoring
        // `GoalStore.defaults` / `lib.tags` / `lib.arrangement` / `lib.trash`.
        defer {
            lib.saveAll()
            PageArrangement.shared.setPinned(false, pinnedPage)
            PageArrangement.shared.forgetNotebook(alpha)
            PageArrangement.shared.forgetNotebook(beta)
            PageArrangement.shared.forgetNotebook(archive)
            lib.setRoot(savedRoot)
            savedSettings.restore(to: settings)
            spin(0.3)
            GoalStore.defaults = savedGoalDefaults
            lib.tags = savedTags
            lib.arrangement = savedArrangement
            lib.trash = savedTrash
            Motion.overrideReduced = nil
            UserDefaults().removePersistentDomain(forName: suite)
        }

        Motion.overrideReduced = true
        settings.autoHideChrome = false
        settings.fontChoice = .serif
        settings.customFontFamily = "Charter"
        settings.headingFontFamily = ""
        settings.codeFontFamily = ""
        settings.bodyWeight = .regular
        settings.fontSize = 17
        settings.zoom = 1.0
        settings.lineHeight = 1.45
        settings.paragraphSpacing = true
        settings.textWidth = .medium
        settings.direction = .natural
        settings.caretColor = .theme
        settings.hideCaret = true
        settings.selectionColor = .theme
        settings.selectionCustomHex = "#FF9F0A59"
        settings.smoothTyping = false
        settings.commentTint = .green
        settings.focusMode = false
        settings.focusOpacity = 0.25
        settings.typewriterScrolling = false
        settings.smartQuotes = false
        settings.smartDashes = false
        settings.smartEllipses = false
        settings.smartArrows = false
        settings.autoCapitalize = false
        settings.continueLists = true
        settings.typingSounds = false
        settings.pageSort = .name
        settings.notebookOrder = ["Alpha", "Beta", "Archive"]
        settings.showStats = false
        settings.showCharacters = true
        settings.countSpaces = false
        settings.showReadingTime = true
        settings.wordsPerMinute = 270
        settings.fontNotice = nil

        lib.tags = PageTags(defaults: isolatedDefaults)
        lib.trash = { try FileManager.default.removeItem(at: $0); return nil }
        GoalStore.defaults = isolatedDefaults

        let fm = FileManager.default
        for dir in [alpha, beta, archive] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fixedDate = Date(timeIntervalSince1970: 1_750_000_000) // 2025-06-15, stable formatted date
        let files: [(URL, String)] = [
            (pinnedPage, "# Pinned Summary\n\nKey highlights pinned at the top of the notebook.\n"),
            (openPage, referenceMarkdown),
            (thirdPage, "# Reading Queue\n\n- Typography notes\n- Performance targets\n"),
            (betaPage, "# Roadmap\n\nUpcoming milestones.\n"),
            (archivePage, "# Changelog\n\nArchived milestones.\n"),
        ]
        for (url, content) in files {
            try Data(content.utf8).write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate: fixedDate], ofItemAtPath: url.path)
        }

        lib.setRoot(root)
        PageArrangement.shared.setPinned(true, pinnedPage)

        return try body(VisualLibraryContext(root: root, alpha: alpha, openPage: openPage, pinnedPage: pinnedPage))
    }

    /// Hosts the real `LibrarySidebar` + `EditorPane` (with `PageModel`) side-by-side
    /// with a deterministic theme backdrop so macOS Liquid Glass / `NavigationSplitView` never
    /// samples behind-the-window desktop pixels or drops subviews in `cacheDisplay`.
    /// Split view, toolbar, and Liquid Glass window chrome are checked separately.
    private struct LibraryScreenHost: View {
        @ObservedObject var state: LibraryWindowState
        @ObservedObject var page: PageModel
        @ObservedObject var controller: EditorController
        let theme: PaperTheme
        let dark: Bool

        var body: some View {
            let sidebarBG = theme.palette.chrome ?? NSColor.windowBackgroundColor
            HStack(spacing: 0) {
                LibrarySidebar(state: state)
                    .frame(width: 270)
                    .background(Color(nsColor: sidebarBG))
                Rectangle()
                    .fill(Color(nsColor: theme.palette.rule))
                    .frame(width: 1)
                EditorPane(
                    text: $page.text,
                    controller: controller,
                    fileURL: page.url,
                    undoManager: page.undoManager,
                    documentID: ObjectIdentifier(page),
                    inLibrary: true,
                    showOutline: .constant(false),
                    onNewPage: {}
                )
            }
            .preferredColorScheme(dark ? .dark : .light)
        }
    }

    private func renderLibraryWindow(context: VisualLibraryContext, theme: PaperTheme, dark: Bool) throws -> Data {
        let settings = AppSettings.shared
        settings.theme = theme
        settings.appearance = dark ? .dark : .light

        let state = LibraryWindowState()
        let controller = EditorController()
        state.editor = controller
        state.columns = .all
        state.notebookListOpen = false
        state.notebook = context.alpha
        state.page = context.openPage
        let page = LibraryStore.shared.page(for: context.openPage)

        let size = CGSize(width: 1120, height: 740)
        let rootView = LibraryScreenHost(state: state, page: page, controller: controller, theme: theme, dark: dark)
            .environmentObject(settings)
            .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            spin(0.05)
        }

        XCTAssertTrue(waitUntil(timeout: 3.0) { controller.textView != nil },
                      "Library screen should mount TypeTextView")
        let tv = try XCTUnwrap(controller.textView)
        XCTAssertTrue(waitUntil(timeout: 2.0) { tv.string == self.referenceMarkdown },
                      "Library screen should load Field Notes.md")
        // Wait for async DocumentAnalysis + heading rail marks so HeadingRail is deterministic.
        XCTAssertTrue(waitUntil(timeout: 2.0) { controller.rail.headings.count >= 2 },
                      "Heading rail should populate both headings before capture")
        for _ in 0..<4 { spin(0.05) }
        return try capturePNG(of: host)
    }

    // MARK: - Tests

    /// Fast deterministic self-test that always runs during `xcodebuild test`:
    /// proves identical renders pass pixel comparison, and both a 1-pixel mutation and a theme
    /// swap fail the comparator with a diff PNG.
    func testVisualComparatorSelfTest() throws {
        let outDir = try makeTempDir("visual-selftest")

        try withVisualLibrary { ctx in
            // 1. Identical renders (Editor + LibraryWindow, Light & Dark) must match within strict tolerance.
            let editorLight1 = try renderEditor(theme: .paper, dark: false)
            let editorLight2 = try renderEditor(theme: .paper, dark: false)
            XCTAssertGreaterThan(try PixelComparator.distinctRGBCount(editorLight1), 10, "editor light render must not be blank")
            let editorLightDiff = try PixelComparator.compare(expectedPNG: editorLight1, actualPNG: editorLight2)
            XCTAssertTrue(editorLightDiff.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                          "identical editor light renders drifted: \(editorLightDiff.summary)")

            let editorDark1 = try renderEditor(theme: .slate, dark: true)
            let editorDark2 = try renderEditor(theme: .slate, dark: true)
            XCTAssertGreaterThan(try PixelComparator.distinctRGBCount(editorDark1), 10, "editor dark render must not be blank")
            let editorDarkDiff = try PixelComparator.compare(expectedPNG: editorDark1, actualPNG: editorDark2)
            XCTAssertTrue(editorDarkDiff.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                          "identical editor dark renders drifted: \(editorDarkDiff.summary)")

            let libraryLight1 = try renderLibraryWindow(context: ctx, theme: .paper, dark: false)
            let libraryLight2 = try renderLibraryWindow(context: ctx, theme: .paper, dark: false)
            XCTAssertGreaterThan(try PixelComparator.distinctRGBCount(libraryLight1), 10, "library light render must not be blank")
            let libraryLightDiff = try PixelComparator.compare(expectedPNG: libraryLight1, actualPNG: libraryLight2)
            XCTAssertTrue(libraryLightDiff.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                          "identical library light renders drifted: \(libraryLightDiff.summary)")

            let libraryDark1 = try renderLibraryWindow(context: ctx, theme: .slate, dark: true)
            let libraryDark2 = try renderLibraryWindow(context: ctx, theme: .slate, dark: true)
            XCTAssertGreaterThan(try PixelComparator.distinctRGBCount(libraryDark1), 10, "library dark render must not be blank")
            let libraryDarkDiff = try PixelComparator.compare(expectedPNG: libraryDark1, actualPNG: libraryDark2)
            XCTAssertTrue(libraryDarkDiff.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                          "identical library dark renders drifted: \(libraryDarkDiff.summary)")

            // 2. Modifying a single pixel must FAIL the comparator and produce a diff PNG.
            let onePixelMutated = try PixelComparator.mutateSinglePixel(editorLight1, x: 100, y: 100, delta: 24)
            let onePixelResult = try PixelComparator.compare(expectedPNG: editorLight1, actualPNG: onePixelMutated)
            XCTAssertFalse(onePixelResult.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                           "1-pixel mutation must fail comparator")
            XCTAssertEqual(onePixelResult.changedPixels, 1)
            XCTAssertGreaterThanOrEqual(onePixelResult.maxChannelDelta, 24)
            let diffPNG = try XCTUnwrap(onePixelResult.diffPNGData, "failing comparison must emit diff PNG data")
            let diffURL = outDir.appendingPathComponent("one-pixel-diff.png")
            try diffPNG.write(to: diffURL, options: .atomic)
            XCTAssertTrue(FileManager.default.fileExists(atPath: diffURL.path))

            // 3. Swapping themes must FAIL the comparator decisively.
            let editorSepiaLight = try renderEditor(theme: .sepia, dark: false)
            let themeSwapResult = try PixelComparator.compare(expectedPNG: editorLight1, actualPNG: editorSepiaLight)
            XCTAssertFalse(themeSwapResult.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance),
                           "swapping theme from paper to sepia must fail comparator")
            XCTAssertGreaterThan(themeSwapResult.changedPixels, 10_000)
            XCTAssertGreaterThan(themeSwapResult.meanRGBDelta, 1.0)
        }
    }

    /// Full theme x appearance reference matrix (`PaperTheme.allCases` x Light/Dark x Editor/LibraryScreenHost).
    /// Set `TEST_RUNNER_TYPE_REFERENCE_DIR` to run (plus `TEST_RUNNER_TYPE_REFERENCE_RECORD=1` to record).
    func testReferenceScreenshotsAcrossAllThemesAndAppearances() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["TYPE_REFERENCE_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_TYPE_REFERENCE_DIR to record or verify reference screenshots")
        }
        let refDir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let record = ProcessInfo.processInfo.environment["TYPE_REFERENCE_RECORD"] == "1"
        try FileManager.default.createDirectory(at: refDir, withIntermediateDirectories: true)
        let diffsDir = refDir.appendingPathComponent("diffs", isDirectory: true)

        try withVisualLibrary { ctx in
            var failures: [String] = []
            for theme in PaperTheme.allCases {
                for dark in [false, true] {
                    let mode = dark ? "dark" : "light"
                    let cases: [(String, Data)] = [
                        ("editor-\(theme.rawValue)-\(mode)", try renderEditor(theme: theme, dark: dark)),
                        ("library-\(theme.rawValue)-\(mode)", try renderLibraryWindow(context: ctx, theme: theme, dark: dark)),
                    ]
                    for (name, actualPNG) in cases {
                        let refURL = refDir.appendingPathComponent("\(name).png")
                        if record {
                            try actualPNG.write(to: refURL, options: .atomic)
                            continue
                        }
                        guard FileManager.default.fileExists(atPath: refURL.path) else {
                            failures.append("\(name): missing reference PNG at \(refURL.path)")
                            continue
                        }
                        let expectedPNG = try Data(contentsOf: refURL)
                        let result = try PixelComparator.compare(expectedPNG: expectedPNG, actualPNG: actualPNG)
                        if !result.passed(maxChannelTolerance: Self.defaultMaxChannelTolerance) {
                            try FileManager.default.createDirectory(at: diffsDir, withIntermediateDirectories: true)
                            try actualPNG.write(to: diffsDir.appendingPathComponent("\(name).actual.png"), options: .atomic)
                            if let diffData = result.diffPNGData {
                                try diffData.write(to: diffsDir.appendingPathComponent("\(name).diff.png"), options: .atomic)
                            }
                            failures.append("\(name): \(result.summary) (diff in \(diffsDir.path))")
                        }
                    }
                }
            }
            XCTAssertTrue(failures.isEmpty, "Visual reference drift detected:\n" + failures.joined(separator: "\n"))
        }
    }
}
