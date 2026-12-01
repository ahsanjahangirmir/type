import AppKit
import SwiftUI

/// The `[[` suggestions: where the link starts, what's typed after it, and the rows.
struct LinkSuggestState: Equatable {
    /// Location of the link's `[[`.
    var anchor: Int
    var query = ""
    /// The caret's rect in editor (top-left origin) coordinates.
    var rect: CGRect = .zero
    var items: [QuickItem] = []
    var selection = 0
}

/// The card shown while the pointer rests on a page link.
struct LinkPreviewState: Equatable {
    var link: PageLink
    var page: LinkablePage?
    /// The page's first few lines as a reader sees them.
    var excerpt: String
    /// The heading the link points at, when it has one.
    var heading: String?
    var rect: CGRect
}

/// The confirmation offered when a link points at a page that doesn't exist yet.
struct CreatePagePrompt: Equatable {
    var title: String
    var notebook: URL
    var rect: CGRect
}

/// "Update 3 links in 2 pages to “New title”?", after a linked page was renamed.
struct RenamePrompt: Equatable, Identifiable {
    struct Change: Equatable, Identifiable {
        let page: LinkablePage
        let count: Int
        var id: URL { page.url }
    }
    let id = UUID()
    /// The renamed page's model, so the prompt still finds it after its file is renamed too.
    let model: ObjectIdentifier
    let pageURL: URL
    let oldTitle: String
    let newTitle: String
    let changes: [Change]
    var linkCount: Int { changes.reduce(0) { $0 + $1.count } }
}

/// One editor's page links: suggestions while typing `[[`, the hover preview, following links,
/// backlinks shown in the outline card, and the rename prompt. Owned by its `EditorController`.
@MainActor
final class EditorNavigation: ObservableObject, PageLinkHandling {
    @Published var suggest: LinkSuggestState?
    @Published var preview: LinkPreviewState?
    @Published var createPrompt: CreatePagePrompt?
    @Published var renamePrompt: RenamePrompt?
    @Published var backlinks: [Backlink] = []

    /// The window this editor is in (nil for standalone documents).
    weak var window: WindowNavigation?
    unowned let controller: EditorController

    private weak var textView: TypeTextView?
    private var observers: [NSObjectProtocol] = []
    private var hoverTask: Task<Void, Never>?
    private var hovered: PageLink?
    private var titleTask: Task<Void, Never>?

