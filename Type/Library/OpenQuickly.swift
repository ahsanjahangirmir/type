import Foundation
import SwiftUI

/// One row of Open Quickly or the link suggestions: a page, or a heading in one.
struct QuickItem: Identifiable, Hashable {
    let page: LinkablePage
    /// Set for a heading row: its text, level and where it is in the page.
    var heading: String?
    var level = 0
    var location = 0
    /// Where the query's letters are in the row's main text (the title, or the heading).
    var matches: [NSRange] = []
    var score: Double = 0
    /// Set for a page found by its text rather than its title.
    var found: TextMatch?

    var id: String { (found == nil ? "" : "text|") + page.url.path + (heading.map { "#\(location)|\($0)" } ?? "") }
    var text: String { heading ?? page.title }
}

/// Where a page's text matched an Open Quickly query.
struct TextMatch: Hashable {
    /// A line of the page around the match, as a reader sees it, and where the match is in it.
    var snippet: String
    var snippetMatches: [NSRange]
    /// What to look for when the page opens: the query's words together, else any of them.
    var phrase: String
    var terms: [String]
    /// Whether the words are there together, as typed.
    var isPhrase: Bool
}

/// Ranking pages and headings for a query. Pure, so it can be tested.
enum QuickOpen {
    /// What a query asks for: pages, a page's headings (`page#heading`), or the current page's (`#heading`).
    enum Query: Equatable {
        case pages(String)
        case headings(page: String, heading: String)
        case currentHeadings(String)

        init(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let hash = trimmed.firstIndex(of: "#") {
                let page = trimmed[..<hash].trimmingCharacters(in: .whitespaces)
                let heading = trimmed[trimmed.index(after: hash)...].trimmingCharacters(in: .whitespaces)
                self = page.isEmpty ? .currentHeadings(heading) : .headings(page: page, heading: heading)
            } else {
                self = .pages(trimmed)
            }
        }
    }

