import Combine
import SwiftUI

/// Getting around one library window: Back and Forward (⌘[ / ⌘]), Open Quickly (⇧⌘O), following
/// page links, backlinks for the open page, and offering to update links after a rename.
@MainActor
final class WindowNavigation: ObservableObject {
    /// Where to go: a page, and optionally a place in it.
    struct Target: Equatable {
        enum Reveal: Equatable {
            case heading(String)
            case range(NSRange)
            /// The first place `phrase` (else any of `terms`) appears in the page's text, below its title.
            case text(phrase: String, terms: [String])
        }
        var url: URL
        var reveal: Reveal?
    }

    @Published private(set) var history = NavigationHistory()
    let quick = OpenQuicklyModel()
    weak var state: LibraryWindowState?

    private var library: LibraryStore { .shared }
    private var directory: PageDirectory { .shared }
    /// Set while Back or Forward changes the page (so the change isn't recorded as a new visit).
    private var restoring = false
    private var pendingReveal: Target.Reveal?
    private var pendingTransition: (forward: Bool, overlay: NSView)?
    private var lastPageChange: TimeInterval = 0
    /// The shown page's title when it was opened, to notice a rename when it's left.
    private var titleAtOpen: [ObjectIdentifier: (model: PageModel, title: String)] = [:]
    private var backlinksTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    /// Every library window, to find a page open in another window's editor.
    private static let all = NSHashTable<WindowNavigation>.weakObjects()
    /// Opens a new library window (set from the window's SwiftUI environment).
    static var openWindow: (() -> Void)?
    /// What the next new library window opens.
    static var pendingNewWindow: Target?