    init(controller: EditorController) {
        self.controller = controller
        observers.append(NotificationCenter.default.addObserver(forName: .pageTitlesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.titlesChanged() }
        })
    }

    /// Wires the text view: its typing and clicks come here, and the styler asks whether links find their page.
    func attach(_ tv: TypeTextView, styler: MarkdownStyler) {
        textView = tv
        tv.pageLinks = self
        styler.pageLinkExists = { [weak tv] link in
            MainActor.assumeIsolated {
                PageDirectory.shared.resolver.resolve(link, from: tv?.documentBaseURL) != nil
            }
        }
        for o in observers.dropFirst() { NotificationCenter.default.removeObserver(o) }
        observers = Array(observers.prefix(1))
        observers.append(NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: tv, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: tv, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: tv.enclosingScrollView?.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        })
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    /// The notebook the page is in (links prefer pages there).
    var notebook: URL? { controller.fileURL?.deletingLastPathComponent().standardizedFileURL }
    var currentPage: LinkablePage? { controller.fileURL.flatMap { PageDirectory.shared.page(for: $0) } }

    // MARK: Text changes

    private func textChanged() {
        dismissHover()
        createPrompt = nil
        updateSuggestions()
        // The page's title may be what other links point at.
        titleTask?.cancel()
        titleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let url = self?.controller.fileURL else { return }
            PageDirectory.shared.titleMayHaveChanged(url)
        }
    }

    private func selectionChanged() {
        guard let s = suggest, let tv = textView else { return }
        let caret = tv.selectedRange().location
        if caret < s.anchor + 2 || caret > closeLocation(from: s.anchor, in: tv) { closeSuggestions() }
    }

    private func scrolled() {
        dismissHover()
        if createPrompt != nil { withAnimation(Motion.animation(.easeOut(duration: 0.12))) { createPrompt = nil } }
    }

    /// Links may find (or lose) their page: restyle the page if it has any.
    private func titlesChanged() {
        guard let tv = textView, (tv.string as NSString).range(of: "[[").location != NSNotFound else { return }
        tv.restyleAll?()
    }

    // MARK: Suggestions

    func pageLinkStarted(at anchor: Int) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        controller.hideFormatBar()
        controller.cancelSlash()
        dismissHover()
        var state = LinkSuggestState(anchor: anchor)
        state.rect = controller.rectInEditor(tv.caretRect(at: anchor), tv: tv, scroll: scroll)
        state.items = items(for: "")
        withAnimation(Motion.animation(.snappy(duration: 0.2))) { suggest = state }
    }

    /// Where the `]]` closing the link at `anchor` starts (the end of the line when there's none).
    private func closeLocation(from anchor: Int, in tv: TypeTextView) -> Int {
        let ns = tv.string as NSString
        let line = tv.contentLineRange(at: anchor)
        guard anchor + 2 <= NSMaxRange(line) else { return anchor }
        let close = ns.range(of: "]]", options: [], range: NSRange(location: anchor + 2, length: NSMaxRange(line) - anchor - 2))
        return close.location == NSNotFound ? NSMaxRange(line) : close.location
    }

    func updateSuggestions() {
        guard var s = suggest, let tv = textView else { return }
        let ns = tv.string as NSString
        let caret = tv.selectedRange().location
        guard s.anchor + 2 <= ns.length, ns.substring(with: NSRange(location: s.anchor, length: 2)) == "[[",
              caret >= s.anchor + 2, caret <= closeLocation(from: s.anchor, in: tv) else { closeSuggestions(); return }
        let typed = MarkdownEscapes.unescaped(ns.substring(with: NSRange(location: s.anchor + 2, length: caret - s.anchor - 2)))
        // `|` starts the shown text: the target is chosen.
        if typed.contains("|") || typed.count > 80 { closeSuggestions(); return }
        if typed != s.query {
            s.query = typed
            s.items = items(for: typed)
            s.selection = 0
        }
        suggest = s
    }

    /// Pages matching `query` (with the same matcher as Open Quickly); after `#`, that page's headings.
    func items(for query: String) -> [QuickItem] {
        let directory = PageDirectory.shared
        switch QuickOpen.Query(query) {
        case .pages(let q):
            return Array(QuickOpen.pages(q, in: directory.pages, recent: RecentPages.shared.urls, excluding: controller.fileURL).prefix(30))
        case .currentHeadings(let h):
            let page = currentPage ?? LinkablePage(url: controller.fileURL ?? URL(fileURLWithPath: "/"), notebook: notebook ?? URL(fileURLWithPath: "/"),
                                                   title: controller.title, modified: .now)
            return QuickOpen.headings(h, of: page, outline: controller.outline)
        case .headings(let p, let h):
            guard let page = directory.resolver.resolve(title: p, from: notebook) ?? QuickOpen.pages(p, in: directory.pages, recent: RecentPages.shared.urls).first?.page else { return [] }
            let outline = page.url == controller.fileURL?.standardizedFileURL ? controller.outline : directory.headings(of: page.url)
            return QuickOpen.headings(h, of: page, outline: outline)
        }
    }

    func closeSuggestions() {
        if suggest != nil { withAnimation(Motion.animation(.snappy(duration: 0.15))) { suggest = nil } }
    }

    func handlePageLinkKey(_ selector: Selector) -> Bool {
        if preview != nil { dismissHover() }
        guard var s = suggest else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if !s.items.isEmpty { s.selection = (s.selection + 1) % s.items.count }
            suggest = s
            return true
        case #selector(NSResponder.moveUp(_:)):
            if !s.items.isEmpty { s.selection = (s.selection - 1 + s.items.count) % s.items.count }
            suggest = s
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if s.items.isEmpty {
                // No page by that name: keep the link as typed and step past it.
                closeSuggestions()
                if let tv = textView { tv.setSelectedRange(NSRange(location: min((tv.string as NSString).length, closeLocation(from: s.anchor, in: tv) + 2), length: 0)) }
            } else {
                choose(s.items[min(s.selection, s.items.count - 1)])
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeSuggestions()
            return true
        default:
            return false
        }
    }

    /// Writes the link for `item` over what was typed, and puts the caret after it.
    func choose(_ item: QuickItem) {
        guard let s = suggest, let tv = textView else { return }
        let ns = tv.string as NSString
        let close = closeLocation(from: s.anchor, in: tv)
        let hasClose = close + 2 <= ns.length && ns.substring(with: NSRange(location: close, length: 2)) == "]]"
        let range = NSRange(location: s.anchor, length: close + (hasClose ? 2 : 0) - s.anchor)
        let markdown: String
        if let heading = item.heading, item.page.url.standardizedFileURL == controller.fileURL?.standardizedFileURL {
            markdown = PageLinks.markdown(title: "", heading: heading)
        } else {
            markdown = PageDirectory.shared.resolver.markdown(for: item.page, heading: item.heading, from: notebook)
        }
        suggest = nil
        tv.replace(range, with: markdown, caret: s.anchor + (markdown as NSString).length)
    }

    // MARK: Following links

    func followPageLink(_ link: PageLink, newWindow: Bool) {
        dismissHover()
        if link.isSamePage {
            if let heading = link.heading { revealHeading(heading) }
            return
        }
        if let page = PageDirectory.shared.resolver.resolve(link, from: notebook) {
            let target = WindowNavigation.Target(url: page.url, reveal: link.heading.map { .heading($0) })
            if newWindow { WindowNavigation.openInNewWindow(target) }
            else if let window { window.open(target) }
            else { WindowNavigation.openInNewWindow(target) }
            return
        }
        offerToCreate(link)
    }

    /// Scrolls to the heading titled `heading` on this page and briefly highlights it.
    @discardableResult
    func revealHeading(_ heading: String) -> Bool {
        let key = PageLinks.key(heading)
        let outline = controller.textView.map { DocumentAnalysis.analyze($0.string).1 } ?? controller.outline
        guard let item = outline.first(where: { PageLinks.key($0.title) == key }) ?? outline.first(where: { PageLinks.key($0.title).hasPrefix(key) }) else {
            NSSound.beep()
            return false
        }
        controller.reveal(item)
        return true
    }

    private func offerToCreate(_ link: PageLink) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        guard let notebook = window?.state?.notebook ?? notebook, window != nil else { NSSound.beep(); return }
        let rect = controller.rectInEditor(tv.pageLinkRect(link.range), tv: tv, scroll: scroll)
        withAnimation(Motion.animation(.snappy(duration: 0.18))) {
            createPrompt = CreatePagePrompt(title: link.page, notebook: notebook, rect: rect)
        }
    }

    /// Creates the page the prompt offered, then opens it.
    func confirmCreate() {
        guard let prompt = createPrompt else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.15))) { createPrompt = nil }
        window?.createPage(titled: prompt.title, in: prompt.notebook)
    }

    func cancelCreate() {
        withAnimation(Motion.animation(.snappy(duration: 0.15))) { createPrompt = nil }
        if let tv = textView { tv.window?.makeFirstResponder(tv) }
    }

    // MARK: Hover preview

    func hoverPageLink(_ link: PageLink?) {
        guard link?.range != hovered?.range || link?.page != hovered?.page else { return }
        hovered = link
        hoverTask?.cancel()
        guard let link, suggest == nil else {
            if preview != nil {
                // A short grace period, so passing over the gap between link and card doesn't close it.
                hoverTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled else { return }
                    self?.dismissHover()
                }
            }
            return
        }
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(preview == nil ? 500 : 120))
            guard !Task.isCancelled else { return }
            self?.showPreview(for: link)
        }
    }

    /// The pointer is over the card itself: keep it.
    func keepPreview() { hoverTask?.cancel() }

    func showPreview(for link: PageLink) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        let rect = controller.rectInEditor(tv.pageLinkRect(link.range), tv: tv, scroll: scroll)
        var page: LinkablePage?
        var excerpt = ""
        if link.isSamePage {
            page = currentPage
            excerpt = Self.excerpt(of: tv.string, below: link.heading)
        } else if let found = PageDirectory.shared.resolver.resolve(link, from: notebook) {
            page = found
            excerpt = Self.excerpt(of: PageDirectory.shared.text(of: found.url) ?? "", below: link.heading)
        }
        withAnimation(Motion.animation(.easeOut(duration: 0.16))) {
            preview = LinkPreviewState(link: link, page: page, excerpt: excerpt, heading: link.heading, rect: rect)
        }
    }

    func dismissHover() {
        hoverTask?.cancel()
        hovered = nil
        if preview != nil { withAnimation(Motion.animation(.easeOut(duration: 0.14))) { preview = nil } }
    }

    /// The first few lines a reader would see: after the title, or after `heading` when given.
    static func excerpt(of markdown: String, below heading: String? = nil, lines: Int = 4) -> String {
        let ns = markdown as NSString
        var start = 0
        let outline = DocumentAnalysis.analyze(markdown).1
        if let heading, let item = outline.first(where: { PageLinks.key($0.title) == PageLinks.key(heading) }) {
            start = NSMaxRange(ns.lineRange(for: NSRange(location: item.location, length: 0)))
        } else if let first = outline.first, ns.substring(to: first.location).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            start = NSMaxRange(ns.lineRange(for: NSRange(location: first.location, length: 0)))
        } else {
            start = LibraryStore.frontMatterLength(in: ns)
        }
        var out: [String] = []
        let blocks = MarkdownStyler.scanBlocks(ns)
        ns.enumerateSubstrings(in: NSRange(location: start, length: ns.length - start), options: .byLines) { line, range, _, stop in
            guard let line else { return }
            if blocks.code.contains(where: { NSLocationInRange(range.location, $0) }) { return }
            let shown = PageLinks.shownLine(line).text.trimmingCharacters(in: .whitespaces)
            let whole = NSRange(location: 0, length: (line as NSString).length)
            // Rules and headings are not sentences: they'd read as stray words in the card.
            if !shown.isEmpty, MDPattern.rule.firstMatch(in: line, range: whole) == nil, MDPattern.heading.firstMatch(in: line, range: whole) == nil {
                out.append(shown)
            }
            if out.count >= lines { stop.pointee = true }
        }
        return MarkdownEscapes.unescaped(out.joined(separator: "\n"))
    }

    // MARK: Within-page jumps

    /// Called before the editor jumps to `location`: a jump that leaves the screen is a place
    /// to come back to (⌘[).
    func willReveal(_ location: Int) {
        guard let window, let tv = textView, let clip = tv.enclosingScrollView?.contentView else { return }
        let target = tv.caretRect(at: min(location, (tv.string as NSString).length))
        let visible = clip.bounds
        let far = target.minY < visible.minY - 4 || target.maxY > visible.maxY + 4 || abs(target.midY - tv.caretRect(at: tv.selectedRange().location).midY) > visible.height * 0.75
        if far { window.recordJump() }
    }
}