    /// Pages matching `query`, best first. Pages visited recently (`recent`, most recent first) get a lift.
    /// With no query: the recent pages, then the most recently modified.
    static func pages(_ query: String, in pages: [LinkablePage], recent: [URL], excluding current: URL? = nil, limit: Int = 50) -> [QuickItem] {
        let recency = Dictionary(recent.enumerated().map { ($1.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
        let candidates = pages.filter { $0.url.standardizedFileURL != current?.standardizedFileURL }
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            let visited = candidates.filter { recency[$0.url.standardizedFileURL] != nil }
                .sorted { recency[$0.url.standardizedFileURL]! < recency[$1.url.standardizedFileURL]! }
            let rest = candidates.filter { recency[$0.url.standardizedFileURL] == nil }.sorted { $0.modified > $1.modified }
            return (visited + rest).prefix(limit).map { QuickItem(page: $0) }
        }
        var items: [QuickItem] = []
        // Titles with every word typed, but not in that order ("plan quarterly" for "Quarterly Plan"):
        // after the titles that match as typed.
        var reordered: [QuickItem] = []
        let terms = LibrarySearch.terms(query)
        for page in candidates {
            if let m = FuzzyMatch.match(query, in: page.title) {
                var score = m.score
                if let r = recency[page.url.standardizedFileURL] { score += max(0, 8 - Double(r) * 0.8) }
                items.append(QuickItem(page: page, matches: m.ranges, score: score))
            } else if terms.count > 1 {
                let title = page.title as NSString
                let marks = terms.map { LibrarySearch.ranges(of: $0, in: title) }
                guard marks.allSatisfy({ !$0.isEmpty }) else { continue }
                let score = recency[page.url.standardizedFileURL].map { max(0, 8 - Double($0) * 0.8) } ?? 0
                reordered.append(QuickItem(page: page, matches: marks.flatMap { $0 }.sorted { $0.location < $1.location }, score: score))
            }
        }
        func best(_ a: QuickItem, _ b: QuickItem) -> Bool {
            if a.score != b.score { return a.score > b.score }
            if a.page.modified != b.page.modified { return a.page.modified > b.page.modified }
            return a.page.title.localizedStandardCompare(b.page.title) == .orderedAscending
        }
        return Array((items.sorted(by: best) + reordered.sorted(by: best)).prefix(limit))
    }

    /// The headings of `page` matching `query`, in page order when the query is empty, else best first.
    static func headings(_ query: String, of page: LinkablePage, outline: [OutlineItem]) -> [QuickItem] {
        // The page's own title heading is the page itself.
        let list = outline.enumerated().filter { i, item in !(i == 0 && PageLinks.key(item.title) == PageLinks.key(page.title)) }.map(\.element)
        let items: [QuickItem] = list.compactMap { item in
            guard let m = FuzzyMatch.match(query, in: item.title) else { return nil }
            return QuickItem(page: page, heading: item.title, level: item.level, location: item.location, matches: m.ranges, score: m.score)
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        return items.enumerated().sorted { a, b in a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset }.map(\.element)
    }

    /// Whether Open Quickly looks in the pages' text for `raw` too: a page query of two letters or more.
    static func searchesText(_ raw: String) -> Bool {
        guard case .pages(let q) = Query(raw) else { return false }
        return q.filter { !$0.isWhitespace }.count >= 2 && !LibrarySearch.terms(q).isEmpty
    }

    /// About as many characters as a text match's line shows in the panel.
    nonisolated static let snippetWidth = 72

    /// Pages whose text has every word of `query` (in any order), for Open Quickly's "In page
    /// text": pages with the words together as typed first, then those visited recently, then the
    /// newest. `text` is each page as a reader sees it (`LibrarySearch.plainText`).
    nonisolated static func textMatches(_ query: String, in documents: [(page: LinkablePage, text: String)],
                                        excluding: Set<URL> = [], recent: [URL] = [], limit: Int = 30) -> [QuickItem] {
        let terms = LibrarySearch.terms(query)
        guard !terms.isEmpty else { return [] }
        let phrase = terms.joined(separator: " ")
        let recency = Dictionary(recent.enumerated().map { ($1.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
        let excluded = Set(excluding.map(\.standardizedFileURL))
        var found: [(item: QuickItem, phrase: Bool, recent: Int)] = []
        func has(_ term: String, _ text: NSString) -> Bool {
            text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]).location != NSNotFound
        }
        for (page, text) in documents where !excluded.contains(page.url.standardizedFileURL) {
            // A newer query has taken over.
            if Task.isCancelled { return [] }
            let ns = text as NSString
            guard terms.allSatisfy({ has($0, ns) }) else { continue }
            let together = terms.count == 1 || has(phrase, ns)
            // One line in the panel: cut short enough around the match that the match always shows.
            let (snippet, marks) = LibrarySearch.snippet(for: together ? [phrase] : terms, in: ns, title: page.title, width: snippetWidth)
            let title = page.title as NSString
            let titleMarks = terms.flatMap { LibrarySearch.ranges(of: $0, in: title) }.sorted { $0.location < $1.location }
            let match = TextMatch(snippet: snippet, snippetMatches: marks, phrase: phrase, terms: terms, isPhrase: together)
            found.append((QuickItem(page: page, matches: titleMarks, found: match), together, recency[page.url.standardizedFileURL] ?? Int.max))
        }
        return Array(found.sorted { a, b in
            if a.phrase != b.phrase { return a.phrase }
            if a.recent != b.recent { return a.recent < b.recent }
            if a.item.page.modified != b.item.page.modified { return a.item.page.modified > b.item.page.modified }
            return a.item.page.title.localizedStandardCompare(b.item.page.title) == .orderedAscending
        }.prefix(limit).map(\.item))
    }

    /// Everything Open Quickly lists for `raw`.
    static func results(_ raw: String, pages all: [LinkablePage], recent: [URL], current: LinkablePage?,
                        currentOutline: [OutlineItem], outline: (LinkablePage) -> [OutlineItem]) -> [QuickItem] {
        switch Query(raw) {
        case .pages(let q):
            return pages(q, in: all, recent: recent, excluding: q.isEmpty ? current?.url : nil)
        case .currentHeadings(let h):
            guard let current else { return [] }
            return headings(h, of: current, outline: currentOutline)
        case .headings(let p, let h):
            guard let page = pages(p, in: all, recent: recent).first?.page else { return [] }
            let outline = page.url == current?.url ? currentOutline : outline(page)
            return headings(h, of: page, outline: outline)
        }
    }
}

/// A window's Open Quickly panel (⇧⌘O): the query, its results and the highlighted row.
@MainActor
final class OpenQuicklyModel: ObservableObject {
    @Published private(set) var isOpen = false
    @Published var query = "" { didSet { if query != oldValue { refresh() } } }
    /// The pages (or headings) whose names match, then the pages whose text does.
    @Published private(set) var results: [QuickItem] = []
    @Published var selection: String?
    /// Bumped to put the cursor back in the field.
    @Published var focusRequest = 0
    /// Whether the pages' text is still being searched for the query.
    @Published private(set) var searchingText = false

    /// Supplies what the results are made from (set by the window).
    var source: () -> (pages: [LinkablePage], current: LinkablePage?, outline: [OutlineItem]) = { ([], nil, []) }
    /// Supplies every page to search the text of: open pages with their live text, the rest read later.
    var documents: () -> [(page: LinkablePage, live: String?)] = { [] }

    private var nameResults: [QuickItem] = []
    private var textResults: [QuickItem] = []
    private var textTask: Task<Void, Never>?

    func open() {
        query = ""
        refresh()
        withAnimation(Motion.animation(.snappy(duration: 0.18))) { isOpen = true }
        focusRequest += 1
    }

    func close() {
        textTask?.cancel()
        searchingText = false
        guard isOpen else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.16))) { isOpen = false }
    }

    func refresh() {
        let (pages, current, outline) = source()
        nameResults = QuickOpen.results(query, pages: pages, recent: RecentPages.shared.urls, current: current, currentOutline: outline) {
            PageDirectory.shared.headings(of: $0.url)
        }
        if QuickOpen.searchesText(query) {
            // The last query's text matches stay until this one's arrive (so the list doesn't blink
            // as you type), but never a page now listed by its name.
            let named = Set(nameResults.map(\.page.url))
            textResults.removeAll { named.contains($0.page.url) }
        } else {
            textResults = []
        }
        results = nameResults + textResults
        // A new query starts at the best match.
        selection = results.first?.id
        searchText()
    }

    /// Looks for the query in the pages' text, off the main thread, a moment after typing stops.
    private func searchText() {
        textTask?.cancel()
        guard QuickOpen.searchesText(query) else { searchingText = false; return }
        searchingText = true
        let query = self.query, pending = documents(), named = Set(nameResults.map(\.page.url)), recent = RecentPages.shared.urls
        textTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            let search = Task.detached(priority: .userInitiated) {
                QuickOpen.textMatches(query, in: Self.read(pending), excluding: named, recent: recent)
            }
            // A newer keystroke stops this search where it is.
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.showText(found)
        }
    }

