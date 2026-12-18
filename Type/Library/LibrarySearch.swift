import Foundation
import SwiftUI

/// One page that matched a library search.
struct SearchHit: Identifiable, Hashable {
    let url: URL
    let notebook: URL
    let title: String
    /// A line of the page around a match, as a reader sees it (Markdown syntax removed).
    let snippet: String
    /// Where the query's words fall in `title` and `snippet` (UTF-16 ranges).
    let titleMatches: [NSRange]
    let snippetMatches: [NSRange]
    /// Whether every word of the query is in the title.
    let inTitle: Bool
    /// How often the query's words occur in the page.
    let count: Int
    let modified: Date
    var id: URL { url }
}

/// Searching every page of the library by title and text. Pure functions, so they can run off the main thread.
enum LibrarySearch {
    /// A page to search: its title and the text a reader sees.
    struct Document: Sendable {
        let url: URL
        let notebook: URL
        let title: String
        let text: String
        let modified: Date
    }

    /// The words of a query. A "quoted phrase" is kept together; case and accents never matter.
    static func terms(_ query: String) -> [String] {
        var terms: [String] = []
        var current = ""
        var quoted = false
        for ch in query {
            if ch == "\"" || ch == "“" || ch == "”" {
                if !current.isEmpty { terms.append(current) }
                current = ""
                quoted.toggle()
            } else if ch.isWhitespace && !quoted {
                if !current.isEmpty { terms.append(current) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { terms.append(current) }
        let cleaned = terms.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // The same word twice adds nothing.
        var seen = Set<String>()
        return cleaned.filter { seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted }
    }

    /// Every place `term` occurs in `text`, ignoring case and accents.
    static func ranges(of term: String, in text: NSString) -> [NSRange] {
        guard !term.isEmpty, text.length > 0 else { return [] }
        var found: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: search)
            guard r.location != NSNotFound, r.length > 0 else { break }
            found.append(r)
            let next = NSMaxRange(r)
            search = NSRange(location: next, length: text.length - next)
        }
        return found
    }

    /// The pages containing every word of `query` (in the title or the text), grouped by notebook in
    /// `notebookOrder`. Within a notebook, pages whose title has the words come first, then the newest.
    static func search(_ query: String, in documents: [Document], notebookOrder: [URL]) -> [SearchHit] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        let rank = Dictionary(notebookOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var hits: [SearchHit] = []
        for doc in documents {
            let text = doc.text as NSString
            let title = doc.title as NSString
            var count = 0
            var titleMatches: [NSRange] = []
            var all = true
            for term in terms {
                let inText = ranges(of: term, in: text)
                let inTitle = ranges(of: term, in: title)
                if inText.isEmpty && inTitle.isEmpty { all = false; break }
                count += inText.count
                titleMatches += inTitle
            }
            guard all else { continue }
            let inTitle = terms.allSatisfy { !ranges(of: $0, in: title).isEmpty }
            let (snippet, snippetMatches) = self.snippet(for: terms, in: text, title: doc.title)
            hits.append(SearchHit(url: doc.url, notebook: doc.notebook, title: doc.title, snippet: snippet,
                                  titleMatches: titleMatches.sorted { $0.location < $1.location },
                                  snippetMatches: snippetMatches, inTitle: inTitle, count: count, modified: doc.modified))
        }
        return hits.sorted { a, b in
            let ra = rank[a.notebook] ?? Int.max, rb = rank[b.notebook] ?? Int.max
            if ra != rb { return ra < rb }
            if a.inTitle != b.inTitle { return a.inTitle }
            if a.modified != b.modified { return a.modified > b.modified }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// One line of text around the first match that isn't just the page's title, trimmed to about
    /// `width` characters, with the matches in it.
    static func snippet(for terms: [String], in text: NSString, title: String, width: Int = 110) -> (String, [NSRange]) {
        let matches = terms.flatMap { ranges(of: $0, in: text) }.sorted { $0.location < $1.location }
        // The title line repeats what the row already shows: prefer a match in the body.
        let firstLine = text.lineRange(for: NSRange(location: 0, length: 0))
        let titleLine = text.substring(with: firstLine).trimmingCharacters(in: .whitespacesAndNewlines) == title.trimmingCharacters(in: .whitespaces)
        let match = matches.first { !titleLine || $0.location >= NSMaxRange(firstLine) }
        var line: NSRange
        if let match {
            line = text.lineRange(for: match)
        } else {
            // A title-only match: show the start of the body.
            let bodyStart = titleLine ? NSMaxRange(firstLine) : 0
            line = NSRange(location: bodyStart, length: 0)
            var i = bodyStart
            while i < text.length {
                let l = text.lineRange(for: NSRange(location: i, length: 0))
                if !text.substring(with: l).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { line = l; break }
                i = NSMaxRange(l)
            }
        }
        var raw = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        var lead = false, trail = false
        if raw.length > width, let match {
            let local = match.location - line.location - (text.substring(with: line) as NSString).range(of: raw as String).location
            var start = max(0, min(local - 30, raw.length - width))
            // Start on a word.
            if start > 0 {
                let space = raw.range(of: " ", options: [], range: NSRange(location: start, length: min(20, raw.length - start)))
                if space.location != NSNotFound { start = space.location + 1 }
                lead = true
            }
            let length = min(width, raw.length - start)
            trail = start + length < raw.length
            raw = raw.substring(with: NSRange(location: start, length: length)) as NSString
        } else if raw.length > width {
            raw = raw.substring(to: width) as NSString
            trail = true
        }
        let snippet = (lead ? "…" : "") + (raw as String).trimmingCharacters(in: .whitespaces) + (trail ? "…" : "")
        let ns = snippet as NSString
        let found = terms.flatMap { ranges(of: $0, in: ns) }.sorted { $0.location < $1.location }
        return (snippet, found)
    }

    // MARK: Plain text

    private static let rules: [(NSRegularExpression, String)] = {
        func rx(_ pattern: String, _ options: NSRegularExpression.Options = [.anchorsMatchLines]) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: options)
        }
        return [
            (rx(#"<!--\s?|\s?-->"#), ""),                                      // comment markers (their text stays)
            (rx(#"^\s{0,3}(```|~~~).*$"#), ""),                               // code fences
            (rx(#"^\s{0,3}([-*_]\s*){3,}$"#), ""),                            // dividers
            (rx(#"^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$"#), ""),  // table rules
            (rx(#"^\s{0,3}#{1,6}\s+"#), ""),                                  // heading markers
            (rx(#"^(\s*>\s?)+"#), ""),                                         // quote markers
            (rx(#"^\s*([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#), ""),              // list and task markers
            (rx(#"!\[([^\]]*)\]\([^)]*\)"#), "$1"),                           // images: their description
            (rx(#"\[([^\]]+)\]\([^)]*\)"#), "$1"),                            // links: their text
            (rx(#"<(https?://[^>]+)>"#), "$1"),                               // autolinks
            (rx(#"(\*\*|__|~~|==)(?=\S)(.+?)(?<=\S)\1"#), "$2"),              // bold, strike, highlight
            (rx(#"(?<![\\\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#), "$1"),      // *italic*
            (rx(#"(?<![\\\w])_(?=\S)(.+?)(?<=\S)_(?!\w)"#), "$1"),            // _italic_
            (rx(#"`([^`]+)`"#), "$1"),                                         // inline code
            (rx(#"\\([\\`*_{}\[\]()#+\-.!|~=<>])"#), "$1"),                   // escapes
            (rx(#"[ \t]*\|[ \t]*"#), "  "),                                    // table cells (rows stay on their lines)
        ]
    }()

    /// Markdown as a reader sees it: no heading, list or quote markers, no emphasis, link targets or escapes.
    static func plainText(_ markdown: String) -> String {
        var text = markdown
        for (rule, template) in rules {
            text = rule.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
        }
        return text
    }
}

/// Plain text of pages read from disk, kept until the file changes. Shared by every window.
final class LibrarySearchCache: @unchecked Sendable {
    static let shared = LibrarySearchCache()
    private let lock = NSLock()
    private var entries: [URL: (modified: Date, text: String)] = [:]

    /// The page's plain text, read (never written) from disk when it changed since last time.
    func plainText(of url: URL, modified: Date) -> String? {
        lock.lock()
        if let entry = entries[url], entry.modified == modified { lock.unlock(); return entry.text }
        lock.unlock()
        let result: String? = autoreleasepool {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let markdown = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return LibrarySearch.plainText(markdown)
        }
        guard let text = result else { return nil }
        lock.lock()
        entries[url] = (modified, text)
        lock.unlock()
        return text
    }
}

/// A window's library search: the query typed in the sidebar and the pages that match it.
@MainActor
final class LibrarySearchModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    @Published private(set) var results: [SearchHit] = []
    /// The result the arrow keys are on (opened by Return).
    @Published var selection: URL?
    @Published private(set) var isSearching = false
    /// The query the results are for.
    @Published private(set) var resultsQuery = ""

    var isActive: Bool { !LibrarySearch.terms(query).isEmpty }

    private let library: LibraryStore
    private var task: Task<Void, Never>?

    init(library: LibraryStore) {
        self.library = library
    }

    /// Runs the search again (the library changed).
    func refresh() { if isActive { schedule(delay: .zero) } }

    func clear() {
        query = ""
    }

    /// Moves the arrow-key selection through the results.
    func moveSelection(by step: Int) {
        guard !results.isEmpty else { return }
        let i = selection.flatMap { s in results.firstIndex { $0.url == s } }
        let next = i.map { min(max($0 + step, 0), results.count - 1) } ?? (step > 0 ? 0 : results.count - 1)
        selection = results[next].url
    }

    private func schedule(delay: Duration = .milliseconds(120)) {
        task?.cancel()
        let query = self.query
        guard isActive else {
            results = []
            resultsQuery = ""
            selection = nil
            isSearching = false
            return
        }
        isSearching = true
        // Gather on the main actor: the listing, and the text of pages open in an editor (it may not be saved yet).
        let notebooks = AppSettings.shared.ordered(library.notebooks).map(\.url)
        var pending: [(url: URL, notebook: URL, title: String, modified: Date, live: String?)] = []
        for notebook in notebooks {
            for page in library.pages[notebook.standardizedFileURL] ?? [] {
                let model = library.openModel(for: page.url)
                pending.append((page.url, notebook, model?.title ?? page.title, page.modified, model?.text))
            }
        }
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let hits = await Task.detached(priority: .userInitiated) { () -> [SearchHit] in
                let docs = pending.compactMap { p -> LibrarySearch.Document? in
                    let text = p.live.map(LibrarySearch.plainText) ?? LibrarySearchCache.shared.plainText(of: p.url, modified: p.modified)
                    return text.map { LibrarySearch.Document(url: p.url, notebook: p.notebook, title: p.title, text: $0, modified: p.modified) }
                }
                return LibrarySearch.search(query, in: docs, notebookOrder: notebooks)
            }.value
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.results = hits
            self.resultsQuery = query
            if let s = self.selection, hits.contains(where: { $0.url == s }) {} else { self.selection = hits.first?.url }
            self.isSearching = false
        }
    }
}