#if DEBUG
extension EditorNavigation {
    /// Debug builds only: launch arguments that show a page-link state for screenshots, with no input
    /// (`-TypeLinkSuggest Gar` opens suggestions in the first `[[Gar]]`, `-TypeLinkPreview Title` the
    /// hover card for a link to Title, `-TypeLinkCreate Title` the create prompt, `-TypeRenameFrom "Old"`
    /// the rename prompt as if the open page had been called Old).
    func applyDebugPreview() {
        let defaults = UserDefaults.standard
        guard let tv = textView else { return }
        let links = PageLinks.links(in: tv.string)
        if let q = defaults.string(forKey: "TypeLinkSuggest"), let link = links.first(where: { $0.page == q }) {
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: NSMaxRange(link.range) - 2, length: 0))
            pageLinkStarted(at: link.range.location)
            updateSuggestions()
        }
        if let t = defaults.string(forKey: "TypeLinkPreview"), let link = links.first(where: { $0.page == t }) {
            showPreview(for: link)
        }
        if let t = defaults.string(forKey: "TypeLinkCreate"), let link = links.first(where: { $0.page == t }) {
            followPageLink(link, newWindow: false)
        }
        if let old = defaults.string(forKey: "TypeRenameFrom"), let url = controller.fileURL {
            window?.offerLinkUpdate(for: LibraryStore.shared.page(for: url), from: old)
        }
        if let q = defaults.string(forKey: "TypeQuickly") {
            window?.quick.open()
            window?.quick.query = q
        }
    }
}
#endif
