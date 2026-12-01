import XCTest
import SwiftUI
@testable import TypeApp

/// Back and Forward, Open Quickly, page links, backlinks and updating links after a rename.
@MainActor
final class NavigationTests: XCTestCase {
    private var dirs: [URL] = []

    override func tearDown() {
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        dirs = []
        super.tearDown()
    }

    private func spin(until condition: () -> Bool = { false }, timeout: TimeInterval = 0.2) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func page(_ title: String, notebook: String = "Ideas", file: String? = nil, age: TimeInterval = 0) -> LinkablePage {
        let nb = URL(fileURLWithPath: "/lib/\(notebook)")
        return LinkablePage(url: nb.appendingPathComponent("\(file ?? title).md"), notebook: nb, title: title,
                            modified: Date(timeIntervalSince1970: 1_000_000 - age))
    }

    private func url(_ notebook: String) -> URL { URL(fileURLWithPath: "/lib/\(notebook)") }

    // MARK: History

    func testHistoryBackAndForwardRestoreWhereYouWere() {
        let a = URL(fileURLWithPath: "/lib/A/a.md"), b = URL(fileURLWithPath: "/lib/A/b.md"), c = URL(fileURLWithPath: "/lib/A/c.md")
        var h = NavigationHistory()
        XCTAssertFalse(h.canGoBack)
        h.push(HistoryEntry(page: a, selection: NSRange(location: 12, length: 0), scrollY: 340))
        h.push(HistoryEntry(page: b, selection: NSRange(location: 3, length: 2), scrollY: 0))
        let here = HistoryEntry(page: c, selection: NSRange(location: 7, length: 0), scrollY: 90)

        let back1 = h.goBack(from: here)
        XCTAssertEqual(back1, HistoryEntry(page: b, selection: NSRange(location: 3, length: 2), scrollY: 0))
        let back2 = h.goBack(from: back1!)
        XCTAssertEqual(back2?.page, a)
        XCTAssertEqual(back2?.selection, NSRange(location: 12, length: 0))
        XCTAssertEqual(back2?.scrollY, 340)
        XCTAssertNil(h.goBack(from: back2!))
        XCTAssertTrue(h.canGoForward)

        let fwd1 = h.goForward(from: back2!)
        XCTAssertEqual(fwd1?.page, b)
        let fwd2 = h.goForward(from: fwd1!)
        XCTAssertEqual(fwd2, here, "forward returns to exactly where Back left from")
        XCTAssertFalse(h.canGoForward)
    }

    func testVisitingSomewhereNewClearsForward() {
        let a = URL(fileURLWithPath: "/lib/A/a.md"), b = URL(fileURLWithPath: "/lib/A/b.md")
        var h = NavigationHistory()
        h.push(HistoryEntry(page: a, selection: NSRange(), scrollY: 0))
        _ = h.goBack(from: HistoryEntry(page: b, selection: NSRange(), scrollY: 0))
        XCTAssertTrue(h.canGoForward)
        h.push(HistoryEntry(page: a, selection: NSRange(location: 4, length: 0), scrollY: 0))
        XCTAssertFalse(h.canGoForward)
        // Leaving the same spot twice in a row is one entry.
        h.push(HistoryEntry(page: a, selection: NSRange(location: 4, length: 0), scrollY: 50))
        XCTAssertEqual(h.back.count, 1)
    }

    func testHistoryFollowsARenamedPageOrNotebook() {
        var h = NavigationHistory()
        h.push(HistoryEntry(page: URL(fileURLWithPath: "/lib/A/Old.md"), selection: NSRange(), scrollY: 0))
        h.push(HistoryEntry(page: URL(fileURLWithPath: "/lib/A/Other.md"), selection: NSRange(), scrollY: 0))
        h.relocate(from: URL(fileURLWithPath: "/lib/A/Old.md"), to: URL(fileURLWithPath: "/lib/A/New.md"))
        XCTAssertEqual(h.back.map(\.page.lastPathComponent), ["New.md", "Other.md"])
        h.relocate(from: URL(fileURLWithPath: "/lib/A"), to: URL(fileURLWithPath: "/lib/B"))
        XCTAssertEqual(h.back.map(\.page.path), ["/lib/B/New.md", "/lib/B/Other.md"])
        h.prune { $0.lastPathComponent != "Other.md" }
        XCTAssertEqual(h.back.count, 1)
    }

