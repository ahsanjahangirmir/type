import XCTest
import SwiftUI
@testable import TypeApp

/// Mermaid diagrams: the styler draws a ```mermaid fence as one block without changing a byte of it,
/// the caret and Backspace treat it like an image, editing replaces only the code, the renderer draws
/// every kind offline, and exports carry the picture.
@MainActor
final class DiagramTests: XCTestCase {
    private let page = "# Plan\n\nIntro line.\n\n```mermaid\nflowchart LR\n    a[Draft] --> b[Edit]\n```\n\nAfter the diagram.\n"

    private func fence(_ e: LiveEditor) -> NSRange {
        let ns = e.text as NSString
        let start = ns.range(of: "```mermaid").location
        let end = ns.range(of: "```", options: [], range: NSRange(location: start + 3, length: ns.length - start - 3))
        return NSRange(location: start, length: NSMaxRange(end) - start)
    }

    /// Spins the run loop until `condition` holds (renders take a moment the first time).
    private func wait(_ e: LiveEditor, timeout: TimeInterval = 30, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { e.spin(0.1) }
    }

    private func drawn(_ e: LiveEditor) -> Bool {
        e.tv.diagramViews.first?.result != nil
    }

    // MARK: Styler

    func testFenceIsDrawnAsOneBlockAndTheTextStaysTheSame() {
        let e = LiveEditor(page)
        defer { e.close() }
        let s = e.tv.textStorage!
        let block = fence(e)
        let ns = e.text as NSString
        let first = ns.lineRange(for: NSRange(location: block.location, length: 0))

        XCTAssertEqual(s.attribute(.typeAtomic, at: block.location, effectiveRange: nil) as? String, AtomicKind.diagram.rawValue)
        let spec = s.attribute(.typeDiagram, at: block.location, effectiveRange: nil) as? DiagramSpec
        XCTAssertEqual(spec?.code, "flowchart LR\n    a[Draft] --> b[Edit]")
        XCTAssertEqual(spec?.block, block)
        let style = s.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as! NSParagraphStyle
        XCTAssertGreaterThan(style.minimumLineHeight, 60, "the first line keeps the diagram's room")
        XCTAssertEqual(style.minimumLineHeight, style.maximumLineHeight)
        XCTAssertNil(s.attribute(.typeCollapsed, at: block.location, effectiveRange: nil), "the first line is not collapsed")
        for i in NSMaxRange(first)..<(NSMaxRange(block) + 1) {
            XCTAssertNotNil(s.attribute(.typeCollapsed, at: i, effectiveRange: nil), "character \(i) of the fence takes no room")
            XCTAssertNotNil(s.attribute(.typeHidden, at: i, effectiveRange: nil))
        }
        for i in block.location..<NSMaxRange(first) { XCTAssertNotNil(s.attribute(.typeHidden, at: i, effectiveRange: nil)) }
        XCTAssertNil(s.attribute(.typeCollapsed, at: ns.range(of: "After").location, effectiveRange: nil))
        XCTAssertEqual(e.text, page)

        // Drawing the diagram (and the room changing to fit it) changes no character.
        wait(e) { drawn(e) }
        XCTAssertNotNil(e.tv.diagramViews.first?.diagram, "the diagram was drawn")
        e.spin(0.5)
        XCTAssertEqual(e.text, page, "drawing leaves the text byte for byte")
        XCTAssertEqual(e.tv.diagramViews.count, 1)
        XCTAssertFalse(e.tv.diagramViews[0].isHidden)
    }

    func testOnlyClosedMermaidFencesAreDiagrams() {
        let cases = [
            "```swift\nlet x = 1\n```\n",           // another language
            "```mermaid\nflowchart LR\n  a --> b\n", // still being typed: never swallow the page
            "```\nflowchart LR\n```\n",              // no language
        ]
        for markdown in cases {
            let e = LiveEditor(markdown)
            XCTAssertNil(e.tv.textStorage!.attribute(.typeDiagram, at: 0, effectiveRange: nil), markdown)
            XCTAssertTrue(e.tv.diagramViews.isEmpty, markdown)
            XCTAssertEqual(e.text, markdown)
            e.close()
        }
        XCTAssertEqual(MarkdownStyler.mermaidCode(in: NSRange(location: 0, length: 24), of: "~~~ Mermaid\ngraph TD\n~~~\n" as NSString), "graph TD")
    }