    init() {
        Self.all.add(self)
        quick.source = { [weak self] in
            guard let self else { return ([], nil, []) }
            let current = self.state?.page.flatMap { self.directory.page(for: $0) }
            return (self.directory.pages, current, self.editor?.outline ?? [])
        }
        quick.documents = { [weak self] in self?.directory.pendingDocuments() ?? [] }
        library.$pages.dropFirst().debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refreshBacklinks() } }
            .store(in: &subscriptions)
    }

    private var editor: EditorController? { state?.editor }

    // MARK: Recording

    /// The window's page changed (from any source). `relocated` means the same page moved (renamed or
    /// moved to another notebook): history follows it rather than recording a visit.
    func pageChanged(from old: URL?, to new: URL?, relocated: Bool) {
        if relocated, let old, let new {
            history.relocate(from: old, to: new)
            RecentPages.shared.relocate(from: old, to: new)
            return
        }
        lastPageChange = ProcessInfo.processInfo.systemUptime
        if let old {
            if !restoring, let entry = entry(for: old) { history.push(entry) }
            noticeRename(of: old)
        }
        // Only the page shown now is kept here: holding every page left would keep each one, its
        // text and its undo history, in memory until the window closes.
        titleAtOpen = [:]
        if let new {
            RecentPages.shared.visited(new)
            let model = library.page(for: new)
            titleAtOpen[ObjectIdentifier(model)] = (model, model.title)
        }
        editor?.navigation.backlinks = []
        editor?.navigation.closeSuggestions()
        editor?.navigation.dismissHover()
        refreshBacklinks()
    }

    /// Where the editor is on `page` now (it still shows `page` while the window's page changes).
    private func entry(for page: URL) -> HistoryEntry? {
        guard let tv = editor?.textView else { return HistoryEntry(page: page, selection: NSRange(location: 0, length: 0), scrollY: 0) }
        return HistoryEntry(page: page, selection: tv.selectedRange(), scrollY: tv.enclosingScrollView?.contentView.bounds.origin.y ?? 0)
    }

    /// A long jump within the page (outline, heading rail, a link to a heading): Back returns here.
    func recordJump() {
        guard !restoring, pendingReveal == nil, let page = state?.page,
              ProcessInfo.processInfo.systemUptime - lastPageChange > 0.8, let entry = entry(for: page) else { return }
        history.push(entry)
    }

    // MARK: Back and Forward

    var canGoBack: Bool { history.back.contains { FileManager.default.fileExists(atPath: $0.page.path) } }
    var canGoForward: Bool { history.forward.contains { FileManager.default.fileExists(atPath: $0.page.path) } }

    func goBack() { step(forward: false) }
    func goForward() { step(forward: true) }

    private func step(forward: Bool) {
        guard let state else { return }
        history.prune { FileManager.default.fileExists(atPath: $0.path) }
        let current = state.page.flatMap(entry(for:)) ?? HistoryEntry(page: URL(fileURLWithPath: "/"), selection: NSRange(), scrollY: 0)
        guard let entry = forward ? history.goForward(from: current) : history.goBack(from: current) else { NSSound.beep(); return }
        quick.close()
        restore(entry, forward: forward)
    }

    private func restore(_ entry: HistoryEntry, forward: Bool) {
        guard let state, let controller = editor else { return }
        let pageURL = entry.page.standardizedFileURL
        if state.page?.standardizedFileURL == pageURL {
            controller.restorePosition(selection: entry.selection, scrollY: entry.scrollY, animated: true)
            return
        }
        // Keep the page's folds and zoom; only the caret and scroll come from the history entry.
        let key = AnyHashable(pageURL)
        var viewState = controller.viewStates[key] ?? EditorViewState(selection: entry.selection, scrollY: entry.scrollY)
        viewState.selection = entry.selection
        viewState.scrollY = entry.scrollY
        controller.viewStates[key] = viewState
        if let overlay = controller.beginPageTransition() { pendingTransition = (forward, overlay) }
        restoring = true
        state.page = pageURL
        state.notebook = pageURL.deletingLastPathComponent().standardizedFileURL
        restoring = false
        // If the editor never reports the new page, don't leave the old one's picture up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let t = self.pendingTransition else { return }
            self.pendingTransition = nil
            t.overlay.removeFromSuperview()
        }
    }

    /// Updates every open window's saved view state and history when a page or notebook moves.
    static func relocateAll(from old: URL, to new: URL) {
        RecentPages.shared.relocate(from: old, to: new)
        for nav in all.allObjects {
            nav.history.relocate(from: old, to: new)
            nav.editor?.relocateViewState(from: old, to: new)
        }
    }

    /// Drops saved view state for a deleted or newly created path across every open window.
    static func forgetViewState(for url: URL) {
        for nav in all.allObjects {
            nav.editor?.forgetViewState(for: url)
        }
    }

    // MARK: Opening

    /// Opens `target` in this window, recording where you were.
    func open(_ target: Target) {
        guard let state else { return }
        quick.close()
        if state.page?.standardizedFileURL == target.url.standardizedFileURL {
            if let reveal = target.reveal { perform(reveal) }
            state.focusEditorRequest += 1
            return
        }
        pendingReveal = target.reveal
        state.page = target.url.standardizedFileURL
        state.notebook = target.url.deletingLastPathComponent().standardizedFileURL
        state.focusEditorRequest += 1
    }

    /// Opens `target` in a new library window (⌘Return in Open Quickly, ⌥⌘-click on a link).
    static func openInNewWindow(_ target: Target) {
        pendingNewWindow = target
        if let openWindow { openWindow() } else { pendingNewWindow = nil; NSSound.beep() }
    }

    /// A library window appeared: opens what was asked of a new window, if anything.
    func windowAppeared() {
        guard let target = Self.pendingNewWindow, let state else { return }
        Self.pendingNewWindow = nil
        pendingReveal = target.reveal
        state.page = target.url.standardizedFileURL
        state.notebook = target.url.deletingLastPathComponent().standardizedFileURL
    }

    /// The editor finished showing a page: run the pending slide and reveal.
    func documentLoaded() {
        if let t = pendingTransition {
            pendingTransition = nil
            editor?.finishPageTransition(t.overlay, forward: t.forward)
        }
        guard let reveal = pendingReveal else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingReveal = nil
            self.perform(reveal)
        }
    }

    private func perform(_ reveal: Target.Reveal) {
        guard let controller = editor else { return }
        switch reveal {
        case .heading(let title):
            controller.navigation.revealHeading(title)
        case .range(let range):
            controller.reveal(location: range.location, length: range.length)
        case .text(let phrase, let terms):
            controller.revealText(phrase, terms: terms)
        }
    }

    /// Creates a page called `title` in `notebook` (offered for a link to a page that doesn't exist) and opens it.
    func createPage(titled title: String, in notebook: URL) {
        do {
            let url = try library.createPage(in: notebook, title: title, text: "# \(title)\n\n")
            state?.tagNewPage(url, in: notebook)
            directory.rebuild()
            open(Target(url: url))
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Opens Open Quickly, or closes it when it's open.
    func toggleQuickly() {
        if quick.isOpen { quick.close() } else { editor?.navigation.dismissHover(); quick.open() }
    }

    /// Opens the highlighted Open Quickly row (in a new window with ⌘).
    func openQuickItem(_ item: QuickItem, newWindow: Bool) {
        let reveal: Target.Reveal?
        if let heading = item.heading {
            reveal = .heading(heading)
        } else if let found = item.found {
            // A page found by its text opens at the match.
            reveal = .text(phrase: found.phrase, terms: found.terms)
        } else {
            reveal = nil
        }
        let target = Target(url: item.page.url, reveal: reveal)
        quick.close()
        if newWindow { Self.openInNewWindow(target) } else { open(target) }
    }

    // MARK: Backlinks

    /// Works out which pages link to the open one, off the main thread.
    func refreshBacklinks() {
        backlinksTask?.cancel()
        guard let page = state?.page else { editor?.navigation.backlinks = []; return }
        directory.rebuild()
        let pending = directory.pendingDocuments()
        let resolver = directory.resolver
        backlinksTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .utility) {
                PageLinks.backlinks(to: page, in: PageDirectory.read(pending), resolver: resolver)
            }.value
            guard !Task.isCancelled, let self, self.state?.page == page, let nav = self.editor?.navigation else { return }
            if nav.backlinks != found {
                withAnimation(Motion.animation(.easeOut(duration: 0.2))) { nav.backlinks = found }
            }
        }
    }

    /// Opens the page a backlink is in and highlights the link.
    func open(_ backlink: Backlink) {
        open(Target(url: backlink.source.url, reveal: .range(backlink.range)))
    }

    // MARK: Renames

    /// A page was left (or renamed from the sidebar): if its title changed, offer to update the links to it.
    func noticeRename(of url: URL) {
        let model = library.page(for: url)
        guard let opened = titleAtOpen[ObjectIdentifier(model)] else { return }
        let newTitle = model.title
        titleAtOpen[ObjectIdentifier(model)] = (model, newTitle)
        guard PageLinks.key(opened.title) != PageLinks.key(newTitle), !opened.title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        offerLinkUpdate(for: model, from: opened.title)
    }

    /// Counts the links that pointed at `model` under `oldTitle`, and shows the prompt if there are any.
    func offerLinkUpdate(for model: PageModel, from oldTitle: String) {
        let newTitle = model.title
        titleAtOpen[ObjectIdentifier(model)] = (model, newTitle)
        // Let the file follow its new title before taking the snapshot.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !model.isDeleted, model.title == newTitle else { return }
            self.directory.rebuild()
            guard let page = self.directory.page(for: model.url), page.title == newTitle else { return }
            let selection = self.state?.page
            let pending = self.directory.pendingDocuments()
            let pages = self.directory.pages, order = self.directory.notebookOrder
            let changes = await Task.detached(priority: .utility) {
                PageLinks.links(to: page, titled: oldTitle, in: PageDirectory.read(pending),
                                pages: pages, notebookOrder: order)
                    .map { RenamePrompt.Change(page: $0.0.page, count: $0.1.count) }
            }.value
            guard self.state?.page == selection else { return }
            self.presentLinkUpdate(for: model, page: page, from: oldTitle, changes: changes)
        }
    }

    /// The search may have outlived the file, its title, or the model at this path.
    func presentLinkUpdate(for model: PageModel, page: LinkablePage, from oldTitle: String, changes: [RenamePrompt.Change]) {
        guard !changes.isEmpty, let nav = editor?.navigation, !model.isDeleted,
              model.url == page.url, model.title == page.title, library.openModel(for: page.url) === model,
              let date = PageModel.modificationDate(page.url), date == model.lastSavedModification else { return }
        directory.rebuild()
        guard directory.page(for: page.url)?.title == page.title else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.24))) {
            nav.renamePrompt = RenamePrompt(model: ObjectIdentifier(model), pageURL: page.url, oldTitle: oldTitle,
                                            newTitle: page.title, changes: changes)
        }
    }

    /// Rewrites the links the prompt counted (only their targets), through each page's editor when it's open.
    func applyRename(_ prompt: RenamePrompt) {
        editor?.navigation.renamePrompt = nil
        directory.rebuild()
        let url = library.openModel(for: prompt.pageURL)?.url ?? prompt.pageURL
        guard let page = directory.page(for: url) else { return }
        let pages = directory.pages, order = directory.notebookOrder
        let found = PageLinks.links(to: page, titled: prompt.oldTitle, in: PageDirectory.read(directory.pendingDocuments()),
                                    pages: pages, notebookOrder: order)
        for (doc, _) in found {
            // The directory's copy of a page can be older than the page itself: the links are found
            // again in the text the rewrite changes, so only links are ever touched.
            Self.rewrite(doc.page.url, library: library) { text in
                let links = PageLinks.links(to: page, titled: prompt.oldTitle, in: [LinkDocument(page: doc.page, text: text)],
                                            pages: pages, notebookOrder: order).first?.1 ?? []
                return PageLinks.retargetEdits(links, to: prompt.newTitle, notebookName: page.notebookName)
            }
        }
        directory.rebuild()
        refreshBacklinks()
    }

    /// Applies the edits `edits` works out from a page's current text: through an editor showing
    /// it (so ⌘Z undoes them there), else through its page model, saved straight away.
    static func rewrite(_ url: URL, library: LibraryStore, edits: (String) -> [PageLinks.Edit]) {
        let url = url.standardizedFileURL
        let editors = all.allObjects.compactMap { nav -> TypeTextView? in
            guard nav.state?.page?.standardizedFileURL == url else { return nil }
            return nav.state?.editor?.textView
        }
        let model = library.page(for: url)
        if let tv = editors.first, tv.string == model.text {
            let changes = edits(tv.string)
            guard !changes.isEmpty else { return }
            tv.undoManager?.beginUndoGrouping()
            for e in changes.sorted(by: { $0.range.location > $1.range.location }) { _ = tv.replaceUndoably(e.range, with: e.replacement) }
            tv.undoManager?.endUndoGrouping()
            tv.undoManager?.setActionName("Update Links")
        } else {
            let changes = edits(model.text)
            guard !changes.isEmpty else { return }
            model.text = PageLinks.apply(changes, to: model.text)
        }
        model.saveNow()
    }

    func dismissRename() {
        withAnimation(Motion.animation(.snappy(duration: 0.18))) { editor?.navigation.renamePrompt = nil }
    }
}
