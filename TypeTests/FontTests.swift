import XCTest
import AppKit
import SwiftUI
import CoreText
@testable import TypeApp

/// The font catalogue: scanning a folder of families, sorting them into kinds, loading them
/// into Type only, and using them for body, heading and code text and in exports.
@MainActor
final class FontTests: XCTestCase {
    private var root: URL!
    private var savedFamilies: [CatalogueFamily] = []
    private let supplemental = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FontTests-\(UUID().uuidString)", isDirectory: true)
        savedFamilies = FontCatalogue.families
        // A small catalogue built from fonts every Mac has, laid out like the real one.
        try place("Georgia.ttf", in: "Georgia/Desktop")
        try place("Georgia Bold.ttf", in: "Georgia/Desktop")
        try place("Georgia Italic.ttf", in: "Georgia/Desktop")
        try place("Georgia.ttf", in: "Georgia/Web")              // the same face again: kept once
        try place("Courier New.ttf", in: "Courier New")
        try place("Arial.ttf", in: "Arial")
        try place("Brush Script.ttf", in: "Brush Script")
        try place("Impact.ttf", in: "Impact")
        try place("Arial Bold.ttf", in: "Arial Heavy")           // same family in a second folder: merged
    }

    override func tearDown() async throws {
        FontCatalogue.setFamilies(savedFamilies)
        try? FileManager.default.removeItem(at: root)
    }

    private func place(_ file: String, in folder: String) throws {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: supplemental.appendingPathComponent(file), to: dir.appendingPathComponent(file))
    }

    private func scanned() -> [String: CatalogueFamily] {
        Dictionary(uniqueKeysWithValues: FontCatalogue.scan(root: root).map { ($0.family, $0) })
    }

    func testScanFindsFamiliesAndSortsThemIntoKinds() throws {
        let families = scanned()
        XCTAssertEqual(families["Georgia"]?.category, .serif)
        XCTAssertEqual(families["Courier New"]?.category, .mono)
        XCTAssertEqual(families["Arial"]?.category, .sans)
        XCTAssertEqual(families["Brush Script MT"]?.category, .script)
        XCTAssertEqual(families["Impact"]?.isDisplay, true, "very condensed faces are flagged as display")
        XCTAssertEqual(families["Georgia"]?.name, "Georgia", "a folder with one family shows the folder's name")
    }

    func testDuplicateFacesAreKeptOnceAndFamiliesInTwoFoldersMerge() throws {
        let families = scanned()
        let georgia = try XCTUnwrap(families["Georgia"])
        XCTAssertEqual(georgia.faces.count, 3)
        XCTAssertTrue(georgia.faces.allSatisfy { $0.path.contains("/Desktop/") }, "desktop files win over web copies")
        let arial = try XCTUnwrap(families["Arial"])
        XCTAssertEqual(Set(arial.faces.map(\.weight)), [400, 700])
        XCTAssertEqual(FontCatalogue.scan(root: root).filter { $0.family == "Arial" }.count, 1)
    }

    func testNearestFaceAndWeights() throws {
        let georgia = try XCTUnwrap(scanned()["Georgia"])
        XCTAssertEqual(georgia.face(weight: 700, italic: false)?.weight, 700)
        XCTAssertEqual(georgia.face(weight: 400, italic: true)?.italic, true)
        XCTAssertEqual(georgia.face(weight: 700, italic: true)?.italic, true, "the closest italic when there's no bold italic")
        XCTAssertTrue(georgia.hasWeight(400))
        XCTAssertFalse(georgia.hasWeight(300))
    }

    func testScanningNeverChangesTheCatalogue() throws {
        func listing() throws -> [String: Date] {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])!.allObjects as! [URL]
            return Dictionary(uniqueKeysWithValues: try files.map { ($0.path, try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!) })
        }
        let before = try listing()
        let families = FontCatalogue.scan(root: root)
        FontCatalogue.setFamilies(families)
        XCTAssertTrue(FontCatalogue.ensureRegistered("Georgia"))
        XCTAssertEqual(try listing(), before)
    }

    func testRegistrationIsForTypeOnly() throws {
        FontCatalogue.setFamilies(FontCatalogue.scan(root: root))
        XCTAssertTrue(FontCatalogue.ensureRegistered("Courier New"))
        let available = CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []
        XCTAssertTrue(available.contains { $0.path.hasPrefix(root.path) }, "registered for this process")
        XCTAssertTrue(FontCatalogue.ensureRegistered("Courier New"), "registering again is harmless")
        XCTAssertFalse(FontCatalogue.ensureRegistered("Not A Real Family"))
    }

    func testMissingFamilyFallsBackToTheSystemFont() {
        let font = MarkdownStyler.baseFont(choice: .custom, family: "Gone Since Last Week", size: 16)
        XCTAssertEqual(font.familyName, NSFont.systemFont(ofSize: 16).familyName)
    }

    func testEditorUsesHeadingCodeFontsAndWeight() throws {
        let e = RegressionEditor("# Title\n\nBody text and `code`\n") {
            $0.headingFamily = "Georgia"
            $0.codeFamily = "Courier New"
            $0.bodyWeight = .light
        }
        let storage = e.tv.textStorage!
        let ns = e.text as NSString
        let heading = storage.attribute(.font, at: ns.range(of: "Title").location, effectiveRange: nil) as! NSFont
        let code = storage.attribute(.font, at: ns.range(of: "code").location, effectiveRange: nil) as! NSFont
        let body = storage.attribute(.font, at: ns.range(of: "Body").location, effectiveRange: nil) as! NSFont
        XCTAssertEqual(heading.familyName, "Georgia")
        XCTAssertTrue(heading.fontDescriptor.symbolicTraits.contains(.bold), "headings stay bold in their own family")
        XCTAssertEqual(code.familyName, "Courier New")
        let weight = (body.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat ?? 0
        XCTAssertLessThan(weight, 0, "light body text")
    }

    func testTextSizeNeverTouchesTheMarkdown() {
        let markdown = "# Title\n\nSome **bold** words.\n"
        let small = RegressionEditor(markdown) { $0.fontSize = 12 }
        let large = RegressionEditor(markdown) { $0.fontSize = 36 }
        XCTAssertEqual(small.text, markdown)
        XCTAssertEqual(large.text, markdown)
        let a = small.tv.textStorage!.attribute(.font, at: 12, effectiveRange: nil) as! NSFont
        let b = large.tv.textStorage!.attribute(.font, at: 12, effectiveRange: nil) as! NSFont
        XCTAssertEqual(b.pointSize / a.pointSize, 3, accuracy: 0.1)
    }

    func testCyclingGoesThroughFavouritesThenTheCatalogue() {
        let settings = AppSettings.shared
        let saved = (settings.fontChoice, settings.customFontFamily, settings.favoriteFonts, settings.fontNotice)
        defer { settings.fontChoice = saved.0; settings.customFontFamily = saved.1; settings.favoriteFonts = saved.2; settings.fontNotice = saved.3 }
        let families = FontCatalogue.scan(root: root)

        settings.favoriteFonts = ["Georgia", "Courier New"]
        settings.setFont("Georgia", for: .body)
        settings.cycleBodyFont(by: 1, families: families)
        XCTAssertEqual(settings.fontToken(.body), "Courier New")
        settings.cycleBodyFont(by: 1, families: families)
        XCTAssertEqual(settings.fontToken(.body), "Georgia", "wraps around")
        settings.cycleBodyFont(by: -1, families: families)
        XCTAssertEqual(settings.fontToken(.body), "Courier New")
        XCTAssertEqual(settings.fontNotice?.name, "Courier New")

        settings.favoriteFonts = []
        settings.setFont("system:serif", for: .body)
        settings.cycleBodyFont(by: 1, families: families)
        XCTAssertEqual(settings.fontToken(.body), families.first?.family, "with nothing starred, cycles the catalogue")
    }

    func testBodyTokensRoundTrip() {
        let settings = AppSettings.shared
        let saved = (settings.fontChoice, settings.customFontFamily)
        defer { settings.fontChoice = saved.0; settings.customFontFamily = saved.1 }
        settings.setFont("system:rounded", for: .body)
        XCTAssertEqual(settings.fontChoice, .rounded)
        settings.setFont("Avenir Next", for: .body)
        XCTAssertEqual(settings.fontChoice, .custom)
        XCTAssertEqual(settings.fontToken(.body), "Avenir Next")
    }

    func testExportsEmbedCatalogueFonts() {
        FontCatalogue.setFamilies(FontCatalogue.scan(root: root))
        let html = Exporter.htmlDocument(markdown: "# Hi\n\n`x`", title: "T", fontChoice: .custom, customFamily: "Georgia",
                                         target: .paged, headingFamily: "Arial", codeFamily: "Courier New")
        XCTAssertTrue(html.contains("@font-face { font-family: \"Georgia\""))
        XCTAssertTrue(html.contains("@font-face { font-family: \"Courier New\""))
        XCTAssertTrue(html.contains("h1, h2, h3, h4, h5, h6 { font-family: \"Arial\""))
        let rich = Exporter.htmlDocument(markdown: "x", title: "T", fontChoice: .custom, customFamily: "Georgia",
                                         target: .richText, headingFamily: "", codeFamily: "")
        XCTAssertFalse(rich.contains("@font-face"), "Word documents name the font instead")
    }

    func testPickerListsBuiltInsCatalogueAndInstalled() {
        let families = FontCatalogue.scan(root: root)
        let body = FontOptions.list(for: .body, families: families, installed: ["Avenir Next", "Georgia"])
        XCTAssertEqual(body.first?.id, "system:serif")
        XCTAssertTrue(body.contains { $0.id == "Georgia" && $0.source == .catalogue })
        XCTAssertFalse(body.contains { $0.id == "Georgia" && $0.source == .installed }, "a catalogue family isn't listed twice")
        XCTAssertTrue(body.contains { $0.id == "Avenir Next" && $0.source == .installed })
        XCTAssertEqual(FontOptions.list(for: .headings, families: [], installed: []).first?.name, "Same as Body")
        XCTAssertEqual(FontOptions.list(for: .code, families: [], installed: []).first?.name, "SF Mono")
    }

    func testMyFontsShowsOnlyTheCatalogue() {
        let families = FontCatalogue.scan(root: root)
        let all = FontOptions.list(for: .headings, families: families, installed: ["Avenir Next"])
        let mine = FontOptions.filtered(all, role: .headings, query: "", filter: .mine, favorites: [])
        XCTAssertEqual(Set(mine.map(\.id)), Set(families.map(\.family)))
        XCTAssertTrue(mine.allSatisfy { $0.source == .catalogue }, "no built-in, installed or Same as Body rows")
        XCTAssertEqual(FontOptions.filtered(all, role: .headings, query: "geor", filter: .mine, favorites: []).map(\.id), ["Georgia"])
        XCTAssertEqual(FontOptions.filtered(all, role: .headings, query: "", filter: .all, favorites: []).count, all.count)
        XCTAssertEqual(FontOptions.filtered(all, role: .headings, query: "", filter: .favorites, favorites: ["Avenir Next"]).map(\.id), ["Avenir Next"])
    }

    func testArrowKeysTryFontsAndLeaveTheTextSizeAlone() throws {
        let settings = AppSettings.shared
        let saved = (settings.fontChoice, settings.customFontFamily, settings.zoom)
        defer { settings.fontChoice = saved.0; settings.customFontFamily = saved.1; settings.zoom = saved.2 }
        settings.setFont("system:serif", for: .body)
        settings.zoom = 1

        // Stands in for the popover's window, which is key while it's open, without activating the app.
        let window = KeyPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FontPicker().environmentObject(settings))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        if !(window.firstResponder is NSTextView) {
            // The panel focuses its search field itself when Type is the active app; a test run may not be.
            func fields(_ v: NSView) -> [NSView] { (v is NSTextField ? [v] : []) + v.subviews.flatMap(fields) }
            window.makeFirstResponder(try XCTUnwrap(fields(window.contentView!).first))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(window.firstResponder is NSTextView, "typing goes to the search field")

        func press(_ code: UInt16, _ character: Int) {
            let chars = String(UnicodeScalar(character)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: chars,
                                                  charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        press(125, NSDownArrowFunctionKey)
        XCTAssertEqual(settings.fontToken(.body), "system:sans")
        press(125, NSDownArrowFunctionKey)
        press(126, NSUpArrowFunctionKey)
        XCTAssertEqual(settings.fontToken(.body), "system:sans")
        XCTAssertEqual(settings.zoom, 1, "the arrows never change the text size")
    }
}

/// A window that counts as key even when the test app isn't the active app.
private final class KeyPanelWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}