    func testShowCodeDrawsTheCodeUntilTheCaretLeaves() {
        let e = LiveEditor(page)
        defer { e.close() }
        let block = fence(e)
        e.tv.toggleDiagramCode(block: block)
        e.spin()
        XCTAssertNil(e.tv.textStorage!.attribute(.typeDiagram, at: block.location, effectiveRange: nil), "shown as code")
        XCTAssertTrue(e.visible.contains("a[Draft] --> b[Edit]"))
        XCTAssertTrue(NSLocationInRange(e.tv.selectedRange().location, block), "the caret is in the code")
        e.caret(at: (e.text as NSString).range(of: "After").location)
        e.spin(0.3)
        XCTAssertNotNil(e.tv.textStorage!.attribute(.typeDiagram, at: block.location, effectiveRange: nil), "drawn again")
        XCTAssertEqual(e.text, page)
    }

    // MARK: Caret, selection, Backspace

    func testTheCaretStepsOverTheDiagram() {
        let e = LiveEditor(page)
        defer { e.close() }
        let block = fence(e)
        let ns = e.text as NSString
        let after = ns.range(of: "\nAfter").location // the blank line after the fence
        // Into the fence from above: past it.
        e.caret(at: block.location - 1)
        e.tv.setSelectedRange(NSRange(location: block.location + 14, length: 0))
        XCTAssertFalse(NSLocationInRange(e.tv.selectedRange().location, NSRange(location: block.location + 1, length: block.length)), "never inside")
        // From below: to the line above it.
        e.caret(at: after + 1)
        e.tv.setSelectedRange(NSRange(location: block.location + 14, length: 0))
        XCTAssertLessThan(e.tv.selectedRange().location, block.location)
    }

    func testTheRulesThatKeepDiagramsOfflineCompile() async {
        // Diagrams render only with these rules in place.
        let rules = await DiagramRenderer.blockNetworkRules()
        XCTAssertNotNil(rules)
    }

