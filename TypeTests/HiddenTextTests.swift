import XCTest
@testable import TypeApp

/// Text the page doesn't show (a folded section, the page outside a zoom, a drawn block's source)
/// never changes by typing or deleting next to it: the caret never rests in it, a selection never
/// reaches outside the zoom, and an edit that would change part of it is refused.
@MainActor
final class HiddenTextTests: XCTestCase {
    private func at(_ substring: String, in e: LiveEditor) -> Int {
        let r = (e.text as NSString).range(of: substring)
        precondition(r.location != NSNotFound, substring)
        return r.location
    }

    private func end(_ e: LiveEditor) -> Int { (e.text as NSString).length }

    private func zoomed(_ markdown: String, into substring: String) -> LiveEditor {
        let e = LiveEditor(markdown)
        e.caret(at: at(substring, in: e))
        XCTAssertTrue(e.tv.zoomIntoSectionAtCaret())
        e.spin(0.8)
        return e
    }

    // MARK: Drawing near what is hidden

    /// Which of the lines drawn show, near a fold, is found from those lines alone: on a long page it
    /// costs what it does on a short one (it scanned the whole page's runs, several times a line).
    func testFindingTheLinesThatShowNearAFoldCostsNoMoreOnALongPage() throws {
        var drawing: [String] = []
        func cost(_ sections: Int) throws -> Double {
            let e = RegressionEditor(ScrollPerformanceTests.document(sections: sections), width: 700)
            defer { e.close() }
            e.spin(0.4)
            let ns = e.text as NSString
            let anchor = ns.range(of: "# Section 1\n").location
            e.tv.fold(anchor, animated: false)
            e.spin(0.2)
            XCTAssertTrue(e.tv.isFolded(anchor))
            let chars = NSRange(location: anchor, length: 3000)
            let parts = e.tv.uncollapsedRanges(in: chars)
            XCTAssertEqual(parts.first?.location, anchor, "the folded line shows")
            XCTAssertGreaterThan(parts.count, 1, "what it hides doesn't")
            var times: [Double] = []
            for _ in 0..<15 {
                let t = ProcessInfo.processInfo.systemUptime
                for _ in 0..<20 { _ = e.tv.uncollapsedRanges(in: chars) }
                times.append((ProcessInfo.processInfo.systemUptime - t) / 20)
            }
            // What drawing those characters' glyphs takes (reported, not checked: it is mostly the glyphs').
            let lm = e.tv.layoutManager!
            let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            let rep = try XCTUnwrap(e.tv.bitmapImageRepForCachingDisplay(in: e.tv.bounds.intersection(NSRect(x: 0, y: 0, width: 800, height: 3000))))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            var draws: [Double] = []
            for _ in 0..<15 {
                let t = ProcessInfo.processInfo.systemUptime
                lm.drawGlyphs(forGlyphRange: glyphs, at: e.tv.textContainerOrigin)
                draws.append(ProcessInfo.processInfo.systemUptime - t)
            }
            NSGraphicsContext.restoreGraphicsState()
            drawing.append("\(sections) sections: \(draws.sorted()[draws.count / 2] * 1000) ms")
            return times.sorted()[times.count / 2]
        }
        let short = try cost(4), long = try cost(140)
        print("uncollapsedRanges over 3000 chars by a fold: \(short * 1000) ms on a short page, \(long * 1000) ms on a long one")
        print("drawGlyphs over 3000 chars by a fold: \(drawing.joined(separator: ", "))")
        XCTAssertLessThanOrEqual(long, short * 5 + 0.0002, "\(long * 1000) ms on a long page against \(short * 1000) ms on a short one")
    }

    // MARK: The end of the page

    func testTypingAtTheEndOfAZoomStaysInTheZoomedSection() {
        let md = "# A\n\nbody\n\n# B\n\nsecret\n"
        let e = zoomed(md, into: "body")
        defer { e.close() }
        e.tv.moveToEndOfDocument(nil)
        e.type("TYPED")
        XCTAssertTrue(e.text.hasSuffix("# B\n\nsecret\n"), e.text)
        XCTAssertTrue(e.text.hasPrefix("# A\n\nbody\n"), e.text)
        // A click below the last line does the same.
        e.tv.setSelectedRange(NSRange(location: end(e), length: 0))
        e.type("X")
        XCTAssertTrue(e.text.hasSuffix("# B\n\nsecret\n"), e.text)
    }