    func testRestoringPutsCaretAndScrollBack() {
        let md = "# Long\n\n" + (1...200).map { "Line \($0) of a long page." }.joined(separator: "\n\n") + "\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.controller.restorePosition(selection: NSRange(location: 900, length: 4), scrollY: 1500, animated: false)
        XCTAssertEqual(e.tv.selectedRange(), NSRange(location: 900, length: 4))
        XCTAssertEqual(e.tv.enclosingScrollView!.contentView.bounds.origin.y, 1500, accuracy: 1)
        XCTAssertEqual(e.text, md, "restoring never changes the text")
    }

    // MARK: Open Quickly

    func testFuzzyMatchPrefersWordStartsAndRuns() {
        let words = FuzzyMatch.match("gn", in: "Garden Notes")!
        let middle = FuzzyMatch.match("gn", in: "Long Ago Notes")!
        XCTAssertGreaterThan(words.score, middle.score)
        XCTAssertEqual(words.ranges, [NSRange(location: 0, length: 1), NSRange(location: 7, length: 1)])
        XCTAssertNil(FuzzyMatch.match("ng", in: "Gn"), "letters must be in order")
        // Consecutive letters beat scattered ones.
        XCTAssertGreaterThan(FuzzyMatch.match("plan", in: "Plants")!.score, FuzzyMatch.match("plan", in: "Polar bear and nothing")!.score)
    }

    func testFuzzyMatchIgnoresCaseAndAccents() {
        let m = FuzzyMatch.match("CAFE", in: "Le café du coin")
        XCTAssertNotNil(m)
        XCTAssertEqual(m?.ranges, [NSRange(location: 3, length: 4)])
        XCTAssertNotNil(FuzzyMatch.match("resume", in: "Résumé draft"))
    }

    func testOpenQuicklyRanksShorterTitlesAndRecentPages() {
        let pages = [page("Garden planning, long notes for spring"), page("Garden"), page("Gardening", age: 10)]
        XCTAssertEqual(QuickOpen.pages("gard", in: pages, recent: []).map(\.page.title).first, "Garden", "the exact title wins")
        let recent = [page("Weekly review"), page("Weekend reading"), page("Werewolf story")]
        let lifted = QuickOpen.pages("we", in: recent, recent: [recent[2].url])
        XCTAssertEqual(lifted.first?.page.title, "Werewolf story", "a page opened recently is lifted")
        // Nothing typed: recent pages first (most recent first), then the newest.
        let empty = QuickOpen.pages("", in: recent, recent: [recent[1].url])
        XCTAssertEqual(empty.map(\.page.title), ["Weekend reading", "Weekly review", "Werewolf story"])
    }

    func testOpenQuicklyListsAPagesHeadings() {
        let garden = page("Garden"), other = page("Recipes")
        let outline = DocumentAnalysis.analyze("# Garden\n\n## Roses\n\n## Tomatoes\n\n### Watering\n").1
        let rows = QuickOpen.results("gar#wat", pages: [garden, other], recent: [], current: other, currentOutline: []) { p in
            p.url == garden.url ? outline : []
        }
        XCTAssertEqual(rows.map(\.heading), ["Watering"])
        XCTAssertEqual(rows.first?.page.url, garden.url)
        XCTAssertEqual(rows.first?.level, 3)
        // `page#` lists every heading but the title, in page order.
        let all = QuickOpen.results("garden#", pages: [garden, other], recent: [], current: nil, currentOutline: []) { _ in outline }
        XCTAssertEqual(all.map(\.heading), ["Roses", "Tomatoes", "Watering"])
    }

    func testOpenQuicklyHashListsTheCurrentPagesHeadings() {
        let current = page("Trip")
        let outline = DocumentAnalysis.analyze("# Trip\n\n## Packing list\n\n## Places\n").1
        let rows = QuickOpen.results("#pl", pages: [current, page("Places to eat")], recent: [], current: current, currentOutline: outline) { _ in [] }
        XCTAssertEqual(rows.map(\.heading), ["Places", "Packing list"], "\"Pl\" as a run beats \"P…l\"")
        XCTAssertEqual(QuickOpen.Query("#pl"), .currentHeadings("pl"))
        XCTAssertEqual(QuickOpen.Query("Trip # pack"), .headings(page: "Trip", heading: "pack"))
    }

