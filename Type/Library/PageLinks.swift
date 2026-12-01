import Foundation

/// A link to another page, written the way Obsidian writes them: `[[Page]]`, `[[Page#Heading]]`,
/// `[[#Heading]]`, `[[Page|shown text]]` and `[[Notebook/Page]]`. Ranges are UTF-16 offsets into
/// the text the link was found in.
struct PageLink: Equatable, Hashable, Sendable {
    /// The whole link, brackets included.
    var range: NSRange
    /// The notebook part of `[[Notebook/Page]]` (without the slash), when the link names one.
    var notebook: String?
    var notebookRange: NSRange?
    /// The page's title as written (empty for `[[#Heading]]`).
    var page: String
    var pageRange: NSRange
    var heading: String?
    /// The heading's text, without its `#`.
    var headingRange: NSRange?
    var alias: String?
    var aliasRange: NSRange?

    /// A link to a heading on the page it is written on.
    var isSamePage: Bool { page.isEmpty && notebook == nil }

    /// What a reader sees: the shown text, or the page (and heading).
    var shownText: String {
        if let alias, !alias.trimmingCharacters(in: .whitespaces).isEmpty { return alias }
        if let heading, !heading.isEmpty { return page.isEmpty ? heading : "\(page) › \(heading)" }
        return page
    }

    func offset(by delta: Int) -> PageLink {
        func o(_ r: NSRange) -> NSRange { NSRange(location: r.location + delta, length: r.length) }
        var l = self
        l.range = o(range)
        l.notebookRange = notebookRange.map(o)
        l.pageRange = o(pageRange)
        l.headingRange = headingRange.map(o)
        l.aliasRange = aliasRange.map(o)
        return l
    }
}

