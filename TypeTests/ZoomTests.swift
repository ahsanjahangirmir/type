import XCTest
@testable import TypeApp

/// Zooming into a section or a list item: ⌥⌘↩, the caret, the breadcrumbs and Esc.
@MainActor
final class ZoomTests: XCTestCase {
    private func at(_ substring: String, in e: LiveEditor) -> Int {
        let r = (e.text as NSString).range(of: substring)
        precondition(r.location != NSNotFound, substring)
        return (e.text as NSString).lineRange(for: NSRange(location: r.location, length: 0)).location
    }

    private func shown(_ substring: String, in e: LiveEditor) -> Bool {
        !e.tv.isCollapsed((e.text as NSString).range(of: substring).location)
    }

    private func crumbs(_ e: LiveEditor) -> [String] { e.controller.zoomTrail.map(\.title) }

    private func esc(_ e: LiveEditor) {
        e.tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        e.spin(0.05)
    }

    // MARK: ⌥⌘↩

    /// The report: a heading and an empty check item, the caret at the very end on the item.
    /// ⌥⌘↩ zooms into the check item and the caret stays on it.
    func testZoomAtCaretOnAnEmptyCheckItemAtTheEnd() {
        let md = "# Hello there\n- [ ] "
        let e = LiveEditor(md)
        defer { e.close() }
        e.caret(at: (md as NSString).length)
        e.controller.zoomIntoSectionAtCaret()
        e.spin(0.6)
        XCTAssertEqual(e.text, md, "zooming never changes the text")
        XCTAssertEqual(e.tv.zoomedRange, NSRange(location: 14, length: 6), "the check item, not the heading's section")
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 20, length: 0), "the caret stays where it was")
        XCTAssertFalse(shown("# Hello", in: e))
    }

    /// ⌥⌘↩ zooms into the innermost list item at the caret, of every kind, with or without children.
    func testZoomAtCaretTakesTheInnermostItem() {
        let md = "# Page\n\n## Part\n\nintro\n\n- bullet\n    - nested\n        - deeper\n1. one\n2. two\n- [ ] task\n    - [x] done\n\nafter\n"
        for (caretOn, expected) in [("deeper", "        - deeper\n"), ("nested", "    - nested\n        - deeper\n"), ("bullet", "- bullet\n    - nested\n        - deeper\n"),
                                    ("two", "2. two\n"), ("task", "- [ ] task\n    - [x] done\n"), ("done", "    - [x] done\n")] {
            let e = LiveEditor(md)
            defer { e.close() }
            e.caret(at: (md as NSString).range(of: caretOn).location + 1)
            XCTAssertTrue(e.tv.zoomIntoSectionAtCaret(), caretOn)
            e.spin(0.5)
            XCTAssertEqual(e.tv.zoomedRange, (md as NSString).range(of: expected), caretOn)
            XCTAssertEqual(e.tv.selectedRange().location, (md as NSString).range(of: caretOn).location + 1, "\(caretOn): the caret stays")
        }
        // Not in a list item: the section.
        let e = LiveEditor(md)
        defer { e.close() }
        e.caret(at: (md as NSString).range(of: "intro").location)
        XCTAssertTrue(e.tv.zoomIntoSectionAtCaret())
        e.spin(0.5)
        XCTAssertEqual(e.tv.zoomedRange.map { (md as NSString).substring(with: $0) }, (md as NSString).substring(from: (md as NSString).range(of: "## Part").location))
    }

    // MARK: Breadcrumbs

    private let deep = """
    # Notes

    intro

    ## Alpha

    a text

    #### Skipped

    skipped text

    ### Gamma

    - item
        - child
            - grandchild

    ## Beta

    b text

    """

    /// Zooming in step by step and jumping straight in give the same chain; each crumb goes there,
    /// and Esc steps back exactly one crumb.
    func testCrumbsShowTheWholeChainAndEscStepsBackOneCrumb() {
        let e = LiveEditor(deep)
        defer { e.close() }
        named(e, "Notes")
        // Step by step.
        e.tv.zoom(into: at("## Alpha", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Alpha"])
        e.tv.zoom(into: at("### Gamma", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Alpha", "Gamma"])
        e.tv.zoom(into: at("- item", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Alpha", "Gamma", "item"])
        e.tv.zoom(into: at("    - child", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Alpha", "Gamma", "item", "child"])
        e.tv.zoom(into: at("        - grandchild", in: e), animated: false)
        let full = ["Alpha", "Gamma", "item", "child", "grandchild"]
        XCTAssertEqual(crumbs(e), full)
        // Jumping straight in.
        e.tv.zoomOut(animated: false)
        e.tv.zoom(into: at("        - grandchild", in: e), animated: false)
        XCTAssertEqual(crumbs(e), full)
        // Esc: one crumb at a time.
        for n in stride(from: full.count - 1, through: 0, by: -1) {
            esc(e)
            XCTAssertEqual(crumbs(e), Array(full.prefix(n)), "Esc \(full.count - n)")
        }
        XCTAssertNil(e.tv.zoomedRange)
        // Each crumb goes exactly there.
        e.tv.zoom(into: at("        - grandchild", in: e), animated: false)
        for (i, title) in full.enumerated().reversed().dropFirst() {
            e.controller.zoom(to: e.controller.zoomTrail[i])
            e.spin(0.05)
            XCTAssertEqual(crumbs(e), Array(full.prefix(i + 1)), title)
        }
        // A skipped level is its own crumb under the heading around it.
        e.tv.zoom(into: at("#### Skipped", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Alpha", "Skipped"])
        esc(e)
        XCTAssertEqual(crumbs(e), ["Alpha"])
        XCTAssertEqual(e.text, deep)
    }

    private func named(_ e: LiveEditor, _ name: String) {
        e.controller.fileURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(name).md")
    }

    /// Crumbs for a page whose title heading names it and holds all of it (as in the user's Tasks
    /// page): the page's own crumb stands for it, zooming there shows the whole page, and Esc never
    /// stops on it. Another heading with the page's name, or a title heading with another name, is
    /// a crumb like any other.
    func testATitleHeadingThatIsTheWholePageIsThePagesCrumb() {
        let md = "# Tasks\n\n## Job Applications\n\n- [ ] apply\n    - [ ] cover letter\n\n## Other\n\nmore\n"
        let e = LiveEditor(md)
        defer { e.close() }
        named(e, "Tasks")
        e.tv.zoom(into: at("    - [ ] cover", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Job Applications", "apply", "cover letter"])
        esc(e); XCTAssertEqual(crumbs(e), ["Job Applications", "apply"])
        esc(e); XCTAssertEqual(crumbs(e), ["Job Applications"])
        esc(e); XCTAssertNil(e.tv.zoomedRange, "straight back to the page: the title heading shows the same")
        XCTAssertFalse(e.tv.zoom(into: at("# Tasks", in: e), animated: false), "nothing to zoom into")
        e.tv.zoom(into: at("## Other", in: e), animated: false)
        XCTAssertTrue(e.tv.zoom(into: at("# Tasks", in: e), animated: false))
        XCTAssertNil(e.tv.zoomedRange, "the title's section is the page")
        // Headings that repeat the page's name elsewhere are crumbs like any other.
        let repeated = "# Hello\n\none\n\n# Hello\n\n- item\n"
        let f = LiveEditor(repeated)
        defer { f.close() }
        named(f, "Hello")
        f.tv.zoom(into: at("- item", in: f), animated: false)
        XCTAssertEqual(crumbs(f), ["Hello", "item"])
        esc(f); XCTAssertEqual(crumbs(f), ["Hello"])
        XCTAssertEqual(f.tv.zoomedRange?.location, (repeated as NSString).range(of: "# Hello\n\n- item").location)
        esc(f); XCTAssertNil(f.tv.zoomedRange)
        XCTAssertEqual(e.text, md)
        // A title heading named otherwise: its own crumb, as the page's crumb doesn't say it.
        named(e, "Job hunt")
        e.tv.zoom(into: at("    - [ ] cover", in: e), animated: false)
        XCTAssertEqual(crumbs(e), ["Tasks", "Job Applications", "apply", "cover letter"])
        esc(e); esc(e); esc(e)
        XCTAssertEqual(crumbs(e), ["Tasks"])
        esc(e); XCTAssertNil(e.tv.zoomedRange)
    }

    /// The crumbs follow the item's text as it's edited.
    func testCrumbsFollowTheTitleAsItIsEdited() {
        let md = "- item\n    - child\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.window.makeFirstResponder(e.tv)
        e.tv.zoom(into: at("    - child", in: e), animated: false)
        e.caret(at: (md as NSString).range(of: "child").location + 5)
        e.type("hood")
        e.spin(0.4)
        XCTAssertEqual(crumbs(e), ["item", "childhood"])
    }

    // MARK: The zoomed item drawn as the title

    private func glyphX(_ e: LiveEditor, _ index: Int) -> CGFloat {
        let lm = e.tv.layoutManager!
        lm.ensureLayout(for: e.tv.textContainer!)
        let g = lm.glyphIndexForCharacter(at: index)
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x + e.tv.textContainerOrigin.x
    }

    private func font(_ e: LiveEditor, _ index: Int) -> NSFont {
        e.tv.textStorage!.attribute(.font, at: index, effectiveRange: nil) as! NSFont
    }

    private func line(_ e: LiveEditor, _ substring: String) -> NSRange {
        let ns = e.text as NSString
        var r = ns.lineRange(for: NSRange(location: ns.range(of: substring).location, length: 0))
        if r.length > 0, ns.character(at: NSMaxRange(r) - 1) == 10 { r.length -= 1 }
        return r
    }

    /// What is drawn of a line: its characters that aren't hidden.
    private func drawn(_ e: LiveEditor, _ r: NSRange) -> String {
        let ns = e.text as NSString
        return (r.location..<NSMaxRange(r)).filter { e.tv.textStorage!.attribute(.typeHidden, at: $0, effectiveRange: nil) == nil }
            .map { ns.substring(with: NSRange(location: $0, length: 1)) }.joined()
    }

    private let outline = "# Page\n\n- bullet item\n    - child one\n        - grandchild\n    a note under it\n1. numbered\n    1. sub\n- [ ] task item\n    - [x] done item\n\nafter\n"

    /// Zoomed into a list item, its line is the page's title (the top heading's size and face, no
    /// bullet or number) and what is under it is the page's top level; zooming out puts it all back.
    func testAZoomedItemIsDrawnAsTheTitleWithItsChildrenAtTheTopLevel() {
        let e = LiveEditor(outline)
        defer { e.close() }
        let ns = e.text as NSString
        let bulletX = glyphX(e, at("- bullet", in: e))
        let textX = glyphX(e, ns.range(of: "bullet item").location)
        let noteX = glyphX(e, ns.range(of: "a note").location)
        let childX = glyphX(e, ns.range(of: "child one").location)
        XCTAssertEqual(noteX, textX, accuracy: 0.5, "a line indented under an item sits under its text")
        let bodySize = font(e, ns.range(of: "bullet").location).pointSize
        let heading = font(e, 2)

        e.tv.zoom(into: at("- bullet", in: e), animated: false)
        e.spin(0.1)
        XCTAssertEqual(e.text, outline, "zooming never changes the text")
        let title = line(e, "- bullet item")
        XCTAssertEqual(drawn(e, title), "bullet item", "no bullet")
        XCTAssertEqual(font(e, ns.range(of: "bullet").location).pointSize, heading.pointSize, "the top heading's size")
        XCTAssertTrue(font(e, ns.range(of: "bullet").location).fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertNil(e.tv.textStorage!.attribute(.typeGlyph, at: title.location, effectiveRange: nil))
        XCTAssertEqual(glyphX(e, ns.range(of: "bullet item").location), e.tv.textContainerOrigin.x, accuracy: 0.5, "at the left edge, as a heading")
        // The children are the page's top level: the child where a top-level item is, the note at the edge.
        XCTAssertEqual(glyphX(e, at("    - child", in: e) + 4), bulletX, accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "child one").location), textX, accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "a note").location), e.tv.textContainerOrigin.x, accuracy: 0.5)
        XCTAssertGreaterThan(glyphX(e, ns.range(of: "grandchild").location), textX + 10, "deeper items stay deeper")
        XCTAssertEqual(drawn(e, line(e, "    - child")), "- child one", "the indentation that nests it is hidden")
        XCTAssertEqual(drawn(e, line(e, "    a note")), "a note under it")

        e.tv.zoomOut(animated: false)
        e.spin(0.1)
        XCTAssertEqual(font(e, ns.range(of: "bullet").location).pointSize, bodySize)
        XCTAssertEqual(e.tv.textStorage!.attribute(.typeGlyph, at: at("- bullet", in: e), effectiveRange: nil) as? String, "•")
        XCTAssertEqual(glyphX(e, ns.range(of: "bullet item").location), textX, accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "a note").location), noteX, accuracy: 0.5)
        XCTAssertEqual(glyphX(e, ns.range(of: "child one").location), childX, accuracy: 0.5)

        // A numbered item: no number.
        e.tv.zoom(into: at("1. numbered", in: e), animated: false)
        e.spin(0.1)
        XCTAssertEqual(drawn(e, line(e, "1. numbered")), "numbered")
        XCTAssertEqual(font(e, ns.range(of: "numbered").location).pointSize, heading.pointSize)
        XCTAssertEqual(glyphX(e, ns.range(of: "sub").location), textX, accuracy: 0.5, "its child where a top-level item's text is")
        XCTAssertEqual(e.text, outline)
    }

    /// A checklist item zoomed into keeps its box, grown with the title, and ticking it ticks the item.
    func testAZoomedChecklistItemKeepsItsBoxSizedToTheTitle() throws {
        Motion.overrideReduced = true
        defer { Motion.overrideReduced = nil }
        let e = LiveEditor(outline)
        defer { e.close() }
        let ns = e.text as NSString
        let bodyBox = e.tv.checkboxRect(forCharacterAt: ns.range(of: "[ ] task").location + 1)
        e.tv.zoom(into: at("- [ ] task", in: e), animated: false)
        e.spin(0.1)
        let mid = ns.range(of: "[ ] task").location + 1
        XCTAssertEqual(e.tv.textStorage!.attribute(.typeTaskBox, at: mid, effectiveRange: nil) as? Bool, false)
        let box = e.tv.checkboxRect(forCharacterAt: mid)
        XCTAssertGreaterThan(box.height, bodyBox.height * 1.3, "sized to the title")
        XCTAssertLessThan(box.height, font(e, ns.range(of: "task item").location).capHeight * 1.6)
        XCTAssertEqual(box.minX, e.tv.textContainerOrigin.x, accuracy: 1, "at the left edge, like the title's text would be")
        // Its text follows the box, the box sits on the title's line.
        let textX = glyphX(e, ns.range(of: "task item").location)
        XCTAssertGreaterThan(textX, box.maxX + 2)
        let lm = e.tv.layoutManager!
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: mid), effectiveRange: nil)
        XCTAssertTrue(frag.offsetBy(dx: 0, dy: e.tv.textContainerOrigin.y).contains(NSPoint(x: box.midX, y: box.midY)))
        // Ticking it.
        let w = e.tv.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: w, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: e.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        e.tv.mouseDown(with: down)
        e.spin(0.3)
        XCTAssertTrue(e.text.contains("- [x] task item"), e.text)
        XCTAssertNotNil(e.tv.zoomedRange, "still zoomed")
        XCTAssertEqual(e.tv.textStorage!.attribute(.strikethroughStyle, at: ns.range(of: "task item").location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(font(e, ns.range(of: "task item").location).pointSize, font(e, 2).pointSize)
    }

    // MARK: Writing in a zoomed item

    /// A RegressionEditor zoomed into the item whose line holds `item`, the caret at `caret`.
    private func zoomed(_ md: String, into item: String) -> RegressionEditor {
        let e = RegressionEditor(md)
        let ns = md as NSString
        e.tv.zoom(into: ns.lineRange(for: NSRange(location: ns.range(of: item).location, length: 0)).location, animated: false)
        e.spin(0.05)
        return e
    }

    /// The zoom holds every line it shows, each nested in the item (blank, or indented past it).
    private func assertWhole(_ e: RegressionEditor, outside: (before: String, after: String), file: StaticString = #filePath, line: UInt = #line) {
        let ns = e.text as NSString
        guard let zoom = e.tv.zoomedRange else { return XCTFail("zoom dropped", file: file, line: line) }
        XCTAssertEqual(ns.substring(to: zoom.location), outside.before, "nothing before the item changes", file: file, line: line)
        XCTAssertEqual(ns.substring(from: NSMaxRange(zoom)), outside.after, "nothing after the item changes", file: file, line: line)
        let map = BlockMap(ns)
        let item = map.itemIndex(at: zoom.location)
        XCTAssertNotNil(item, "still a list item", file: file, line: line)
        if let item { XCTAssertEqual(map.items[item].range, ns.substring(with: zoom).hasSuffix("\n\n") ? map.items[item].range : zoom,
                                     "the item holds all the zoom shows", file: file, line: line) }
        if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, ns.length, "glyph tree", file: file, line: line) }
    }

    /// Return on the title starts the item's first child (taking the text after the caret along);
    /// what is typed there is indented under the item, the indentation hidden, the caret after it.
    func testReturnOnTheTitleStartsTheFirstChild() {
        let md = "# Page\n\n- one\n- two\n    - kid\n- three\n"
        let before = "# Page\n\n- one\n", after = "- three\n"
        // At the end of the title.
        var e = zoomed(md, into: "- two")
        e.caret((md as NSString).range(of: "two").location + 3)
        e.type("\nfirst")
        XCTAssertEqual(e.text, "# Page\n\n- one\n- two\n    first\n    - kid\n- three\n")
        XCTAssertEqual(e.sel, NSRange(location: e.index(of: "first") + 5, length: 0))
        assertWhole(e, outside: (before, after))
        XCTAssertEqual(e.attr(.typeHidden, at: e.index(of: "    first")) as? Bool, true, "the indentation is hidden")
        // Typing a list shortcut there makes a child item.
        e.type("\n- sub")
        XCTAssertEqual(e.text, "# Page\n\n- one\n- two\n    first\n    - sub\n    - kid\n- three\n")
        assertWhole(e, outside: (before, after))
        e.undo.undo(); e.undo.undo(); e.undo.undo(); e.undo.undo(); e.undo.undo()
        e.spin(0.05)
        e.close()
        // In the middle: the rest of the title moves down.
        e = zoomed(md, into: "- two")
        e.caret((md as NSString).range(of: "two").location + 1)
        e.type("\n")
        XCTAssertEqual(e.text, "# Page\n\n- one\n- t\n    wo\n    - kid\n- three\n")
        XCTAssertEqual(e.sel.location, e.index(of: "wo"))
        assertWhole(e, outside: (before, after))
        e.undo.undo()
        XCTAssertEqual(e.text, md)
        e.close()
        // At its start: the title stays whole.
        e = zoomed(md, into: "- two")
        e.caret((md as NSString).range(of: "two").location)
        e.type("\n")
        XCTAssertEqual(e.text, "# Page\n\n- one\n- two\n    \n    - kid\n- three\n")
        XCTAssertEqual(e.sel.location, e.index(of: "two") + 8)
        e.close()
        // An empty checklist item at the very end of the page (the report).
        e = zoomed("# Hello there\n- [ ] ", into: "- [ ]")
        e.caret(20)
        e.type("buy milk\nfrom the shop")
        XCTAssertEqual(e.text, "# Hello there\n- [ ] buy milk\n    from the shop")
        assertWhole(e, outside: ("# Hello there\n", ""))
        e.close()
    }

    /// Return elsewhere in the zoom keeps the new line inside the item: a plain line continues at
    /// its depth, an empty item ends its list on an empty line at the top level.
    func testReturnUnderTheTitleKeepsTheTextInside() {
        let md = "- top\n    - a\n    note\n- next\n"
        let e = zoomed(md, into: "- top")
        defer { e.close() }
        e.caret(e.index(of: "note") + 4)
        e.type("\nmore")
        XCTAssertEqual(e.text, "- top\n    - a\n    note\n    more\n- next\n")
        e.caret(e.index(of: "- a") + 3)
        e.type("\n")
        XCTAssertEqual(e.text, "- top\n    - a\n    - \n    note\n    more\n- next\n")
        e.type("\n")
        XCTAssertEqual(e.text, "- top\n    - a\n    \n    note\n    more\n- next\n", "an empty item ends the list, inside the item")
        e.type("plain")
        XCTAssertEqual(e.text, "- top\n    - a\n    plain\n    note\n    more\n- next\n")
        assertWhole(e, outside: ("", "- next\n"))
        // A "# " stays text, escaped as typed block syntax always is.
        e.type("\n# not a heading")
        XCTAssertTrue(e.text.contains("\n    \\# not a heading\n"), e.text)
        XCTAssertNil(e.attr(.typeHeading, at: e.index(of: "not a heading")))
        XCTAssertTrue(e.shown.contains("\n# not a heading\n"), e.shown)
        assertWhole(e, outside: ("", "- next\n"))
    }

    /// Return inside a line under the title splits it there, the new line nested like the others
    /// (the space it started with dropped), the caret at its text; one undo puts the line back.
    func testReturnInsideALineUnderTheTitleSplitsItInside() {
        let e = zoomed("- top\n    - a\n    a note\n- next\n", into: "- top")
        defer { e.close() }
        e.caret(e.index(of: " note"))
        e.type("\n")
        XCTAssertEqual(e.text, "- top\n    - a\n    a\n    note\n- next\n")
        XCTAssertEqual(e.sel, NSRange(location: e.index(of: "note"), length: 0))
        assertWhole(e, outside: ("", "- next\n"))
        e.undo.undo()
        XCTAssertEqual(e.text, "- top\n    - a\n    a note\n- next\n")
        e.undo.redo()
        XCTAssertEqual(e.text, "- top\n    - a\n    a\n    note\n- next\n")
        assertWhole(e, outside: ("", "- next\n"))
    }

    /// Backspace at the start of a line's text keeps the text inside: the title's own prefix stays,
    /// an item's bullet goes, a deeper line moves out to the top level, a top-level line joins the one above.
    func testBackspaceKeepsTheTextInside() {
        let md = "- top\n    - a\n        deep\n    note\n- next\n"
        let e = zoomed(md, into: "- top")
        defer { e.close() }
        e.caret(e.index(of: "top"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, md, "the title's bullet stays")
        e.caret(e.index(of: "a\n"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- top\n    a\n        deep\n    note\n- next\n")
        XCTAssertEqual(e.sel.location, e.index(of: "a\n"))
        e.caret(e.index(of: "deep"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- top\n    a\n    deep\n    note\n- next\n")
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- top\n    adeep\n    note\n- next\n")
        XCTAssertEqual(e.sel.location, e.index(of: "deep"))
        e.caret(e.index(of: "adeep"))
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- topadeep\n    note\n- next\n", "joins the title")
        assertWhole(e, outside: ("", "- next\n"))
        for _ in 0..<6 { e.undo.undo() }
        XCTAssertEqual(e.text, md)
    }

    /// Tab and Shift-Tab never move the title, and nothing outdents out of the item.
    func testTabAndShiftTabStayInside() {
        let md = "- top\n    - a\n        - b\n- next\n"
        let e = zoomed(md, into: "- top")
        defer { e.close() }
        e.caret(e.index(of: "top"))
        e.command(#selector(NSResponder.insertTab(_:)))
        e.command(#selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(e.text, md)
        e.caret(e.index(of: "a\n"))
        e.command(#selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(e.text, md, "already at the item's top level")
        e.caret(e.index(of: "b\n"))
        e.command(#selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(e.text, "- top\n    - a\n    - b\n- next\n")
        e.command(#selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(e.text, md)
        assertWhole(e, outside: ("", "- next\n"))
    }

    /// The report: Shift-Tab in a zoomed item goes one level out, to its parent's column, its children
    /// carried along; never out past the zoomed item's own top level. Tab takes it back.
    func testShiftTabInAZoomGoesOneLevelOutWithItsChildren() {
        let cases: [(md: String, item: String, caret: String, out: String)] = [
            ("- P\n  - a\n    - b\n      - c\n- Q\n", "- P", "b\n", "- P\n  - a\n  - b\n    - c\n- Q\n"),
            ("- P\n   - a\n      - b\n         - c\n- Q\n", "- P", "b\n", "- P\n   - a\n   - b\n      - c\n- Q\n"),
            ("1. P\n   1. a\n      1. b\n         1. c\n2. Q\n", "1. P", "b\n", "1. P\n   1. a\n   2. b\n      1. c\n2. Q\n"),
            ("- P\n    - a\n        - b\n            - c\n- Q\n", "- P", "b\n", "- P\n    - a\n    - b\n        - c\n- Q\n"),
        ]
        for c in cases {
            let e = zoomed(c.md, into: c.item)
            defer { e.close() }
            e.spin(0.4)
            let after = (c.md as NSString).substring(from: (c.md as NSString).range(of: c.item == "- P" ? "- Q" : "2. Q").location)
            e.caret(e.index(of: c.caret))
            e.command(#selector(NSResponder.insertBacktab(_:)))
            XCTAssertEqual(e.text, c.out, c.md.debugDescription)
            assertWhole(e, outside: ("", after))
            // Already at the zoomed item's top level: nothing moves.
            e.command(#selector(NSResponder.insertBacktab(_:)))
            XCTAssertEqual(e.text, c.out, "\(c.md.debugDescription): no further out than the zoom")
            e.command(#selector(NSResponder.insertTab(_:)))
            XCTAssertEqual(e.text, c.md, "\(c.md.debugDescription): Tab takes it back")
            assertWhole(e, outside: ("", after))
            // Three steps: Tab, the Shift-Tab that moved nothing (an empty group in this harness), Shift-Tab.
            for _ in 0..<3 { e.undo.undo() }
            XCTAssertEqual(e.text, c.md)
            assertWhole(e, outside: ("", after))
        }
    }

    /// Pasted or dropped lines stay inside the item, their structure kept.
    func testPastedLinesStayInside() {
        let md = "- top\n    - a\n- next\n"
        let e = zoomed(md, into: "- top")
        defer { e.close() }
        let pb = NSPasteboard(name: .init("TypeZoomTest-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString("x\n- y\n    - z\nw", forType: .string)
        pb.setString("x\n- y\n    - z\nw", forType: TypeTextView.markdownType)
        e.caret(e.index(of: "a\n") + 1)
        e.event { _ = e.tv.readSelection(from: pb, type: .string) }
        XCTAssertEqual(e.text, "- top\n    - ax\n    - y\n        - z\n    w\n- next\n")
        assertWhole(e, outside: ("", "- next\n"))
        // Onto the title.
        pb.clearContents()
        pb.setString("1\n2", forType: .string)
        e.caret(e.index(of: "top") + 3)
        e.event { _ = e.tv.readSelection(from: pb, type: .string) }
        XCTAssertTrue(e.text.hasPrefix("- top1\n    2\n    - ax\n"), e.text)
        assertWhole(e, outside: ("", "- next\n"))
    }

    /// Select All then typing replaces what the zoom shows (the title's text and all under it), not
    /// the item itself; undo puts it back.
    func testSelectAllAndTypingStaysInside() {
        let md = "- one\n- top\n    - a\n    note\n- next\n"
        let e = zoomed(md, into: "- top")
        defer { e.close() }
        e.event { e.tv.selectAll(nil) }
        XCTAssertEqual(e.sel.location, e.index(of: "top"), "from the title's text")
        e.type("x")
        XCTAssertEqual(e.text, "- one\n- x\n- next\n")
        assertWhole(e, outside: ("- one\n", "- next\n"))
        e.undo.undo()
        XCTAssertEqual(e.text, md)
        // Deleting it all leaves the item, empty.
        e.event { e.tv.selectAll(nil) }
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- one\n- \n- next\n")
        XCTAssertNotNil(e.tv.zoomedRange)
        e.type("again")
        XCTAssertEqual(e.text, "- one\n- again\n- next\n")
    }

    // MARK: Audit

    /// Undo or redo of something outside the zoom zooms out, so what it changes shows; inside the
    /// zoom the zoom stays.
    func testUndoOutsideTheZoomZoomsOutToShowIt() {
        let md = "- a\n- b\n    - c\n"
        let e = RegressionEditor(md)
        defer { e.close() }
        e.caret(e.index(of: "a") + 1)
        e.type("x")
        e.tv.zoom(into: e.index(of: "- b"), animated: false)
        e.spin(0.05)
        e.caret(e.index(of: "c") + 1)
        e.type("y")
        e.undo.undo()
        XCTAssertEqual(e.text, "- ax\n- b\n    - c\n")
        XCTAssertNotNil(e.tv.zoomedRange, "inside the zoom")
        e.undo.undo()
        e.spin(0.05)
        XCTAssertEqual(e.text, md)
        XCTAssertNil(e.tv.zoomedRange, "out of sight: zoomed out")
        XCTAssertEqual(e.attr(.typeHeading, at: e.index(of: "b")) as? Int, nil, "drawn as an item again")
        e.tv.zoom(into: e.index(of: "- b"), animated: false)
        e.spin(0.05)
        e.undo.redo()
        e.spin(0.05)
        XCTAssertEqual(e.text, "- ax\n- b\n    - c\n")
        XCTAssertNil(e.tv.zoomedRange, "redo too")
        if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, (e.text as NSString).length) }
    }

    /// Another page shown and this one back: the item zoomed into is the title again, its lines
    /// at the top level, the crumbs as they were. Shown without its zoom, it is an item again.
    func testAnItemZoomIsKeptPerPage() throws {
        let md = "# Page\n\n- item\n    - child\n    a note\n- other\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.zoom(into: at("- item", in: e), animated: false)
        e.spin(0.05)
        let state = e.tv.outlining.state
        let title = at("- item", in: e)
        XCTAssertEqual(e.tv.textStorage!.attribute(.typeHeading, at: title + 2, effectiveRange: nil) as? Int, 1)
        func show(_ text: String) {
            e.tv.resetOutline()
            e.tv.string = text
            e.tv.outlining.restyle?(nil)
            e.spin(0.05)
        }
        show("# Another\n\n- one\n")
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertEqual(crumbs(e), [])
        show(md)
        XCTAssertNil(e.tv.textStorage!.attribute(.typeHeading, at: title + 2, effectiveRange: nil), "no zoom: an item")
        e.tv.restoreOutline(state)
        e.spin(0.05)
        XCTAssertEqual(e.tv.zoomedRange, state.zoom)
        XCTAssertEqual(e.tv.textStorage!.attribute(.typeHeading, at: title + 2, effectiveRange: nil) as? Int, 1, "the title again")
        XCTAssertEqual(crumbs(e), ["Page", "item"])
        XCTAssertEqual(glyphX(e, (e.text as NSString).range(of: "a note").location), glyphX(e, title + 2), accuracy: 0.5, "the note at the top level")
        XCTAssertEqual(e.text, md)
    }

    /// Find: a match outside the zoom zooms out to it, and the item is drawn as an item again.
    func testFindingAMatchOutsideTheZoomShowsIt() throws {
        let md = "- item\n    - child\n- other words\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.zoom(into: 0, animated: false)
        e.spin(0.05)
        _ = e.tv.drawnFinder
        let client = try XCTUnwrap(e.tv.drawnFinderClient)
        let found = (client.string as NSString).range(of: "words")
        XCTAssertNotEqual(found.location, NSNotFound, "Find reads the whole page")
        client.selectedRanges = [NSValue(range: found)]
        e.spin(0.05)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertEqual(e.tv.selectedRange(), (md as NSString).range(of: "words"))
        XCTAssertNil(e.tv.textStorage!.attribute(.typeHeading, at: 2, effectiveRange: nil))
        XCTAssertTrue(shown("other", in: e))
    }

    /// An item inside a folded section (from the crumbs or back and forward): the zoom shows it.
    func testZoomingIntoAnItemInsideAFoldedSection() {
        let md = "# Notes\n\n## Part\n\n- a\n    - b\n\n## Next\n\nmore\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.tv.fold(at("## Part", in: e), animated: false)
        e.spin(0.05)
        XCTAssertFalse(shown("- a", in: e))
        XCTAssertTrue(e.tv.zoom(into: at("- a", in: e), animated: false))
        e.spin(0.05)
        XCTAssertTrue(shown("- a", in: e))
        XCTAssertTrue(shown("    - b", in: e))
        XCTAssertFalse(shown("more", in: e))
        XCTAssertEqual(crumbs(e), ["Notes", "Part", "a"])
        XCTAssertEqual(e.text, md)
        // A fold inside what is zoomed into stays.
        e.tv.zoomOut(animated: false)
        e.tv.fold(at("- a", in: e), animated: false)
        e.tv.fold(at("## Part", in: e), animated: false)
        e.spin(0.05)
        XCTAssertTrue(e.tv.zoom(into: at("## Part", in: e), animated: false))
        e.spin(0.05)
        XCTAssertTrue(shown("- a", in: e))
        XCTAssertTrue(e.tv.isFolded(at("- a", in: e)), "still folded")
        XCTAssertFalse(shown("    - b", in: e))
    }

    /// The edges: an empty page, a heading with nothing under it, an item on the last line without
    /// a newline (written under), and a title emptied and written again.
    func testZoomAtTheEdges() {
        let empty = RegressionEditor("")
        defer { empty.close() }
        XCTAssertFalse(empty.tv.zoomIntoSectionAtCaret())
        XCTAssertNil(empty.tv.zoomedRange)

        let bare = RegressionEditor("Intro\n\n## Empty")
        defer { bare.close() }
        bare.caret(bare.index(of: "Empty") + 5)
        XCTAssertTrue(bare.tv.zoomIntoSectionAtCaret())
        XCTAssertEqual(bare.tv.zoomedRange, NSRange(location: 7, length: 8))
        XCTAssertEqual(bare.sel.location, 15, "the caret stays at the end")

        let last = RegressionEditor("- a\n- last")
        defer { last.close() }
        last.caret(last.index(of: "last") + 4)
        XCTAssertTrue(last.tv.zoomIntoSectionAtCaret())
        last.spin(0.05)
        last.type("\nunder")
        XCTAssertEqual(last.text, "- a\n- last\n    under")
        XCTAssertEqual(last.tv.zoomedRange, NSRange(location: 4, length: 16))
        last.tv.zoomOut(animated: false)
        last.spin(0.05)
        XCTAssertEqual(last.text, "- a\n- last\n    under")

        let e = RegressionEditor("- title\n    - child\n- next\n")
        defer { e.close() }
        e.tv.zoom(into: 0, animated: false)
        e.spin(0.05)
        e.select("title")
        e.command(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(e.text, "- \n    - child\n- next\n")
        XCTAssertNotNil(e.tv.zoomedRange)
        e.type("new")
        XCTAssertEqual(e.text, "- new\n    - child\n- next\n")
        XCTAssertEqual(e.tv.zoomedRange, NSRange(location: 0, length: 18))
    }

    /// ⌥⌘↩ held down zooms in once; Esc held down steps out one crumb at a time, then stops. Mid
    /// animation, the last press wins and the text never changes.
    func testKeyRepeatAndPressesMidAnimation() {
        let md = "# Notes\n\n## Part\n\n- a\n    - b\n        - c\n\nend\n"
        let e = LiveEditor(md)
        defer { e.close() }
        named(e, "Notes")
        e.window.makeFirstResponder(e.tv)
        e.caret(at: (md as NSString).range(of: "c\n").location)
        XCTAssertTrue(e.tv.zoomIntoSectionAtCaret())
        for _ in 0..<5 { XCTAssertFalse(e.tv.zoomIntoSectionAtCaret(), "already there") }
        e.spin(0.05)
        XCTAssertEqual(crumbs(e), ["Part", "a", "b", "c"])
        for expected in [["Part", "a", "b"], ["Part", "a"], ["Part"], []] {
            esc(e)
            XCTAssertEqual(crumbs(e), expected)
        }
        for _ in 0..<3 { XCTAssertFalse(e.tv.stepOutOfZoom()) }
        // Animated, pressed faster than the motion.
        e.tv.zoom(into: at("        - c", in: e), animated: true)
        e.tv.zoom(into: at("    - b", in: e), animated: true)
        _ = e.tv.stepOutOfZoom()
        e.tv.zoom(into: at("- a", in: e), animated: true)
        e.spin(1.0)
        XCTAssertEqual(crumbs(e), ["Part", "a"])
        XCTAssertEqual(e.tv.zoomedRange, (md as NSString).range(of: "- a\n    - b\n        - c\n"))
        XCTAssertEqual(e.text, md)
        if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, (md as NSString).length) }
    }

    /// Zooming in the middle of a fold or a move, and folding or moving in the middle of a zoom: each
    /// motion ends the one before it, and the page ends as the last press left it.
    func testZoomingMidFoldOrMoveAnimation() {
        Motion.overrideReduced = false
        defer { Motion.overrideReduced = nil }
        let md = "# Notes\n\n- Groceries\n    - Fruit\n        - Apples\n    - Vegetables\n- Other\n\nend\n"
        let e = LiveEditor(md)
        defer { e.close() }
        named(e, "Notes")
        e.window.makeFirstResponder(e.tv)
        e.tv.fold(at("    - Fruit", in: e))
        XCTAssertTrue(e.tv.zoom(into: at("- Groceries", in: e)))
        e.caret(at: at("    - Vegetables", in: e) + 6)
        XCTAssertTrue(e.tv.moveBlocks(.up))
        XCTAssertTrue(e.tv.stepOutOfZoom())
        e.tv.zoom(into: at("- Groceries", in: e))
        e.spin(1.0)
        XCTAssertNil(e.tv.outlining.motion, "no motion left over")
        XCTAssertEqual(e.text, "# Notes\n\n- Groceries\n    - Vegetables\n    - Fruit\n        - Apples\n- Other\n\nend\n")
        XCTAssertEqual(crumbs(e), ["Groceries"])
        XCTAssertFalse(shown("Other", in: e))
        XCTAssertTrue(shown("Vegetables", in: e))
        XCTAssertFalse(shown("Apples", in: e), "still folded")
        if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, (e.text as NSString).length) }
        e.tv.zoomOut()
        e.spin(1.0)
        XCTAssertNil(e.tv.outlining.motion)
        XCTAssertNil(e.tv.zoomedRange)
        XCTAssertTrue(shown("Other", in: e))
    }

    /// Zooming out puts the page back where it was scrolled, and the caret where it was.
    func testZoomingOutRestoresTheScrollAndTheCaret() throws {
        let filler = (1...60).map { "Paragraph \($0) of filler text." }.joined(separator: "\n\n")
        let md = "# Notes\n\n\(filler)\n\n- deep item\n    - child\n\n\(filler)\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let clip = try XCTUnwrap(e.tv.enclosingScrollView?.contentView)
        let item = at("- deep item", in: e)
        e.tv.scrollRangeToVisible(NSRange(location: item, length: 1))
        e.spin(0.1)
        let y = clip.bounds.origin.y
        XCTAssertGreaterThan(y, 200)
        e.caret(at: item + 4)
        e.tv.zoom(into: item, animated: false)
        e.spin(0.05)
        XCTAssertEqual(e.tv.selectedRange().location, item + 4, "the caret stays: the zoom shows it")
        e.tv.zoomOut(animated: false)
        e.spin(0.05)
        XCTAssertEqual(clip.bounds.origin.y, y, accuracy: 0.5)
        XCTAssertEqual(e.tv.selectedRange().location, item + 4)
    }

    /// Resizing the window while zoomed leaves the title where it is, at the top: an item's title or
    /// a section's heading, wrapping or not. (TextKit put the paragraph spacing back above it when it
    /// laid the page out again, and the title dropped.)
    func testTheTitleStaysAtTheTopWhenTheWindowIsResized() throws {
        let cases = [("# Page\n\nText.\n\n- [ ] Groceries\n    - Fruit\n- Other\n", "- [ ] Groceries"),
                     ("# Page\n\n- A plain item whose title is long enough to wrap onto a second line when zoomed in, surely\n    - kid\n", "- A plain"),
                     ("# Page\n\nText.\n\n## Groceries\n- Fruit\n\n## Other\n", "## Groceries")]
        for (md, target) in cases {
            let e = LiveEditor(md)
            defer { e.close() }
            let item = at(target, in: e)
            XCTAssertTrue(e.tv.zoom(into: item, animated: false))
            e.spin(0.1)
            let lm = e.tv.layoutManager!
            func title() -> (top: CGFloat, baseline: CGFloat) {
                lm.ensureLayout(for: e.tv.textContainer!)
                let g = lm.glyphIndexForCharacter(at: item + (target as NSString).length - 2)
                let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                return (frag.minY, frag.minY + lm.location(forGlyphAt: g).y)
            }
            let before = title()
            XCTAssertEqual(before.top, 0, "\(target): at the top")
            let scroll = try XCTUnwrap(e.tv.enclosingScrollView)
            let width = scroll.frame.width
            for w in [width - 100, 460, width] {
                scroll.setFrameSize(NSSize(width: w, height: scroll.frame.height))
                scroll.layoutSubtreeIfNeeded()
                e.spin(0.1)
                XCTAssertEqual(title().baseline, before.baseline, accuracy: 0.01, "\(target) at \(w) wide")
            }
            XCTAssertEqual(e.text, md)
        }
    }

    /// The caret stays in sight through a zoom, though it moved while zoomed; in typewriter mode it
    /// sits in the middle of the window, zooming in and out.
    func testTheCaretStaysInSightAfterZooming() throws {
        let children = (1...70).map { "    - child \($0)" }.joined(separator: "\n")
        let md = "# Notes\n\n- item\n\(children)\n- after\n"
        for typewriter in [false, true] {
            let e = LiveEditor(md) { $0.typewriterScrolling = typewriter }
            defer { e.close() }
            func inSight(_ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
                let caret = try XCTUnwrap(e.tv.caretFrame(), file: file, line: line)
                let vis = e.tv.visibleRect
                XCTAssertTrue(vis.contains(NSPoint(x: caret.midX, y: caret.midY)), "\(label): \(caret) in \(vis)", file: file, line: line)
                if typewriter { XCTAssertEqual(caret.midY, vis.midY, accuracy: caret.height, "\(label): in the middle", file: file, line: line) }
            }
            let child = (md as NSString).range(of: "child 50").location
            e.caret(at: child)
            e.spin(0.05)
            XCTAssertTrue(e.tv.zoom(into: at("- item", in: e), animated: false))
            e.spin(0.05)
            XCTAssertEqual(e.tv.selectedRange().location, child, "kept: the zoom shows it")
            if typewriter { try inSight("typewriter, zoomed in") }
            e.caret(at: (md as NSString).range(of: "child 70").location)
            e.tv.scrollRangeToVisible(e.tv.selectedRange())
            e.spin(0.05)
            e.tv.zoomOut(animated: false)
            e.spin(0.05)
            try inSight("zoomed out")
        }
    }

    /// The zoom animation ends on the page itself: its last frame (every slide and fade done) is,
    /// pixel for pixel, the page drawn once the motion is taken away. Nothing shifts or sharpens.
    func testTheZoomAnimationEndsOnThePageItself() throws {
        Motion.overrideReduced = false
        defer { Motion.overrideReduced = nil }
        let md = "# Outline\n\nA paragraph before the list.\n\n- Groceries\n    - Fruit\n        - Apples\n    - Vegetables\n    a note under groceries\n- [ ] Call the bank\n    - [x] find the card\n\nafter the list\n"
        func pixels(_ draw: (CGContext) -> Void, size: NSSize, scale: CGFloat) -> [UInt8] {
            let w = Int(size.width * scale), h = Int(size.height * scale)
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.scaleBy(x: scale, y: scale)
            draw(ctx)
            return px
        }
        let moves: [(String, (LiveEditor) -> Void)] = [
            ("in", { e in e.tv.zoom(into: self.at("- Groceries", in: e)) }),
            ("deeper", { e in e.tv.zoom(into: self.at("- Groceries", in: e), animated: false); e.spin(0.1); e.tv.zoom(into: self.at("    - Fruit", in: e)) }),
            ("out", { e in e.tv.zoom(into: self.at("- [ ] Call", in: e), animated: false); e.spin(0.1); e.tv.zoomOut() }),
        ]
        for font in [FontChoice.sans, .serif] {
            for (name, move) in moves {
                let e = LiveEditor(md) { $0.fontChoice = font }
                defer { e.close() }
                e.spin(0.1)
                move(e)
                let overlay = try XCTUnwrap(e.tv.outlining.motion, "\(font) \(name): animated")
                let scale = e.window.backingScaleFactor
                let size = overlay.bounds.size
                // The overlay's model tree is where every animation ends.
                let last = pixels({ overlay.layer!.render(in: $0) }, size: size, scale: scale)
                e.spin(1.0)
                XCTAssertNil(e.tv.outlining.motion)
                let vis = e.tv.visibleRect
                XCTAssertEqual(vis.size, size)
                e.tv.drawsBackground = true
                e.tv.backgroundColor = e.tv.palette.page
                let rep = try XCTUnwrap(e.tv.bitmapImageRepForCachingDisplay(in: vis))
                e.tv.cacheDisplay(in: vis, to: rep)
                let page = pixels({ $0.draw(rep.cgImage!, in: CGRect(origin: .zero, size: size)) }, size: size, scale: scale)
                var differing = 0
                for i in stride(from: 0, to: min(last.count, page.count), by: 4) where (0..<3).contains(where: { abs(Int(last[i + $0]) - Int(page[i + $0])) > 10 }) {
                    differing += 1
                }
                XCTAssertEqual(differing, 0, "\(font) \(name): pixels that change when the motion ends")
            }
        }
    }

    /// Fuzz: random keys in a zoomed item never change the page outside it, never leave a line of it
    /// outside the item, and the layout keeps up. Nested by four spaces, two, tabs; an item at the
    /// page's end without a newline.
    func testRandomEditingInAZoomedItemStaysInside() {
        let pages: [(md: String, item: String, before: String, after: String)] = [
            ("# Page\n\n- before\n- [ ] item\n    - child\n        - deep\n    a note\n1. after\n", "- [ ] item", "# Page\n\n- before\n", "1. after\n"),
            ("- a\n  - b\n    - c\n  plain\n- z\n", "- a", "", "- z\n"),
            ("- top\n\t- [x] done\n\t\t- t\n\tnote\n- end\n", "\t- [x] done", "- top\n", "- end\n"),
            ("Text\n\n1. one\n    1. sub\n2. two", "2. two", "Text\n\n1. one\n    1. sub\n", ""),
        ]
        let rounds = Int(ProcessInfo.processInfo.environment["ZOOM_FUZZ_ROUNDS"] ?? "") ?? 12
        for round in 0..<rounds {
            var rng = SeededRNG(state: UInt64(round) &* 7919 &+ 17)
            let page = pages[round % pages.count]
            let e = zoomed(page.md, into: page.item)
            defer { e.close() }
            for step in 0..<40 {
                let len = (e.text as NSString).length
                guard let zoom = e.tv.zoomedRange else { return XCTFail("round \(round) step \(step): zoom dropped") }
                let at = Int.random(in: zoom.location...min(NSMaxRange(zoom), len), using: &rng)
                switch Int.random(in: 0..<10, using: &rng) {
                case 0: e.caret(at); e.type("\n")
                case 1: e.caret(at); e.command(#selector(NSResponder.deleteBackward(_:)))
                case 2: e.caret(at); e.command(#selector(NSResponder.insertTab(_:)))
                case 3: e.caret(at); e.command(#selector(NSResponder.insertBacktab(_:)))
                case 4: e.caret(at); e.type("- ")
                case 5: e.event { e.tv.selectAll(nil) }; e.type("z")
                case 6:
                    let pb = NSPasteboard(name: .init("TypeZoomFuzz-\(UUID().uuidString)"))
                    pb.clearContents(); pb.setString("p\nq\n    r", forType: .string)
                    e.caret(at); e.event { _ = e.tv.readSelection(from: pb, type: .string) }
                case 7: e.select(NSRange(location: at, length: min(5, max(0, min(NSMaxRange(zoom), len) - at)))); e.command(#selector(NSResponder.deleteBackward(_:)))
                case 8: e.undo.undo()
                default: e.caret(at); e.type("ab")
                }
                if Int.random(in: 0..<4, using: &rng) == 0, e.undo.canRedo { e.undo.redo() }
                let ns = e.text as NSString
                XCTAssertTrue(e.text.hasPrefix(page.before), "round \(round) step \(step): \(e.text.debugDescription)")
                XCTAssertTrue(e.text.hasSuffix(page.after), "round \(round) step \(step): \(e.text.debugDescription)")
                if let lm = e.tv.layoutManager, let n = glyphTreeCharacterCount(lm) { XCTAssertEqual(n, ns.length) }
                guard let zoom = e.tv.zoomedRange else { continue }
                let shown = ns.substring(with: zoom)
                XCTAssertNotNil(BlockMap(ns).itemIndex(at: zoom.location), "round \(round) step \(step): still an item: \(shown.debugDescription)")
                let own = TypeTextView.columns(of: String(shown.prefix { $0 == " " || $0 == "\t" }))
                for line in shown.components(separatedBy: "\n").dropFirst() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    let columns = TypeTextView.columns(of: String(line.prefix { $0 == " " || $0 == "\t" }))
                    XCTAssertGreaterThanOrEqual(columns, own + 2, "round \(round) step \(step): \(line.debugDescription) in \(shown.debugDescription)")
                }
            }
        }
    }
}