    // MARK: Parsing links

    func testParsesEveryLinkForm() {
        let text = "[[Garden]] [[Garden#Roses]] [[#Intro]] [[Garden|the garden]] [[Work/Garden]] [[Work/Garden#Beds|beds]]"
        let links = PageLinks.links(in: text)
        XCTAssertEqual(links.count, 6)
        XCTAssertEqual(links[0].page, "Garden"); XCTAssertNil(links[0].heading)
        XCTAssertEqual(links[1].page, "Garden"); XCTAssertEqual(links[1].heading, "Roses")
        XCTAssertTrue(links[2].isSamePage); XCTAssertEqual(links[2].heading, "Intro")
        XCTAssertEqual(links[3].alias, "the garden"); XCTAssertEqual(links[3].shownText, "the garden")
        XCTAssertEqual(links[4].notebook, "Work"); XCTAssertEqual(links[4].page, "Garden")
        XCTAssertEqual(links[5].notebook, "Work"); XCTAssertEqual(links[5].heading, "Beds"); XCTAssertEqual(links[5].alias, "beds")
        let ns = text as NSString
        XCTAssertEqual(ns.substring(with: links[5].pageRange), "Garden")
        XCTAssertEqual(ns.substring(with: links[5].range), "[[Work/Garden#Beds|beds]]")
    }

    func testCodeAndEscapedBracketsAreNeverLinks() {
        let text = "`[[Not]]` and \\[\\[Nope]] and [[Yes]]\n```\n[[Code]]\n```\n<!-- [[Hidden]] -->\n"
        XCTAssertEqual(PageLinks.links(in: text).map(\.page), ["Yes"])
        XCTAssertTrue(PageLinks.links(in: "[[ ]] [[|x]]").isEmpty)
    }

    // MARK: Resolving

    func testResolutionIgnoresCaseAccentsAndSpaces() {
        let cafe = page("Café  Notes")
        let resolver = PageLinkResolver(pages: [cafe, page("Other")])
        for written in ["[[cafe notes]]", "[[CAFÉ NOTES]]", "[[ Cafe   notes ]]"] {
            XCTAssertEqual(resolver.resolve(PageLinks.links(in: written)[0], from: nil)?.url, cafe.url, written)
        }
        XCTAssertNil(resolver.resolve(PageLinks.links(in: "[[Cafes]]")[0], from: nil))
    }

    func testDuplicateTitlesPreferTheOwnNotebookThenNotebookOrder() {
        let work = page("Plan", notebook: "Work"), home = page("Plan", notebook: "Home")
        let resolver = PageLinkResolver(pages: [work, home], notebookOrder: [url("Home"), url("Work")])
        let link = PageLinks.links(in: "[[Plan]]")[0]
        XCTAssertEqual(resolver.resolve(link, from: url("Work"))?.url, work.url, "the linking page's own notebook wins")
        XCTAssertEqual(resolver.resolve(link, from: url("Home"))?.url, home.url)
        XCTAssertEqual(resolver.resolve(link, from: url("Elsewhere"))?.url, home.url, "then notebooks in sidebar order")
        XCTAssertEqual(resolver.resolve(PageLinks.links(in: "[[work/plan]]")[0], from: url("Home"))?.url, work.url)
        XCTAssertTrue(resolver.isAmbiguous("plan"))
        // Suggestions write `Notebook/` only when the title alone would find another page.
        XCTAssertEqual(resolver.markdown(for: work, from: url("Home")), "[[Work/Plan]]")
        XCTAssertEqual(resolver.markdown(for: work, heading: "Goals", from: url("Work")), "[[Plan#Goals]]")
    }

    func testTitleWithASlashStillResolves() {
        let p = page("Q1/Q2 review")
        let resolver = PageLinkResolver(pages: [p])
        XCTAssertEqual(resolver.resolve(PageLinks.links(in: "[[Q1/Q2 review]]")[0], from: nil)?.url, p.url)
    }

    // MARK: Styling