    /// Finishes a text search still under way at once (Return was pressed before it was done),
    /// when its results could change what opens: not while a page or heading matched by name is
    /// highlighted, as text matches only ever come after those.
    func finishSearching() {
        guard searchingText, nameResults.isEmpty || selected?.found != nil else { return }
        textTask?.cancel()
        let named = Set(nameResults.map(\.page.url))
        showText(QuickOpen.textMatches(query, in: Self.read(documents()), excluding: named, recent: RecentPages.shared.urls))
    }

    private func showText(_ found: [QuickItem]) {
        let wasEmpty = results.isEmpty
        textResults = found
        searchingText = false
        results = nameResults + textResults
        // Keep the highlighted row where it is, unless it's gone (or there was none).
        if wasEmpty || !results.contains(where: { $0.id == selection }) { selection = results.first?.id }
    }

    /// The pages' text as a reader sees it: open pages' live text, the rest from disk (cached).
    nonisolated private static func read(_ pending: [(page: LinkablePage, live: String?)]) -> [(page: LinkablePage, text: String)] {
        pending.compactMap { p in
            if Task.isCancelled { return nil }
            let text = p.live.map(LibrarySearch.plainText) ?? LibrarySearchCache.shared.plainText(of: p.page.url, modified: p.page.modified)
            return text.map { (p.page, $0) }
        }
    }

    var selected: QuickItem? { results.first { $0.id == selection } ?? results.first }

    func moveSelection(by step: Int) {
        guard !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == selection } ?? -1
        let next = min(max(i + step, 0), results.count - 1)
        selection = results[next].id
    }
}
