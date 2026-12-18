import Combine
import Foundation

extension Notification.Name {
    /// The library's page titles changed (a page was added, removed or renamed): links may now
    /// find a different page, or none.
    static let pageTitlesChanged = Notification.Name("TypePageTitlesChanged")
}

/// Every page that links can point at, and their text, for the whole app. Rebuilt when the
/// library's listing changes; open pages count with their live title.
@MainActor
final class PageDirectory {
    static let shared = PageDirectory(library: .shared)

    let library: LibraryStore
    private(set) var pages: [LinkablePage] = []
    private(set) var resolver = PageLinkResolver(pages: [])
    private var titleKeys: [URL: String] = [:]
    private var listing: AnyCancellable?

    init(library: LibraryStore) {
        self.library = library
        rebuild()
        listing = library.$pages.dropFirst().sink { [weak self] _ in
            // `pages` is published before it's stored: read it on the next turn.
            DispatchQueue.main.async { self?.rebuild() }
        }
    }

    /// The notebooks in the order the sidebar shows them.
    var notebookOrder: [URL] { AppSettings.shared.ordered(library.notebooks).map(\.url) }

    private var built: (version: Int, order: [URL], titles: [URL: String])?

    /// Reads the listing again. Posts `pageTitlesChanged` when a title came or went.
    func rebuild() {
        let order = notebookOrder
        let titles = library.openModelsByURL.mapValues(\.title)
        if let built, built.version == library.pagesVersion, built.order == order, built.titles == titles { return }
        built = (library.pagesVersion, order, titles)
        var list: [LinkablePage] = []
        for notebook in order {
            for page in library.pages[notebook] ?? [] {
                let title = titles[page.url] ?? page.title
                list.append(LinkablePage(url: page.url, notebook: notebook, title: title, modified: page.modified))
            }
        }
        pages = list
        resolver = PageLinkResolver(pages: list, notebookOrder: order)
        let keys = Dictionary(list.map { ($0.url, PageLinks.key($0.title)) }, uniquingKeysWith: { a, _ in a })
        if keys != titleKeys {
            titleKeys = keys
            NotificationCenter.default.post(name: .pageTitlesChanged, object: self)
        }
    }

    /// An open page's title may have changed as it was edited.
    func titleMayHaveChanged(_ url: URL) {
        guard let model = library.openModel(for: url) else { return }
        if titleKeys[url.standardizedFileURL] != PageLinks.key(model.title) { rebuild() }
    }

    func page(for url: URL) -> LinkablePage? {
        let url = url.standardizedFileURL
        return pages.first { $0.url == url }
    }

    /// The page's Markdown: the editor's text when it is open (it may not be saved yet), else the file's.
    func text(of url: URL) -> String? {
        if let model = library.openModel(for: url) { return model.text }
        let modified = PageModel.modificationDate(url) ?? .distantPast
        return PageTextCache.shared.text(of: url, modified: modified)
    }

    /// What reading every page needs, gathered on the main actor: open pages' live text, the rest read later.
    func pendingDocuments() -> [(page: LinkablePage, live: String?)] {
        let open = library.openModelsByURL
        return pages.map { ($0, open[$0.url]?.text) }
    }

    /// Reads the pages gathered by `pendingDocuments` (off the main actor).
    nonisolated static func read(_ pending: [(page: LinkablePage, live: String?)]) -> [LinkDocument] {
        pending.compactMap { p in
            let text = p.live ?? PageTextCache.shared.text(of: p.page.url, modified: p.page.modified)
            return text.map { LinkDocument(page: p.page, text: $0) }
        }
    }

    /// The headings of a page (for `page#heading` and link suggestions).
    func headings(of url: URL) -> [OutlineItem] {
        guard let text = text(of: url) else { return [] }
        return DocumentAnalysis.analyze(text).1
    }
}

/// Pages' Markdown read from disk, kept until the file changes. Only ever reads.
final class PageTextCache: @unchecked Sendable {
    static let shared = PageTextCache()
    private let lock = NSLock()
    private var entries: [URL: (modified: Date, text: String)] = [:]

    func text(of url: URL, modified: Date) -> String? {
        lock.lock()
        if let entry = entries[url], entry.modified == modified { lock.unlock(); return entry.text }
        lock.unlock()
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        lock.lock()
        entries[url] = (modified, text)
        lock.unlock()
        return text
    }
}
