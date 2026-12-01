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