    func testStylingHidesOnlyTheBrackets() {
        let md = "See [[Garden]] and [[Garden#Roses]] today.\n"
        let e = LiveEditor(md)
        defer { e.close() }
        XCTAssertEqual(e.visible, "See Garden and Garden#Roses today.\n", "only the brackets are hidden (the # is drawn as ›)")
        XCTAssertEqual(e.text, md, "styling never changes the text")
        let at = (md as NSString).range(of: "Garden").location
        XCTAssertNotNil(e.tv.textStorage!.attribute(.typePageLink, at: at, effectiveRange: nil))
        XCTAssertEqual(e.tv.pageLink(at: at)?.page, "Garden")
    }

    func testStylingHidesTheTargetBehindShownText() {
        let md = "Read [[Work/Garden#Beds|the beds]] first, and [[#Intro]].\n"
        let e = LiveEditor(md)
        defer { e.close() }
        XCTAssertEqual(e.visible, "Read the beds first, and Intro.\n")
        XCTAssertEqual(e.text, md)
    }

    func testMissingPageIsDimmedWithADottedUnderline() {
        let md = "A [[Zq Page That Does Not Exist]] here.\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let at = (md as NSString).range(of: "Zq").location
        let style = e.tv.textStorage!.attribute(.underlineStyle, at: at, effectiveRange: nil) as? Int ?? 0
        XCTAssertTrue(NSUnderlineStyle(rawValue: style).contains(.patternDot))
        XCTAssertEqual(e.text, md)
    }

    func testLinkWithEmphasisInsideKeepsItsCharacters() {
        let md = "A [[My *odd* title]] here.\n"
        let e = LiveEditor(md)
        defer { e.close() }
        XCTAssertEqual(e.visible, "A My *odd* title here.\n", "a page's title is literal, not Markdown")
    }

    func testPageLinksGetNoSpellingMarksOrCorrections() {
        let md = "See [[Qzxv Plnt]] and qzxv \"here\".\n"
        let e = LiveEditor(md)
        defer { e.close() }
        e.spin()
        let ns = e.text as NSString
        let inLink = ns.range(of: "Qzxv"), outside = ns.range(of: "qzxv")
        let lm = e.tv.layoutManager!
        func marked(_ r: NSRange) -> Bool { lm.temporaryAttribute(.spellingState, atCharacterIndex: r.location, effectiveRange: nil) != nil }

        // No squiggle under a link; the words around it are marked as before.
        e.tv.setSpellingState(NSAttributedString.SpellingState.spelling.rawValue, range: NSRange(location: 0, length: ns.length))
        XCTAssertFalse(marked(inLink))
        XCTAssertTrue(marked(outside))

        // Autocorrect never reaches into a link (it would point the link at another page); quotes still curl.
        let quote = ns.range(of: "\"here\"")
        let results = [NSTextCheckingResult.correctionCheckingResult(range: inLink, replacementString: "Quiz"),
                       NSTextCheckingResult.correctionCheckingResult(range: outside, replacementString: "quiz"),
                       NSTextCheckingResult.quoteCheckingResult(range: quote, replacementString: "“here”")]
        XCTAssertEqual(e.tv.resultsOutsidePageLinks(results).map(\.range), [outside, quote])
        XCTAssertEqual(e.text, md)
    }

    func testTypingTwoBracketsOpensALink() {
        let e = LiveEditor("See \n")
        defer { e.close() }
        e.caret(at: 4)
        e.type("[[")
        XCTAssertEqual(e.text, "See [[]]\n")
        XCTAssertEqual(e.tv.selectedRange().location, 6)
        XCTAssertNotNil(e.controller.navigation.suggest, "suggestions open")
        e.type("Qzxv Nothing")
        e.tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(e.text, "See [[Qzxv Nothing]]\n", "with no page to pick, Return keeps the link as typed")
        XCTAssertEqual(e.tv.selectedRange().location, (e.text as NSString).length - 1)
        XCTAssertNil(e.controller.navigation.suggest)
    }

    // MARK: Export

    func testExportShowsShownText() {
        let html = MarkdownHTML.render("See [[Garden|the garden]], [[Plan]] and [[Trip#Day 1]]. `[[Code]]`\n")
        XCTAssertTrue(html.contains("See the garden, Plan and Trip › Day 1."), html)
        XCTAssertFalse(html.contains("[[Garden"), html)
        XCTAssertTrue(html.contains("<code>[[Code]]</code>"), "code keeps its brackets: \(html)")
        // Ordinary links and emphasis still render.
        let mixed = MarkdownHTML.render("**Bold** [[A *b*]] and [x](https://example.com)\n")
        XCTAssertTrue(mixed.contains("<strong>Bold</strong> A *b* and <a href=\"https://example.com\">x</a>"), mixed)
    }