/// Finding, reading and rewriting page links. Pure functions, safe off the main thread.
enum PageLinks {
    private static let pattern = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)

    /// Every page link in `text`, skipping code (fenced and inline), comments and escaped brackets.
    static func links(in text: String) -> [PageLink] {
        let ns = text as NSString
        guard ns.range(of: "[[").location != NSNotFound else { return [] }
        let blocks = MarkdownStyler.scanBlocks(ns)
        var found: [PageLink] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            guard line.length > 3 else { return }
            if blocks.code.contains(where: { NSLocationInRange(line.location, $0) }) { return }
            for link in links(inLine: ns.substring(with: line)) {
                let l = link.offset(by: line.location)
                if blocks.comments.contains(where: { NSIntersectionRange($0, l.range).length > 0 }) { continue }
                found.append(l)
            }
        }
        return found
    }

    /// The page links on one line of text (no newlines), with ranges into `line`.
    static func links(inLine line: String) -> [PageLink] {
        let ns = line as NSString
        guard ns.range(of: "[[").location != NSNotFound else { return [] }
        // Escaped brackets and code spans are never links.
        let masked = MarkdownEscapes.masked(line)
        let code = MarkdownEscapes.scan(ns).code
        var links: [PageLink] = []
        for m in pattern.matches(in: masked, range: NSRange(location: 0, length: ns.length)) {
            guard !code.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) else { continue }
            if let link = parse(ns, whole: m.range, inner: m.range(at: 1)) { links.append(link) }
        }
        return links
    }

    /// Splits the inside of `[[…]]` into notebook, page, heading and shown text.
    private static func parse(_ ns: NSString, whole: NSRange, inner: NSRange) -> PageLink? {
        var target = inner
        var alias: String?, aliasRange: NSRange?
        // `|` (or `\|`, as written inside tables) starts the shown text.
        let bar = ns.range(of: "|", options: [], range: inner)
        if bar.location != NSNotFound {
            var cut = bar.location
            if cut > inner.location, ns.character(at: cut - 1) == 92 { cut -= 1 }
            target = NSRange(location: inner.location, length: cut - inner.location)
            let a = NSRange(location: NSMaxRange(bar), length: NSMaxRange(inner) - NSMaxRange(bar))
            aliasRange = a
            alias = MarkdownEscapes.unescaped(ns.substring(with: a))
        }
        var pagePart = target
        var heading: String?, headingRange: NSRange?
        let hash = ns.range(of: "#", options: [], range: target)
        if hash.location != NSNotFound {
            pagePart = NSRange(location: target.location, length: hash.location - target.location)
            let h = NSRange(location: NSMaxRange(hash), length: NSMaxRange(target) - NSMaxRange(hash))
            headingRange = h
            heading = clean(ns.substring(with: h))
        }
        var notebook: String?, notebookRange: NSRange?
        let slash = ns.range(of: "/", options: [], range: pagePart)
        if slash.location != NSNotFound, slash.location > pagePart.location {
            let nb = NSRange(location: pagePart.location, length: slash.location - pagePart.location)
            notebook = clean(ns.substring(with: nb))
            notebookRange = nb
            pagePart = NSRange(location: NSMaxRange(slash), length: NSMaxRange(pagePart) - NSMaxRange(slash))
        }
        let page = clean(ns.substring(with: pagePart))
        // The title itself, without the spaces around it.
        while pagePart.length > 0, ns.character(at: pagePart.location) == 32 { pagePart.location += 1; pagePart.length -= 1 }
        while pagePart.length > 0, ns.character(at: NSMaxRange(pagePart) - 1) == 32 { pagePart.length -= 1 }
        guard !page.isEmpty || !(heading ?? "").isEmpty else { return nil }
        return PageLink(range: whole, notebook: notebook, notebookRange: notebookRange, page: page, pageRange: pagePart,
                        heading: heading, headingRange: headingRange, alias: alias, aliasRange: aliasRange)
    }

    private static func clean(_ s: String) -> String {
        MarkdownEscapes.unescaped(s).trimmingCharacters(in: .whitespaces)
    }

    /// How titles are compared: case, accents and extra spaces never matter.
    static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The Markdown for a link to `title` (with `notebook/` in front when given) and an optional heading.
    static func markdown(title: String, notebook: String? = nil, heading: String? = nil) -> String {
        var target = (notebook.map { $0 + "/" } ?? "") + title
        if let heading, !heading.isEmpty { target += "#" + heading }
        return "[[\(target)]]"
    }

    // MARK: Plain text

    /// `text` with every page link replaced by what a reader sees (for export and search).
    static func replacingWithShownText(_ text: String, transform: (String) -> String = { $0 }) -> String {
        let links = links(in: text)
        guard !links.isEmpty else { return text }
        let out = NSMutableString(string: text)
        for link in links.reversed() { out.replaceCharacters(in: link.range, with: transform(link.shownText)) }
        return out as String
    }

    /// One line, with page links replaced by their shown text, and where those now are (for marking).
    static func shownLine(_ line: String) -> (text: String, links: [NSRange]) {
        let ns = line as NSString
        var out = ""
        var marks: [NSRange] = []
        var last = 0
        for link in links(inLine: line) {
            out += LibrarySearch.plainText(ns.substring(with: NSRange(location: last, length: link.range.location - last)))
            let shown = link.shownText
            marks.append(NSRange(location: (out as NSString).length, length: (shown as NSString).length))
            out += shown
            last = NSMaxRange(link.range)
        }
        out += LibrarySearch.plainText(ns.substring(from: last))
        return (out, marks)
    }

    // MARK: Rewriting

    /// One change to a page's text: `range` (in the original) becomes `replacement`.
    struct Edit: Equatable, Sendable {
        var range: NSRange
        var replacement: String
    }

    /// The edits that point `links` at `newTitle`: only the page part of each link changes;
    /// the notebook, `#Heading`, `|shown text` and everything around stay as they were.
    /// `notebookName` is the page's notebook: a `Notebook/` that isn't it was part of the old title.
    static func retargetEdits(_ links: [PageLink], to newTitle: String, notebookName: String? = nil) -> [Edit] {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return links.filter { !$0.isSamePage }.map { link in
            if let nb = link.notebookRange, let name = link.notebook, let notebookName, key(name) != key(notebookName) {
                return Edit(range: NSRange(location: nb.location, length: NSMaxRange(link.pageRange) - nb.location), replacement: title)
            }
            return Edit(range: link.pageRange, replacement: title)
        }
    }

    /// Applies `edits` (which never overlap) to `text`. An edit that no longer fits the text is skipped.
    static func apply(_ edits: [Edit], to text: String) -> String {
        let out = NSMutableString(string: text)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) where NSMaxRange(e.range) <= out.length {
            out.replaceCharacters(in: e.range, with: e.replacement)
        }
        return out as String
    }
}

