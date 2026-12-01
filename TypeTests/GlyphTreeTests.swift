import XCTest
import SwiftUI
@testable import TypeApp

/// The number of characters TextKit's glyph tree holds for `lm` (from its debug description), or nil
/// when that isn't available. It must always equal the text storage's length: when it is shorter,
/// laying the page out to its end loops forever looking for the missing glyphs.
@MainActor
func glyphTreeCharacterCount(_ lm: NSLayoutManager) -> Int? {
    let sel = NSSelectorFromString("_glyphTreeDescription")
    guard lm.responds(to: sel), let d = lm.perform(sel)?.takeUnretainedValue() as? String,
          let r = d.range(of: #"contents:\s+\d+ characters"#, options: .regularExpression) else { return nil }
    return d[r].split(separator: " ").compactMap { Int(String($0)) }.first
}

/// The layout manager keeps up with the text, whatever an edit sets off.
@MainActor
final class GlyphTreeTests: XCTestCase {
    private let page = """
    # Practice

    Some intro text with a [[Other Page]] link and **bold** and an emoji 🎉 here.

    ## Lists

    - one
      - nested
    - two

    ```swift
    let x = 1
    ```

    ## Board

    <!-- board -->
    - To do
      - Card A
    - Doing

    ### Tail

    Last line.

    """

    /// An edit set off while AppKit takes in another one (here by the selection change it makes)
    /// was never passed on to the layout manager: its glyphs went missing, and inserting a diagram
    /// at the end of the page then looked for them forever (a 7-minute hang).
    func testAnEditSetOffWhileAnotherIsTakenInIsLaidOut() throws {
        let e = LiveEditor(page)
        defer { e.controller.cancelDiagram(); e.close() }
        let tv = e.tv
        let lm = try XCTUnwrap(tv.layoutManager as? TypeLayoutManager)
        e.caret(at: (tv.string as NSString).length)
        e.spin(0.1)
        var armed = true
        let observer = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: tv, queue: nil) { _ in
            MainActor.assumeIsolated {
                guard armed else { return }
                armed = false
                tv.replace(NSRange(location: 2, length: 0), with: "Late ", caret: nil)
            }
        }
        tv.replace(NSRange(location: 0, length: 0), with: "First line\n", caret: nil)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertFalse(armed, "the edit's selection change didn't come while it was taken in")
        XCTAssertTrue(tv.string.hasPrefix("FiLate rst line\n# Practice"))
        XCTAssertEqual(lm.lateEdits, 1)
        XCTAssertEqual(glyphTreeCharacterCount(lm), tv.textStorage!.length, "the glyphs no longer match the text")
        guard glyphTreeCharacterCount(lm) == tv.textStorage!.length else { return }
        // What hung: Insert in the diagram editor, at the end of the page, which lays the page out to its end.
        e.controller.newDiagram(at: (tv.string as NSString).length)
        e.spin(0.1)
        XCTAssertTrue(e.controller.finishDiagram(code: DiagramSamples.starters[0].code))
        e.spin(0.1)
        XCTAssertEqual(glyphTreeCharacterCount(lm), tv.textStorage!.length)
        XCTAssertEqual(lm.characterIndexForGlyph(at: lm.numberOfGlyphs - 1), tv.textStorage!.length - 1)
    }

    /// Ordinary edits never take that path.
    func testOrdinaryEditsAreNotLaidOutLate() throws {
        let e = LiveEditor(page)
        defer { e.close() }
        let lm = try XCTUnwrap(e.tv.layoutManager as? TypeLayoutManager)
        e.caret(at: 12)
        e.type("Hello **there**\n- item\n")
        e.tv.deleteBackward(nil)
        e.tv.undoManager?.undo()
        e.spin(0.1)
        XCTAssertEqual(lm.lateEdits, 0)
        XCTAssertEqual(glyphTreeCharacterCount(lm), e.tv.textStorage!.length)
    }
}