    // MARK: Backlinks

    func testBacklinkIndex() {
        let garden = page("Garden", notebook: "Home")
        let diary = page("Diary", notebook: "Home", age: 100)
        let work = page("Standup", notebook: "Work", age: 10)
        let other = page("Garden", notebook: "Work", file: "Garden 2")
        let docs = [
            LinkDocument(page: garden, text: "# Garden\n\n[[Garden]] links to itself.\n"),
            LinkDocument(page: diary, text: "# Diary\n\n- Spent the day in the [[garden|Garden]] again.\n- And [[Garden]].\n"),
            LinkDocument(page: work, text: "# Standup\n\n[[Garden]] is the Work one; [[Home/Garden#Beds]] is ours.\n"),
            LinkDocument(page: other, text: "# Garden\n\nNothing here.\n"),
        ]
        let resolver = PageLinkResolver(pages: [garden, diary, work, other], notebookOrder: [url("Home"), url("Work")])
        let found = PageLinks.backlinks(to: garden.url, in: docs, resolver: resolver)
        XCTAssertEqual(found.map(\.source.title), ["Standup", "Diary"], "one row per page, newest first, never the page itself")
        let diaryRow = found[1]
        XCTAssertEqual(diaryRow.snippet, "Spent the day in the Garden again.")
        XCTAssertEqual((diaryRow.snippet as NSString).substring(with: diaryRow.marks[0]), "Garden")
        XCTAssertEqual((docs[1].text as NSString).substring(with: diaryRow.range), "[[garden|Garden]]", "the row knows where the link is")
        let standupRow = found[0]
        XCTAssertEqual((docs[2].text as NSString).substring(with: standupRow.range), "[[Home/Garden#Beds]]",
                       "the Work page's bare [[Garden]] is its own notebook's Garden")
    }

    // MARK: Renames

    func testRetargetRewritesOnlyTheTarget() {
        let original = "# Notes\r\n\n  * [[Garden]] — [[garden#Roses|my roses]]\t\n> [[Home/GARDEN#Beds]] [[Other]] `[[Garden]]` ünïcødé 🌱\n"
        let resolver = PageLinkResolver(pages: [page("Garden", notebook: "Home"), page("Other", notebook: "Home")])
        let links = PageLinks.links(in: original).filter { resolver.resolve($0, from: url("Home"))?.title == "Garden" }
        XCTAssertEqual(links.count, 3)
        let out = PageLinks.apply(PageLinks.retargetEdits(links, to: "Kitchen Garden", notebookName: "Home"), to: original)
        XCTAssertEqual(out, "# Notes\r\n\n  * [[Kitchen Garden]] — [[Kitchen Garden#Roses|my roses]]\t\n> [[Home/Kitchen Garden#Beds]] [[Other]] `[[Garden]]` ünïcødé 🌱\n")
        // Every byte outside the targets is as it was.
        let before = original.replacingOccurrences(of: "[[Garden]] —", with: "").replacingOccurrences(of: "[[garden#", with: "").replacingOccurrences(of: "Home/GARDEN#", with: "")
        let after = out.replacingOccurrences(of: "[[Kitchen Garden]] —", with: "").replacingOccurrences(of: "[[Kitchen Garden#", with: "").replacingOccurrences(of: "Home/Kitchen Garden#", with: "")
        XCTAssertEqual(Data(before.utf8), Data(after.utf8))
    }

    func testRenameChangesNothingUntilUpdateThenOnlyLinkTargets() throws {
        let store = LibraryStore.shared
        let tag = UUID().uuidString.prefix(6)
        let home = store.rootURL.appendingPathComponent("NavHome-\(tag)", isDirectory: true)
        let away = store.rootURL.appendingPathComponent("NavAway-\(tag)", isDirectory: true)
        for dir in [home, away] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            dirs.append(dir)
        }
        let gardenURL = home.appendingPathComponent("Zq Garden \(tag).md")
        try Data("# Zq Garden \(tag)\n\nRoses.\n".utf8).write(to: gardenURL)
        let linking = "# Notes\n\nSee [[zq garden \(tag)]],\t[[Zq Garden \(tag)#Roses|the roses]] and [[Other]].  \n`[[Zq Garden \(tag)]]` stays. ünï 🌱\n"
        let linkingURL = away.appendingPathComponent("Notes.md")
        try Data(linking.utf8).write(to: linkingURL)
        let quiet = "# Quiet\n\nNo links here.\n"
        let quietURL = away.appendingPathComponent("Quiet.md")
        try Data(quiet.utf8).write(to: quietURL)
        store.refresh()
        PageDirectory.shared.rebuild()