// MARK: - Resolving

/// A page that links can point at.
struct LinkablePage: Hashable, Sendable {
    let url: URL
    let notebook: URL
    let title: String
    let modified: Date
    var notebookName: String { notebook.lastPathComponent }
}

/// Finds the page a link points at: titles compared ignoring case, accents and extra spaces; a
/// page in the linking page's own notebook wins, then the other notebooks in their order.
struct PageLinkResolver: Sendable {
    let pages: [LinkablePage]
    private let byTitle: [String: [LinkablePage]]
    private let notebookRank: [URL: Int]

    init(pages: [LinkablePage], notebookOrder: [URL] = []) {
        self.pages = pages
        let rank = Dictionary(notebookOrder.enumerated().map { ($1.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
        notebookRank = rank
        var by: [String: [LinkablePage]] = [:]
        for p in pages { by[PageLinks.key(p.title), default: []].append(p) }
        // Within a title: notebooks in order, then names, so the choice never depends on scan order.
        byTitle = by.mapValues { list in
            list.sorted { a, b in
                let ra = rank[a.notebook.standardizedFileURL] ?? Int.max, rb = rank[b.notebook.standardizedFileURL] ?? Int.max
                if ra != rb { return ra < rb }
                if a.notebookName != b.notebookName { return a.notebookName.localizedStandardCompare(b.notebookName) == .orderedAscending }
                return a.url.path < b.url.path
            }
        }
    }

    /// The page `link` points at, as seen from a page in `notebook`; nil when there's none
    /// (and for links to a heading on the same page).
    func resolve(_ link: PageLink, from notebook: URL?) -> LinkablePage? {
        guard !link.isSamePage else { return nil }
        if let nb = link.notebook {
            // `[[Notebook/Page]]`; a title that itself holds a slash is tried whole too.
            let nbKey = PageLinks.key(nb)
            if let hit = byTitle[PageLinks.key(link.page)]?.first(where: { PageLinks.key($0.notebookName) == nbKey }) { return hit }
            return resolve(title: nb + "/" + link.page, from: notebook)
        }
        return resolve(title: link.page, from: notebook)
    }

    func resolve(title: String, from notebook: URL?) -> LinkablePage? {
        guard let list = byTitle[PageLinks.key(title)], !list.isEmpty else { return nil }
        if let notebook = notebook?.standardizedFileURL, let own = list.first(where: { $0.notebook.standardizedFileURL == notebook }) { return own }
        return list.first
    }

    /// Whether more than one page has this title.
    func isAmbiguous(_ title: String) -> Bool { (byTitle[PageLinks.key(title)]?.count ?? 0) > 1 }

    /// The Markdown that links to `page` from a page in `notebook`: `Notebook/` is added when the
    /// title alone would find another page.
    func markdown(for page: LinkablePage, heading: String? = nil, from notebook: URL?) -> String {
        let needsNotebook = resolve(title: page.title, from: notebook)?.url != page.url
        return PageLinks.markdown(title: page.title, notebook: needsNotebook ? page.notebookName : nil, heading: heading)
    }
}

// MARK: - Backlinks

/// A page that links to the open one: where, and the line around the link.
struct Backlink: Identifiable, Hashable, Sendable {
    let source: LinkablePage
    /// The link in the source page's text.
    let range: NSRange
    /// The line around the link as a reader sees it, and where the link's text is in it.
    let snippet: String
    let marks: [NSRange]
    var id: String { source.url.path + "#\(range.location)" }
}

/// A page's Markdown, for finding links in it.
struct LinkDocument: Sendable {
    let page: LinkablePage
    let text: String
}

extension PageLinks {
    /// Every link in `documents` that points at `target`: the first one of each page, newest pages first.
    static func backlinks(to target: URL, in documents: [LinkDocument], resolver: PageLinkResolver) -> [Backlink] {
        let target = target.standardizedFileURL
        var found: [Backlink] = []
        for doc in documents where doc.page.url.standardizedFileURL != target {
            for link in links(in: doc.text) where resolver.resolve(link, from: doc.page.notebook)?.url.standardizedFileURL == target {
                let (snippet, marks) = self.snippet(around: link, in: doc.text as NSString)
                found.append(Backlink(source: doc.page, range: link.range, snippet: snippet, marks: marks))
                break
            }
        }
        return found.sorted { a, b in
            if a.source.modified != b.source.modified { return a.source.modified > b.source.modified }
            return a.source.title.localizedStandardCompare(b.source.title) == .orderedAscending
        }
    }

    /// Links in `documents` that point at `page` while it is called `oldTitle` (the links a rename would break).
    static func links(to page: LinkablePage, titled oldTitle: String, in documents: [LinkDocument], pages: [LinkablePage], notebookOrder: [URL]) -> [(LinkDocument, [PageLink])] {
        let renamed = LinkablePage(url: page.url, notebook: page.notebook, title: oldTitle, modified: page.modified)
        let resolver = PageLinkResolver(pages: pages.filter { $0.url.standardizedFileURL != page.url.standardizedFileURL } + [renamed], notebookOrder: notebookOrder)
        var result: [(LinkDocument, [PageLink])] = []
        for doc in documents {
            let notebook = doc.page.url.standardizedFileURL == page.url.standardizedFileURL ? page.notebook : doc.page.notebook
            let hits = links(in: doc.text).filter { !$0.isSamePage && resolver.resolve($0, from: notebook)?.url.standardizedFileURL == page.url.standardizedFileURL }
            if !hits.isEmpty { result.append((doc, hits)) }
        }
        return result
    }

    /// The line holding `link`, trimmed to about `width` characters (two lines of the outline card) around it, with the link's text marked.
    static func snippet(around link: PageLink, in text: NSString, width: Int = 72) -> (String, [NSRange]) {
        let lineRange = text.lineRange(for: link.range)
        var line = text.substring(with: lineRange).trimmingCharacters(in: .newlines)
        // Heading and list markers are not part of what the line says.
        for rx in [MDPattern.heading, MDPattern.quote, MDPattern.list] {
            if let m = rx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) { line = (line as NSString).substring(from: m.range.length) }
        }
        let local = links(inLine: line).firstIndex { $0.page == link.page && $0.heading == link.heading && $0.alias == link.alias } ?? 0
        var (shown, marks) = shownLine(line)
        let lead = shown.prefix { $0.isWhitespace }.utf16.count
        shown = shown.trimmingCharacters(in: .whitespaces)
        marks = marks.map { NSRange(location: $0.location - lead, length: $0.length) }
        let ns = shown as NSString
        guard ns.length > width, local < marks.count else { return (shown, marks.filter { NSMaxRange($0) <= ns.length }) }
        let focus = marks[local]
        let start = max(0, min(focus.location - 30, ns.length - width))
        let length = min(width, ns.length - start)
        var cut = ns.substring(with: NSRange(location: start, length: length))
        var shift = -start
        if start > 0 { cut = "…" + cut; shift += 1 }
        if start + length < ns.length { cut += "…" }
        let kept = marks.map { NSRange(location: $0.location + shift, length: $0.length) }
            .filter { $0.location >= 0 && NSMaxRange($0) <= (cut as NSString).length }
        return (cut, kept)
    }
}