    func testTheDiagramFollowsTextAddedFarAboveIt() {
        let fenceText = "```mermaid\ngraph TD\n  a --> b\n```"
        let e = LiveEditor("# Title\n\nFirst paragraph.\n\nSecond paragraph.\n\n" + fenceText + "\n\nAfter\n")
        defer { e.close() }
        e.spin(0.3)
        e.tv.replace(NSRange(location: 0, length: 0), with: "A line added by an edit that isn't typing\n\n", caret: nil)
        e.spin(0.3)
        let block = (e.text as NSString).range(of: fenceText)
        XCTAssertEqual(e.tv.diagramRuns.first?.spec.block, block)
        // So selecting and deleting it takes the fence and nothing else.
        e.tv.setSelectedRange(block)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "A line added by an edit that isn't typing\n\n# Title\n\nFirst paragraph.\n\nSecond paragraph.\n\n\nAfter\n")
    }

    func testBackspaceSelectsThenDeletesTheWholeFence() {
        let markdown = "Intro\n```mermaid\ngraph TD\n  a --> b\n```\nAfter\n"
        let e = LiveEditor(markdown)
        defer { e.close() }
        let block = fence(e)
        e.caret(at: (e.text as NSString).range(of: "After").location)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.tv.selectedRange(), block, "the first Backspace selects the diagram")
        XCTAssertEqual(e.text, markdown)
        XCTAssertTrue(e.tv.diagramViews.first?.isSelected == true)
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "Intro\nAfter\n", "the second deletes the fence, lines and all")
        e.tv.undoManager?.undo()
        XCTAssertEqual(e.text, markdown, "and undo brings it back whole")
    }

    func testReturnAndTypingWithTheDiagramSelected() {
        let markdown = "Intro\n```mermaid\ngraph TD\n  a --> b\n```\nAfter\n"
        let e = LiveEditor(markdown)
        defer { e.close() }
        e.tv.setSelectedRange(fence(e))
        e.tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(e.text, "Intro\n```mermaid\ngraph TD\n  a --> b\n```\n\nAfter\n", "Return opens a line below")
        XCTAssertEqual(e.tv.selectedRange().location, (e.text as NSString).range(of: "\n\nAfter").location + 1)

        e.tv.setSelectedRange(fence(e))
        e.type("x")
        XCTAssertTrue(e.text.hasPrefix("Intro\n```mermaid\ngraph TD\n  a --> b\n```\nx\n"), "typing goes below, the diagram stays: \(e.text)")
    }

    func testClickSelectsAndDoubleClickEdits() {
        let e = LiveEditor(page)
        defer { e.close() }
        let view = try! XCTUnwrap(e.tv.diagramViews.first)
        e.tv.selectDiagram(view)
        XCTAssertEqual(e.tv.selectedRange(), fence(e))
        e.tv.editDiagram(block: fence(e))
        XCTAssertEqual(e.controller.diagramEditor?.code, "flowchart LR\n    a[Draft] --> b[Edit]")
        XCTAssertEqual(e.controller.diagramEditor?.target, .edit(fence(e)))
    }

    // MARK: Editing

    func testEditingReplacesOnlyTheCodeAsOneUndoStep() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.controller.editDiagram(block: fence(e))
        e.controller.finishDiagram(code: "sequenceDiagram\n    A->>B: Hi")
        let expected = page.replacingOccurrences(of: "flowchart LR\n    a[Draft] --> b[Edit]", with: "sequenceDiagram\n    A->>B: Hi")
        XCTAssertEqual(e.text, expected)
        XCTAssertNil(e.controller.diagramEditor)
        e.tv.undoManager?.undo()
        XCTAssertEqual(e.text, page, "one undo step")
    }

    func testDoneFindsTheDiagramAfterAnEditAboveIt() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.controller.editDiagram(block: fence(e))
        // An edit made elsewhere (the same page in another window) moves the fence down.
        e.tv.replace(NSRange(location: 0, length: 0), with: "New first line\n\n", caret: nil)
        XCTAssertTrue(e.controller.finishDiagram(code: "graph TD\n  x --> y"))
        XCTAssertEqual(e.text, "New first line\n\n" + page.replacingOccurrences(of: "flowchart LR\n    a[Draft] --> b[Edit]", with: "graph TD\n  x --> y"))
    }

    func testDoneNeverOverwritesAnotherBlockAtTheDiagramsOldPlace() {
        let e = LiveEditor(page)
        defer { e.close() }
        let block = fence(e)
        e.controller.editDiagram(block: block)
        // The page changes under the editor: the diagram goes, and a Swift block starts where it did.
        e.tv.replace(block, with: "```swift\nlet x = 1\n```", caret: nil)
        let before = e.text
        XCTAssertFalse(e.controller.finishDiagram(code: "graph TD\n  x --> y"))
        XCTAssertEqual(e.text, before)
        XCTAssertNotNil(e.controller.diagramEditor, "the editor stays open, so the code isn't lost")
        e.controller.cancelDiagram()
    }

    func testANewDiagramGoesWhereItWasAskedForAfterAnEditAboveIt() {
        let e = LiveEditor("Intro line\n\nSecond\n")
        defer { e.close() }
        e.controller.newDiagram(at: (e.text as NSString).range(of: "Second").location)
        // The page changes while the editor is open (another window, Update Links).
        e.tv.replace(NSRange(location: 0, length: 0), with: "Hello\n", caret: nil)
        XCTAssertTrue(e.controller.finishDiagram(code: "graph TD\n  a --> b"))
        XCTAssertEqual(e.text, "Hello\nIntro line\n\n```mermaid\ngraph TD\n  a --> b\n```\nSecond\n")

        // An edit across where it goes: the editor stays open rather than guess.
        e.controller.newDiagram(at: (e.text as NSString).range(of: "Second").location)
        let r = (e.text as NSString).range(of: "```\nSecond")
        e.tv.replace(NSRange(location: r.location, length: r.length), with: "```Other", caret: nil)
        let before = e.text
        XCTAssertFalse(e.controller.finishDiagram(code: "graph TD\n  c --> d"))
        XCTAssertEqual(e.text, before)
        XCTAssertNotNil(e.controller.diagramEditor)
        e.controller.cancelDiagram()
    }

    func testTheEditorStaysWithItsPageWhenTheWindowShowsAnother() {
        let controller = EditorController()
        let config = AppSettings.shared.editorConfig
        let other = "# Other\n\nPlain text here.\n"
        var texts = [1: page, 2: other]
        func view(_ id: Int) -> some View {
            EditorTextView(text: Binding(get: { texts[id]! }, set: { texts[id] = $0 }), config: config, controller: controller, documentID: id)
                .frame(width: 800, height: 600)
        }
        let host = NSHostingView(rootView: AnyView(view(1)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func show(_ id: Int) {
            host.rootView = AnyView(view(id))
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        show(1)
        guard let tv = controller.textView else { return XCTFail("no text view") }
        let ns = tv.string as NSString
        let start = ns.range(of: "```mermaid").location
        controller.editDiagram(block: NSRange(location: start, length: ns.range(of: "```\n\nAfter").location + 3 - start))
        XCTAssertNotNil(controller.diagramEditor)
        controller.diagramDraft = "graph TD\n  x --> y"

        // Another page: the editor goes, and neither page changes.
        show(2)
        XCTAssertNil(controller.diagramEditor)
        XCTAssertEqual(tv.string, other)
        XCTAssertEqual(texts[2], other)
        XCTAssertEqual(texts[1], page)

        // Back: it opens again with the code as typed, and Done changes only its own page.
        show(1)
        XCTAssertEqual(controller.diagramEditor?.draft, "graph TD\n  x --> y")
        XCTAssertTrue(controller.finishDiagram(code: controller.diagramDraft ?? ""))
        XCTAssertEqual(texts[1], page.replacingOccurrences(of: "flowchart LR\n    a[Draft] --> b[Edit]", with: "graph TD\n  x --> y"))
        XCTAssertEqual(texts[2], other)
    }

    func testEditingAnEmptyFenceKeepsTheFences() {
        let e = LiveEditor("```mermaid\n```\n")
        defer { e.close() }
        XCTAssertTrue(e.tv.replaceDiagramCode(block: NSRange(location: 0, length: 14), with: "graph TD\n  a --> b"))
        XCTAssertEqual(e.text, "```mermaid\ngraph TD\n  a --> b\n```\n")
    }

    func testANewDiagramAtTheEndOfThePageLeavesTheCaretUnderIt() {
        for md in ["Hey there \n", "Hey there ", ""] {
            let e = LiveEditor(md)
            defer { e.close() }
            e.controller.newDiagram(at: (e.text as NSString).length)
            XCTAssertTrue(e.controller.finishDiagram(code: DiagramSamples.flowchart))
            e.spin(0.5)
            let length = (e.text as NSString).length
            XCTAssertTrue(e.text.hasSuffix("```\n"), md.debugDescription)
            XCTAssertEqual(e.tv.selectedRange(), NSRange(location: length, length: 0), "\(md.debugDescription): on the empty line under the diagram")
            // Clicking there, or moving to the end of the page, keeps it there too.
            e.tv.setSelectedRange(NSRange(location: 0, length: 0))
            e.tv.moveToEndOfDocument(nil)
            XCTAssertEqual(e.tv.selectedRange().location, length)
            e.type("Next")
            XCTAssertTrue(e.text.hasSuffix("```\nNext"), e.text)
            e.spin(0.3)
            // The line it's on is drawn below the diagram.
            let lm = e.tv.layoutManager!
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: length), effectiveRange: nil)
                .offsetBy(dx: 0, dy: e.tv.textContainerOrigin.y)
            let diagram = try! XCTUnwrap(e.tv.diagramViews.first)
            XCTAssertGreaterThanOrEqual(line.minY, diagram.frame.maxY - 1, md.debugDescription)
        }
    }

    func testSlashCommandInsertsTheFenceOnItsOwnLines() {
        let e = LiveEditor("Intro\n\nAfter\n")
        defer { e.close() }
        let command = try! XCTUnwrap(EditorController.slashCommands.first { $0.id == "diagram" })
        for word in ["mermaid", "flowchart", "chart", "graph", "sequence", "diagram"] { XCTAssertTrue(command.keywords.contains(word)) }
        e.caret(at: 6)
        e.type("/dia")
        e.controller.beginSlash(at: 6)
        e.controller.updateSlash()
        XCTAssertEqual(e.controller.filteredSlashCommands.first?.id, "diagram")
        e.controller.runSlash(command)
        XCTAssertEqual(e.text, "Intro\n\nAfter\n", "the slash text goes")
        XCTAssertEqual(e.controller.diagramEditor?.isNew, true)
        e.controller.finishDiagram(code: DiagramSamples.flowchart)
        XCTAssertEqual(e.text, "Intro\n```mermaid\n\(DiagramSamples.flowchart)\n```\nAfter\n")
        XCTAssertEqual(e.tv.selectedRange().location, (e.text as NSString).range(of: "After").location, "the caret is on the line below")
    }

    func testCancelLeavesThePageAlone() {
        let e = LiveEditor(page)
        defer { e.close() }
        e.controller.editDiagram(block: fence(e))
        e.controller.cancelDiagram()
        XCTAssertNil(e.controller.diagramEditor)
        XCTAssertEqual(e.text, page)
    }

    func testPastingAFenceDrawsIt() {
        let e = LiveEditor("Intro\n")
        defer { e.close() }
        e.caret(at: 6)
        let pb = NSPasteboard(name: NSPasteboard.Name("TypeDiagramTests-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("```mermaid\ngraph TD\n  a --> b\n```\n", forType: .string)
        XCTAssertTrue(e.tv.readSelection(from: pb, type: .string))
        e.spin()
        XCTAssertEqual(e.tv.diagramViews.count, 1)
        XCTAssertEqual(e.text, "Intro\n```mermaid\ngraph TD\n  a --> b\n```\n")
    }

    // MARK: Renderer

    private var style: DiagramStyle {
        DiagramStyle(page: "#FAF8F3", ink: "#23201B", muted: "#6C655A", accent: "#33507F", rule: "#E3DED4", highlight: "#F6E3A1",
                     dark: false, fontFamily: "-apple-system, sans-serif", fontSize: 14)
    }

    func testRendersEveryKind() async {
        for (name, code) in DiagramSamples.all {
            let result = await DiagramRenderer.shared.render(code, style: style)
            let d = result.diagram
            XCTAssertNotNil(d, "\(name): \(result.error?.message ?? "")")
            guard let d else { continue }
            XCTAssertGreaterThan(d.size.width, 40, name)
            XCTAssertGreaterThan(d.size.height, 20, name)
            XCTAssertTrue(d.svg.hasPrefix("<svg"), name)
            XCTAssertFalse(d.pdf.isEmpty, name)
            XCTAssertNotNil(d.png(scale: 2), name)
        }
    }

    func testInvalidCodeGivesACalmError() async {
        let result = await DiagramRenderer.shared.render("flowchart LR\n    a[Start] --> b[Middle\n    b --> c[End]", style: style)
        let error = try? XCTUnwrap(result.error)
        XCTAssertNotNil(error)
        XCTAssertEqual(error?.line, 3)
        XCTAssertFalse(error?.summary.contains("\n") ?? true)
        let unknown = await DiagramRenderer.shared.render("just some words", style: style)
        XCTAssertNotNil(unknown.error)
    }

    func testRendersAreCachedByCodeAndStyle() async {
        let a = await DiagramRenderer.shared.render(DiagramSamples.pie, style: style).diagram
        let b = await DiagramRenderer.shared.render(DiagramSamples.pie + "\n\n", style: style).diagram
        XCTAssertTrue(a === b, "the same code (ignoring trailing lines) is drawn once")
        var other = style
        other.accent = "#9B3D5A"
        let c = await DiagramRenderer.shared.render(DiagramSamples.pie, style: other).diagram
        XCTAssertFalse(a === c, "another style draws again")
    }

    func testNothingIsFetched() async {
        // A diagram that names a web address draws (strict mode) without loading anything.
        let result = await DiagramRenderer.shared.render("flowchart LR\n  a[Home] --> b[Site]\n  click a \"https://example.com\"", style: style)
        XCTAssertNotNil(result.diagram, result.error?.message ?? "")
    }

    // MARK: Export

    private let exportPage = "# Doc\n\n```mermaid\nflowchart LR\n  a[Draft] --> b[Edit]\n```\n\nEnd.\n"

    func testHTMLExportInlinesTheDiagram() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try await Exporter.write(markdown: exportPage, title: "Doc", baseURL: nil, format: .html, fontChoice: .serif, customFamily: "", to: url)
        let html = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(html.contains("<figure class=\"diagram"))
        XCTAssertEqual(html.components(separatedBy: "<svg").count - 1, 2, "a light and a dark drawing")
        XCTAssertFalse(html.contains("language-mermaid"), "the code block is replaced")
        XCTAssertTrue(html.contains("Draft"))
    }

    func testMarkdownExportKeepsTheCode() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try await Exporter.write(markdown: exportPage, title: "Doc", baseURL: nil, format: .markdown, fontChoice: .serif, customFamily: "", to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), exportPage)
    }

    func testWordAndRTFGetAnImage() async throws {
        for format in [ExportFormat.word, .rtf] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(format.fileExtension)
            defer { try? FileManager.default.removeItem(at: url) }
            try await Exporter.write(markdown: exportPage, title: "Doc", baseURL: nil, format: format, fontChoice: .serif, customFamily: "", to: url)
            let data = try Data(contentsOf: url)
            // The text still reads back, without the code or the marker.
            let attributed = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
            XCTAssertTrue(attributed.string.contains("End."), "\(format)")
            XCTAssertFalse(attributed.string.contains("flowchart LR"), "\(format): not the code")
            XCTAssertFalse(attributed.string.contains("TYPEPICTURE"), "\(format): no marker left")
            if format == .word {
                let entries = try XCTUnwrap(Zip.read(data), "a valid zip")
                let media = entries.filter { $0.name.hasPrefix("word/media/") && $0.name.hasSuffix(".png") }
                XCTAssertEqual(media.count, 1, "word: the diagram is a picture")
                XCTAssertNotNil(media.first.flatMap { NSImage(data: $0.data) })
                let document = String(decoding: try XCTUnwrap(entries.first { $0.name == "word/document.xml" }).data, as: UTF8.self)
                XCTAssertEqual(document.components(separatedBy: "<w:drawing>").count - 1, 1)
                XCTAssertNotNil(try? XMLDocument(xmlString: document), "document.xml is well formed")
                let rels = String(decoding: try XCTUnwrap(entries.first { $0.name == "word/_rels/document.xml.rels" }).data, as: UTF8.self)
                XCTAssertTrue(rels.contains("media/picture1.png"))
                let types = String(decoding: try XCTUnwrap(entries.first { $0.name == "[Content_Types].xml" }).data, as: UTF8.self)
                XCTAssertTrue(types.contains("image/png"))
            } else {
                let rtf = String(decoding: data, as: UTF8.self)
                XCTAssertEqual(rtf.components(separatedBy: "\\pngblip").count - 1, 1, "rtf: the diagram is a picture")
            }
        }
    }

    func testZipRoundTrip() throws {
        let entries = [Zip.Entry(name: "a.txt", data: Data(String(repeating: "hello ", count: 200).utf8)), Zip.Entry(name: "b/c.bin", data: Data([1, 2, 3]))]
        let back = try XCTUnwrap(Zip.read(Zip.write(entries)))
        XCTAssertEqual(back.map(\.name), ["a.txt", "b/c.bin"])
        XCTAssertEqual(back.map(\.data), entries.map(\.data))
    }

    func testPDFExportDrawsTheDiagram() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try await Exporter.write(markdown: exportPage, title: "Doc", baseURL: nil, format: .pdf, fontChoice: .serif, customFamily: "", to: url)
        let text = try XCTUnwrap(PDFDocumentText.text(at: url))
        XCTAssertTrue(text.contains("Draft"), "the diagram's labels are real text in the PDF")
        XCTAssertFalse(text.contains("flowchart"), "not the code")
    }
}

import PDFKit

private enum PDFDocumentText {
    static func text(at url: URL) -> String? { PDFDocument(url: url)?.string }
}
