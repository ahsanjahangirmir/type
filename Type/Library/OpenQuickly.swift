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

    var id: String { page.url.path + (heading.map { "#\(location)|\($0)" } ?? "") }
    var text: String { heading ?? page.title }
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
        for page in candidates {
            guard let m = FuzzyMatch.match(query, in: page.title) else { continue }
            var score = m.score
            if let r = recency[page.url.standardizedFileURL] { score += max(0, 8 - Double(r) * 0.8) }
            items.append(QuickItem(page: page, matches: m.ranges, score: score))
        }
        return Array(items.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.page.modified != b.page.modified { return a.page.modified > b.page.modified }
            return a.page.title.localizedStandardCompare(b.page.title) == .orderedAscending
        }.prefix(limit))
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
    @Published private(set) var results: [QuickItem] = []
    @Published var selection: String?
    /// Bumped to put the cursor back in the field.
    @Published var focusRequest = 0

    /// Supplies what the results are made from (set by the window).
    var source: () -> (pages: [LinkablePage], current: LinkablePage?, outline: [OutlineItem]) = { ([], nil, []) }

    func open() {
        query = ""
        refresh()
        withAnimation(Motion.animation(.snappy(duration: 0.18))) { isOpen = true }
        focusRequest += 1
    }

    func close() {
        guard isOpen else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.16))) { isOpen = false }
    }

    func refresh() {
        let (pages, current, outline) = source()
        results = QuickOpen.results(query, pages: pages, recent: RecentPages.shared.urls, current: current, currentOutline: outline) {
            PageDirectory.shared.headings(of: $0.url)
        }
        // A new query starts at the best match.
        selection = results.first?.id
    }

    var selected: QuickItem? { results.first { $0.id == selection } ?? results.first }

    func moveSelection(by step: Int) {
        guard !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == selection } ?? -1
        let next = min(max(i + step, 0), results.count - 1)
        selection = results[next].id
    }
}
