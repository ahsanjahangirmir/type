import XCTest
import SwiftUI
@testable import TypeApp

/// Collapsed lines: they stay in the text but take no room, and the caret never rests on them.
@MainActor
final class CollapseTests: XCTestCase {
    private let markdown = "# Alpha\n\none\ntwo\nthree\n\n# Beta\n\nfour\n"

    private func top(of substring: String, in e: LiveEditor) -> CGFloat {
        let r = (e.text as NSString).range(of: substring)
        let lm = e.tv.layoutManager!
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: r.location), effectiveRange: nil).minY
    }

    private func span(_ substring: String, in e: LiveEditor) -> NSRange {
        (e.text as NSString).range(of: substring)
    }

    func testCollapsedLinesTakeNoRoomAndKeepTheirText() {
        let e = LiveEditor(markdown)
        let before = top(of: "# Beta", in: e)
        let lineHeight = top(of: "two", in: e) - top(of: "one", in: e)
        XCTAssertGreaterThan(lineHeight, 10)

        e.tv.setCollapsedSpans([span("one\ntwo\nthree\n", in: e)])
        e.spin()
        let after = top(of: "# Beta", in: e)
        XCTAssertEqual(before - after, 3 * lineHeight, accuracy: 1.5, "three lines' room taken away")
        XCTAssertEqual(e.text, markdown, "the text is untouched")

        e.tv.setCollapsedSpans([])
        e.spin()
        XCTAssertEqual(top(of: "# Beta", in: e), before, accuracy: 0.5, "the room comes back")
    }

    func testSpansAreWidenedToWholeLinesAndMerged() {
        let ns = markdown as NSString
        let spans = TypeTextView.normalizedSpans([ns.range(of: "ne\ntw"), ns.range(of: "three"), NSRange(location: 400, length: 3)], in: ns)
        XCTAssertEqual(spans, [ns.range(of: "one\ntwo\nthree\n")])
    }

    func testTheCaretNeverRestsOnACollapsedLine() {
        let e = LiveEditor(markdown)
        let hidden = span("one\ntwo\nthree\n", in: e)
        e.tv.setCollapsedSpans([hidden])
        e.spin()

        // Coming from above, a caret placed inside goes past the fold.
        e.caret(at: 2)
        e.tv.setSelectedRange(NSRange(location: hidden.location + 4, length: 0))
        XCTAssertEqual(e.tv.selectedRange().location, NSMaxRange(hidden))

        // Coming from below, it goes to the end of the line above the fold.
        e.caret(at: span("four", in: e).location)
        e.tv.setSelectedRange(NSRange(location: hidden.location + 4, length: 0))
        XCTAssertEqual(e.tv.selectedRange().location, hidden.location - 1)

        // Right arrow at the end of the line above crosses the fold in one press.
        e.caret(at: hidden.location - 1)
        e.tv.moveRight(nil)
        XCTAssertEqual(e.tv.selectedRange().location, NSMaxRange(hidden))
    }

    func testSpansFollowEditsAndAnEditInsideRevealsThem() {
        let e = LiveEditor(markdown)
        let hidden = span("one\ntwo\nthree\n", in: e)
        e.tv.setCollapsedSpans([hidden])
        e.spin()

        // Typing above moves the span along.
        e.caret(at: 7)
        e.type("!")
        e.spin()
        XCTAssertEqual(e.tv.collapsedSpans, [NSRange(location: hidden.location + 1, length: hidden.length)])
        XCTAssertEqual((e.text as NSString).substring(with: e.tv.collapsedSpans[0]), "one\ntwo\nthree\n")

        // Typing below leaves it alone.
        e.caret(at: span("four", in: e).location + 4)
        e.type("?")
        e.spin()
        XCTAssertEqual((e.text as NSString).substring(with: e.tv.collapsedSpans[0]), "one\ntwo\nthree\n")

        // Typing can't change part of it (see HiddenTextTests)…
        let before = e.text
        e.tv.insertText("2", replacementRange: span("two", in: e))
        e.spin()
        XCTAssertEqual(e.text, before)
        XCTAssertEqual(e.tv.collapsedSpans.count, 1)

        // …but an edit that reaches into it some other way (another window on the page, say) shows the text again.
        e.tv.replace(span("two", in: e), with: "2", caret: nil)
        e.spin()
        XCTAssertEqual(e.tv.collapsedSpans, [])
        XCTAssertTrue(e.text.contains("one\n2\nthree"))
    }

    func testCollapsedTextKeepsNoSpellingMarks() {
        let e = LiveEditor(markdown)
        e.spin()
        let lm = e.tv.layoutManager!
        let spelling = NSAttributedString.SpellingState.spelling.rawValue
        let two = span("two", in: e), four = span("four", in: e)
        func marked(_ r: NSRange) -> Bool { lm.temporaryAttribute(.spellingState, atCharacterIndex: r.location, effectiveRange: nil) != nil }

        // A mark made before the lines collapse comes off when they do (it would draw as a stray dot).
        e.tv.setSpellingState(spelling, range: two)
        XCTAssertTrue(marked(two))
        e.tv.setCollapsedSpans([span("one\ntwo\nthree\n", in: e)])
        XCTAssertFalse(marked(two))

        // While collapsed, no mark is made there; text that shows is marked as before.
        e.tv.setSpellingState(spelling, range: NSRange(location: two.location, length: NSMaxRange(four) - two.location))
        XCTAssertFalse(marked(two))
        XCTAssertTrue(marked(four))
        XCTAssertEqual(e.text, markdown, "the text is untouched")
    }

    func testNothingIsDrawnForACollapsedChecklistOrImage() {
        let e = LiveEditor("# A\n\n- [ ] task\n\nend\n")
        let hidden = span("- [ ] task\n", in: e)
        e.tv.setCollapsedSpans([hidden])
        e.spin()
        XCTAssertTrue(e.tv.isCollapsed(hidden.location + 3))
        XCTAssertFalse(e.tv.isCollapsed(span("end", in: e).location))
        let lm = e.tv.layoutManager!
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: hidden.location + 6), effectiveRange: nil)
        XCTAssertEqual(frag.height, 0, accuracy: 0.01)
    }
}