        let state = LibraryWindowState()
        let controller = EditorController()
        state.editor = controller
        state.rename(gardenURL, to: "Kitchen \(tag)", isNotebook: false)
        spin(until: { controller.navigation.renamePrompt != nil }, timeout: 3)

        let prompt = try XCTUnwrap(controller.navigation.renamePrompt, "the prompt is offered")
        XCTAssertEqual(prompt.linkCount, 2)
        XCTAssertEqual(prompt.changes.map(\.page.title), ["Notes"])
        XCTAssertEqual(try Data(contentsOf: linkingURL), Data(linking.utf8), "nothing changes before Update")

        // Not now: still nothing.
        state.navigation.dismissRename()
        spin()
        XCTAssertNil(controller.navigation.renamePrompt)
        XCTAssertEqual(try Data(contentsOf: linkingURL), Data(linking.utf8))

        state.navigation.applyRename(prompt)
        let expected = "# Notes\n\nSee [[Kitchen \(tag)]],\t[[Kitchen \(tag)#Roses|the roses]] and [[Other]].  \n`[[Zq Garden \(tag)]]` stays. ünï 🌱\n"
        XCTAssertEqual(try Data(contentsOf: linkingURL), Data(expected.utf8), "only the link targets changed")
        XCTAssertEqual(try Data(contentsOf: quietURL), Data(quiet.utf8))
        store.refresh()
    }

    func testRenameFindsTheLinksAgainInTheTextItChanges() throws {
        let store = LibraryStore.shared
        let tag = UUID().uuidString.prefix(6)
        let dir = store.rootURL.appendingPathComponent("NavStale-\(tag)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let targetURL = dir.appendingPathComponent("Zq Target \(tag).md")
        try Data("# Zq Target \(tag)\n".utf8).write(to: targetURL)
        let linkingURL = dir.appendingPathComponent("Linking.md")
        try Data("# Linking\n\nSee [[Zq Target \(tag)]].\n".utf8).write(to: linkingURL)
        store.refresh()
        PageDirectory.shared.rebuild()

        let state = LibraryWindowState()
        let controller = EditorController()
        state.editor = controller
        state.rename(targetURL, to: "Zq Moved \(tag)", isNotebook: false)
        spin(until: { controller.navigation.renamePrompt != nil }, timeout: 3)
        let prompt = try XCTUnwrap(controller.navigation.renamePrompt)

        // The page changes after the directory read it, keeping its date (as a save of Type's own
        // can): the link is no longer where the directory saw it, and the text is now longer.
        let date = try FileManager.default.attributesOfItem(atPath: linkingURL.path)[.modificationDate] as! Date
        let changed = "# Linking\n\nA new paragraph went in above, long enough to move the link well past where it was.\n\nSee [[Zq Target \(tag)]].\n"
        try Data(changed.utf8).write(to: linkingURL)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: linkingURL.path)

        state.navigation.applyRename(prompt)
        XCTAssertEqual(try String(contentsOf: linkingURL, encoding: .utf8), changed.replacingOccurrences(of: "[[Zq Target \(tag)]]", with: "[[Zq Moved \(tag)]]"),
                       "only the link changed, wherever it is now")
        store.refresh()
    }

    func testRewriteGoesThroughAnOpenEditorSoItCanBeUndone() {
        let md = "Go to [[Old]] now.\n"
        let e = LiveEditor(md)
        defer { e.close() }
        let link = PageLinks.links(in: e.text)[0]
        let edits = PageLinks.retargetEdits([link], to: "New")
        e.tv.undoManager?.removeAllActions()
        e.tv.breakUndoCoalescing()
        for edit in edits.reversed() { _ = e.tv.replaceUndoably(edit.range, with: edit.replacement) }
        XCTAssertEqual(e.text, "Go to [[New]] now.\n")
        e.tv.undoManager?.undo()
        XCTAssertEqual(e.text, md)
    }
}