    func testTypingAtTheEndOfAFoldedLastSectionDoesNotAddToIt() {
        let md = "# A\n\nintro\n\n## B\n\nhidden body"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(at("## B", in: e), animated: false)
        e.spin()
        e.tv.moveToEndOfDocument(nil)
        e.type("TYPED")
        XCTAssertTrue(e.text.hasSuffix("\n\nhidden body"), e.text)
        XCTAssertEqual(e.text.replacingOccurrences(of: "TYPED", with: ""), md, "typed on a line that shows")
    }

    func testTypingAtTheEndOfABoardThatEndsThePageLeavesTheBoard() {
        let md = "Intro\n\n<!-- board -->\n* To do\n    * a\n* Done"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.3)
        e.tv.moveToEndOfDocument(nil)
        e.type("TYPED")
        XCTAssertTrue(e.text.hasSuffix("<!-- board -->\n* To do\n    * a\n* Done"), e.text)
    }

    func testTypingAtTheEndOfADiagramThatEndsThePageLeavesTheFence() {
        let md = "Intro\n```mermaid\ngraph TD\n  a --> b\n```"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin(0.3)
        e.tv.moveToEndOfDocument(nil)
        e.type("hi")
        XCTAssertTrue(e.text.hasSuffix("```mermaid\ngraph TD\n  a --> b\n```"), e.text)
    }

    // MARK: Selections in a zoom

    func testASelectionNeverReachesOutsideTheZoom() {
        let md = "# A\n\nbody\n\n# B\n\nsecret\n"
        let e = zoomed(md, into: "body")
        defer { e.close() }
        e.caret(at: at("body", in: e))
        e.tv.moveToEndOfDocumentAndModifySelection(nil)
        let sel = e.tv.selectedRange()
        XCTAssertLessThanOrEqual(NSMaxRange(sel), at("# B", in: e) - 1, "stops before the section's last newline")
        e.tv.deleteBackward(nil)
        XCTAssertTrue(e.text.hasSuffix("\n# B\n\nsecret\n"), e.text)
        // A selection set from outside is kept in too, as Select All is.
        e.tv.setSelectedRange(NSRange(location: 0, length: end(e)))
        XCTAssertLessThan(NSMaxRange(e.tv.selectedRange()), at("# B", in: e))
    }

    // MARK: Deleting next to a fold

    func testForwardDeleteAtAFoldedHeadingOpensTheFoldInstead() {
        let md = "## A\n\nsecret words\n\n## B\n\nmore\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let anchor = at("## A", in: e)
        e.tv.fold(anchor, animated: false)
        e.spin()
        for delete in [{ e.tv.deleteWordForward(nil) }, { e.tv.deleteForward(nil) }, { e.tv.deleteToEndOfLine(nil) }] {
            if !e.tv.isFolded(anchor) { e.tv.fold(anchor, animated: false); e.spin() }
            e.caret(at: at("\n", in: e))
            delete()
            e.spin(0.6)
            XCTAssertEqual(e.text, md)
            XCTAssertFalse(e.tv.isFolded(anchor), "the fold opens so the next press acts on what shows")
        }
    }

    func testBackspaceAfterAFoldedSectionDoesNotJoinItsLastLine() {
        let md = "## A\nsecret\n## B\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let anchor = at("## A", in: e)
        e.tv.fold(anchor, animated: false)
        e.spin()
        // At the start of "## B", the first Backspace takes its heading mark; the next would join the hidden line.
        e.caret(at: at("B", in: e))
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "## A\nsecret\nB\n")
        e.caret(at: at("B", in: e))
        e.tv.deleteBackward(nil)
        e.spin(0.6)
        XCTAssertEqual(e.text, "## A\nsecret\nB\n")
        XCTAssertFalse(e.tv.isFolded(anchor))
    }

    func testPasteDeleteAndInputMethodsCantChangePartOfAFold() {
        let md = "## A\nsecret\n## B\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let anchor = at("## A", in: e)
        func cutIntoTheFold() {
            if !e.tv.isFolded(anchor) { e.tv.fold(anchor, animated: false); e.spin() }
            // From the end of the heading into the hidden line (as Shift-Right there can leave it).
            e.tv.setSelectedRange(NSRange(location: 4, length: 7))
        }
        // A private pasteboard: the person's clipboard is never touched.
        let pb = NSPasteboard(name: NSPasteboard.Name("TypeHiddenTextTests-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("Z", forType: .string)
        let attempts: [(String, () -> Void)] = [
            ("Edit ▸ Delete", { e.tv.delete(nil) }),
            ("paste", { _ = e.tv.readSelection(from: pb, type: .string) }),
            ("an input method", { e.tv.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }),
        ]
        for (name, attempt) in attempts {
            cutIntoTheFold()
            attempt()
            if e.tv.hasMarkedText() { e.tv.unmarkText() }
            e.spin(0.6)
            XCTAssertEqual(e.text, md, name)
            XCTAssertFalse(e.tv.isFolded(anchor), "\(name): the fold opens instead")
        }
    }

    func testASelectedBlockAtTheEndOfAZoomStillDeletes() {
        let cases = [
            ("***\n", "# A\ntext\n\n***\n# B\nsecret\n"),
            ("```mermaid\ngraph TD\n  a --> b\n```\n", "# A\ntext\n\n```mermaid\ngraph TD\n  a --> b\n```\n# B\nsecret\n"),
            ("<!-- board -->\n* To do\n    * a\n* Done\n", "# A\ntext\n\n<!-- board -->\n* To do\n    * a\n* Done\n# B\nsecret\n"),
        ]
        for (block, md) in cases {
            let e = zoomed(md, into: "text")
            defer { e.close() }
            e.spin(0.3)
            let r = (e.text as NSString).range(of: block)
            e.tv.setSelectedRange(NSRange(location: r.location, length: r.length - 1))
            e.tv.deleteBackward(nil)
            if e.text == md { e.tv.deleteBackward(nil) } // a first Backspace may only select it
            XCTAssertEqual(e.text, md.replacingOccurrences(of: block, with: ""), block)
        }
    }

    func testBackspaceOnTheBlankLineBelowAFoldLeavesTheFoldClosed() {
        let md = "## A\n\nsecret\n\n## B\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let anchor = at("## A", in: e)
        e.tv.fold(anchor, animated: false)
        e.spin()
        e.caret(at: at("\n## B", in: e))
        e.tv.deleteBackward(nil)
        e.spin(0.6)
        XCTAssertEqual(e.text, "## A\n\nsecret\n## B\n")
        XCTAssertTrue(e.tv.isFolded(anchor))
        XCTAssertEqual(e.tv.selectedRange().location, 4, "the caret goes to the end of the folded heading")
    }

    func testTabUnderAFoldedItemOpensItSoTypingShows() {
        let md = "1. a\n2. b\n    1. x\n    2. y\n3. c\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let anchor = at("2. b", in: e)
        e.tv.fold(anchor, animated: false)
        e.spin()
        XCTAssertTrue(e.tv.isFolded(anchor))
        e.caret(at: at("c\n", in: e) + 1)
        e.tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
        e.spin(0.6)
        XCTAssertFalse(e.tv.isFolded(anchor), "the item went under the fold, so the fold opens")
        XCTAssertFalse(e.tv.isCollapsed(e.tv.selectedRange().location))
        e.type("Z")
        XCTAssertTrue(e.text.contains("cZ\n"), e.text)
    }

    func testASelectionOverAWholeFoldedSectionStillDeletes() {
        let md = "intro\n\n## A\n\nsecret\n\n## B\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(at("## A", in: e), animated: false)
        e.spin()
        let start = at("## A", in: e)
        e.tv.setSelectedRange(NSRange(location: start, length: at("## B", in: e) - start))
        e.tv.deleteBackward(nil)
        XCTAssertEqual(e.text, "intro\n\n## B\n")
    }
}
