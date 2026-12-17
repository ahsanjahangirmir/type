import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Per-window selection and actions for the library (exposed to menu commands).
@MainActor
final class LibraryWindowState: ObservableObject {
    @Published var notebook: URL?
    @Published var page: URL? {
        didSet {
            guard page != oldValue else { return }
            // The open page's model already has the new URL when the page was only renamed or moved.
            navigation.pageChanged(from: oldValue, to: page, relocated: model != nil && model?.url == page)
            model = page.map { library.page(for: $0) }
        }
    }
    @Published var renaming: URL?
    /// The open page. Held here so the editor can be reused (not rebuilt) when switching pages.
    @Published private(set) var model: PageModel?
    /// Bumped to move keyboard focus into the editor (e.g. after creating a page).
    @Published var focusEditorRequest = 0
    /// Whether the sidebar shows (toggled with the toolbar button or View ▸ Hide Sidebar).
    @Published var columns: NavigationSplitViewVisibility = .all
    /// Whether the sidebar's notebook switcher is open.
    @Published var notebookListOpen = false
    /// Whether the switcher shows the "new notebook" name field. Nothing is created on disk until a name is entered.
    @Published var creatingNotebook = false
    /// A notebook or page waiting for the user to confirm moving it to the Trash.
    @Published var pendingTrash: URL?

    /// The sidebar's pages in the order shown (kept by the sidebar), for ⌘⌫ and the arrow keys.
    var pageOrder: [URL] = []
    /// The page list shows only pages with this tag (picked in the sidebar's bottom bar).
    @Published var tagFilter: PageTag?
    #if DEBUG
    /// Shows the page list as if a page were being dragged over it (for tests' snapshots).
    @Published var previewDrag: PageListDrag?
    #endif

    /// Bumped to give the keyboard back to the sidebar's page list (after a page opens from it, or
    /// ⌘⌫ there), once the editor that opens has taken it.
    @Published var pageListFocusRequest = 0
    /// Bumped to put the cursor in the sidebar's search field (⌥⌘F).
    @Published var searchFocusRequest = 0
    /// Searching every notebook from the sidebar.
    let search = LibrarySearchModel(library: .shared)
    /// Back and Forward, Open Quickly and page links (see WindowNavigation).
    let navigation = WindowNavigation()

    /// This window's editor, so renaming the open page can edit its text as an undoable change.
    weak var editor: EditorController? {
        didSet {
            editor?.setSearchHighlight(search.isActive ? search.query : "")
            editor?.navigation.window = navigation
        }
    }

    private let library: LibraryStore
    private var searchHighlight: AnyCancellable?

    /// `library` is the shared one except in tests, which give each window a store of its own.
    init(library: LibraryStore = .shared) {
        self.library = library
        navigation.state = self
        // The open page highlights what the search is looking for, a moment after typing stops.
        searchHighlight = search.$query
            .removeDuplicates()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] query in
                MainActor.assumeIsolated {
                    self?.editor?.setSearchHighlight(LibrarySearch.terms(query).isEmpty ? "" : query)
                }
            }
    }

    /// Shows the sidebar and puts the cursor in its search field.
    func focusSearch() {
        if columns == .detailOnly {
            columns = .all
            // The field appears with the sidebar.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                self.searchFocusRequest += 1
            }
        } else {
            searchFocusRequest += 1
        }
    }

    /// Opens a search result and goes to the first place it matches.
    func open(_ hit: SearchHit, focusEditor: Bool = true) {
        search.selection = hit.url
        editor?.setSearchHighlight(search.query)
        if page == hit.url {
            editor?.revealSearchMatch()
        } else {
            editor?.revealSearchPending = true
            // The page first, so switching notebooks keeps it open.
            page = hit.url
            notebook = hit.notebook
        }
        if focusEditor { focusEditorRequest += 1 }
    }

    /// Starts a new notebook: opens the switcher with an empty name field.
    func newNotebook() {
        columns = .all
        renaming = nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            notebookListOpen = true
            creatingNotebook = true
        }
    }

    /// Creates the notebook named in the switcher and switches to it.
    func createNotebook(named name: String) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) { creatingNotebook = false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            let url = try library.createNotebook(named: name)
            page = nil
            notebook = url
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) { notebookListOpen = false }
        } catch { present(error) }
    }

    func newPage() {
        if notebook == nil { notebook = AppSettings.shared.ordered(library.notebooks).first?.url }
        if notebook == nil { newNotebook() }
        guard let notebook else { return }
        do {
            let url = try library.createPage(in: notebook)
            tagNewPage(url, in: notebook)
            page = url
            focusEditorRequest += 1
        } catch { present(error) }
    }

    /// A page made in the notebook the list shows while it's filtered by a tag gets that tag, so
    /// it shows in the list it was made from.
    func tagNewPage(_ url: URL, in notebook: URL) {
        guard let tagFilter, self.notebook?.standardizedFileURL == notebook.standardizedFileURL else { return }
        library.tags.set([tagFilter], for: url)
    }

    func rename(_ url: URL, to name: String, isNotebook: Bool) {
        renaming = nil
        do {
            if isNotebook {
                let new = try library.renameNotebook(url, to: name)
                AppSettings.shared.renameNotebookInOrder(from: url.lastPathComponent, to: new.lastPathComponent)
                if notebook == url { notebook = new }
                if let p = page, p.path.hasPrefix(url.path + "/") {
                    page = new.appendingPathComponent(p.lastPathComponent).standardizedFileURL
                }
            } else {
                // A page's name is its first heading; the file follows it.
                let model = library.page(for: url)
                let oldTitle = model.title
                guard let edit = model.headingEdit(for: name) else { return }
                if model === self.model, let tv = editor?.textView, tv.replaceUndoably(edit.range, with: edit.replacement) {
                    // The open page: edited through its text view, so ⌘Z undoes the rename.
                } else {
                    model.setHeading(name)
                }
                model.saveNow()
                syncFileName(url)
                navigation.offerLinkUpdate(for: model, from: oldTitle)
            }
        } catch { present(error) }
    }

    /// Renames a page's file to match its first heading (done when leaving the
    /// page, so the file never moves underneath the editor).
    func syncFileName(_ url: URL) {
        let model = library.page(for: url)
        guard !model.isDeleted, FileManager.default.fileExists(atPath: model.url.path), let heading = model.heading,
              LibraryStore.sanitize(heading, fallback: "") != model.url.deletingPathExtension().lastPathComponent else { return }
        do {
            let old = model.url
            let new = try library.renamePage(old, to: heading)
            if page == old { page = new }
        } catch { NSLog("Type: couldn't rename \(url.path): \(error)") }
    }

    func move(_ pageURL: URL, to notebookURL: URL) {
        do {
            let new = try library.movePage(pageURL, to: notebookURL)
            if page == pageURL { page = new; notebook = notebookURL }
        } catch { present(error) }
    }

    func duplicate(_ url: URL) {
        do { page = try library.duplicatePage(url) } catch { present(error) }
    }

    func deletePage(_ url: URL) {
        do {
            try library.deletePage(url)
            if page == url { page = nil }
        } catch { present(error) }
    }

    func deleteNotebook(_ url: URL) {
        do {
            try library.deleteNotebook(url)
            if notebook == url { notebook = nil; page = nil }
        } catch { present(error) }
    }

    /// The page to select once `page` goes to the Trash: the next one in the list, else the one
    /// before it (only pages still on disk).
    func pageAfterTrashing(_ page: URL) -> URL? {
        let order = pageOrder.filter { $0 == page || FileManager.default.fileExists(atPath: $0.path) }
        guard let i = order.firstIndex(of: page) else { return nil }
        return i + 1 < order.count ? order[i + 1] : (i > 0 ? order[i - 1] : nil)
    }

    /// ⌘⌫ in the page list: trashes the selected page and selects the one after it (or before).
    /// Reads the selection and the list as they are now, never as a view last saw them.
    func trashSelectedPage(undoManager: UndoManager?) {
        guard let page else { return }
        trashPage(page, selecting: pageAfterTrashing(page), undoManager: undoManager)
    }

    /// The page goes to the Trash at once and `next` is selected; Undo puts the page back (and
    /// selects it again if it was open).
    func trashPage(_ url: URL, selecting next: URL?, undoManager: UndoManager?) {
        // A page already gone (trashed from Finder, say) has nothing to trash: no error, just the list as it is.
        guard FileManager.default.fileExists(atPath: url.path) else {
            library.refresh()
            if page == url { page = next }
            return
        }
        // With nothing to undo it, the page asks first, as from the menu.
        guard let undoManager else { pendingTrash = url; return }
        let wasOpen = page == url
        do {
            let trashed = try library.deletePage(url)
            if wasOpen { page = next }
            pageListFocusRequest += 1
            guard let trashed else { return }
            let identity = LibraryStore.fileIdentity(of: trashed)
            undoManager.registerUndo(withTarget: self) { [weak undoManager] state in
                guard let undoManager else { return }
                state.restoreTrashedPage(trashed, identity: identity, to: url, reopen: wasOpen, undoManager: undoManager)
            }
            undoManager.setActionName("Move to Trash")
        } catch { present(error) }
    }

    private func restoreTrashedPage(_ trashed: URL, identity: NSObject?, to original: URL, reopen: Bool, undoManager: UndoManager) {
        do {
            let back = try library.restorePage(from: trashed, to: original, identity: identity)
            let shown = page
            if reopen {
                page = back
                notebook = back.deletingLastPathComponent()
            }
            pageListFocusRequest += 1
            undoManager.registerUndo(withTarget: self) { [weak undoManager] state in
                state.trashPage(back, selecting: reopen ? shown : nil, undoManager: undoManager)
            }
            undoManager.setActionName("Move to Trash")
        } catch { present(error) }
    }

    /// Moves the notebook or page waiting in `pendingTrash` to the Trash.
    func confirmTrash(_ url: URL) {
        pendingTrash = nil
        if library.notebooks.contains(where: { $0.url == url }) { deleteNotebook(url) } else { deletePage(url) }
    }

    private func present(_ error: Error) {
        NSAlert(error: error).runModal()
    }
}

struct LibraryWindow: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var library = LibraryStore.shared
    @StateObject private var state: LibraryWindowState

    init(state: LibraryWindowState? = nil) {
        _state = StateObject(wrappedValue: state ?? LibraryWindowState())
    }

    @StateObject private var controller = EditorController()
    @SceneStorage("library.notebook") private var storedNotebook = ""
    @SceneStorage("library.page") private var storedPage = ""
    @SceneStorage("library.outline") private var showOutline = false
    @SceneStorage("library.sidebarHidden") private var storedSidebarHidden = false
    @SceneStorage("library.notebookListOpen") private var storedNotebookListOpen = false

    var body: some View {
        NavigationSplitView(columnVisibility: $state.columns) {
            LibrarySidebar(state: state)
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
        } detail: {
            detail
        }
        .navigationTitle(state.model?.title ?? state.notebook?.lastPathComponent ?? "Type")
        .navigationSubtitle(state.model != nil ? (state.notebook?.lastPathComponent ?? "") : "")
        .focusedSceneObject(state)
        .focusedSceneObject(controller)
        .focusedSceneObject(state.navigation)
        .overlay(alignment: .top) { OpenQuicklyPanel(navigation: state.navigation, quick: state.navigation.quick) }
        .focusedSceneValue(\.showOutline, $showOutline)
        .preferredColorScheme(settings.appearance.colorScheme)
        .onAppear(perform: restoreSelection)
        .onChange(of: state.columns) { _, columns in storedSidebarHidden = columns == .detailOnly }
        .onChange(of: state.notebookListOpen) { _, open in storedNotebookListOpen = open }
        .onChange(of: state.notebook) { old, new in
            storedNotebook = new?.path ?? ""
            // Switching notebooks opens its most recent page.
            if let p = state.page, let new, p.deletingLastPathComponent().standardizedFileURL == new.standardizedFileURL { return }
            state.page = library.pages(in: new, sort: .modified).first?.url
        }
        .onChange(of: state.page) { old, new in
            if let old {
                library.page(for: old).saveNow()
                state.syncFileName(old)
                // The list keeps its order while you type; re-sort it now that you've moved on.
                library.refresh(changed: [old])
            }
            storedPage = state.page?.path ?? ""
        }
        .onChange(of: state.focusEditorRequest) {
            DispatchQueue.main.async {
                if let tv = controller.textView { tv.window?.makeFirstResponder(tv) }
            }
        }
        .onChange(of: library.notebooks) { _, notebooks in
            if let nb = state.notebook, !notebooks.contains(where: { $0.url == nb }) { state.notebook = settings.ordered(notebooks).first?.url }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in library.saveAll() }
    }

    @ViewBuilder
    private var detail: some View {
        if let model = state.model, !model.isDeleted, FileManager.default.fileExists(atPath: model.url.path) {
            LibraryPageEditor(page: model, controller: controller, showOutline: $showOutline) { state.newPage() }
        } else {
            LibraryEmptyState(state: state)
        }
    }

    private func restoreSelection() {
        state.editor = controller
        if storedSidebarHidden { state.columns = .detailOnly }
        state.notebookListOpen = storedNotebookListOpen || library.notebooks.isEmpty
        if !storedNotebook.isEmpty, library.notebooks.contains(where: { $0.url.path == storedNotebook }) {
            state.notebook = URL(fileURLWithPath: storedNotebook, isDirectory: true).standardizedFileURL
        } else {
            state.notebook = settings.ordered(library.notebooks).first?.url
        }
        if !storedPage.isEmpty, FileManager.default.fileExists(atPath: storedPage) {
            state.page = URL(fileURLWithPath: storedPage).standardizedFileURL
        }
        state.navigation.windowAppeared()
    }
}

/// Shown in place of the editor when no page is open.
struct LibraryEmptyState: View {
    @ObservedObject var state: LibraryWindowState
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let noNotebook = state.notebook == nil
        QuietEmptyState(systemImage: noNotebook ? "book.closed" : "doc.text",
                        title: noNotebook ? "No Notebook Selected" : "No Page Selected",
                        message: noNotebook ? "Choose or create a notebook to start writing." : "Choose a page, or create a new one.") {
            Button {
                noNotebook ? state.newNotebook() : state.newPage()
            } label: {
                Label(noNotebook ? "New Notebook" : "New Page", systemImage: noNotebook ? "book.closed" : "square.and.pencil")
            }
            .buttonStyle(SoftButtonStyle(tint: settings.theme.tint, prominent: true))
            .help(noNotebook ? "New Notebook (⇧⌘N)" : "New Page (⌘N)")
        }
        .background(settings.theme.color.ignoresSafeArea())
    }
}

// MARK: - Editor for a library page

private struct LibraryPageEditor: View {
    @ObservedObject var page: PageModel
    @ObservedObject var controller: EditorController
    @Binding var showOutline: Bool
    let newPage: () -> Void

    var body: some View {
        EditorPane(text: $page.text, page: page, revision: page.revision, controller: controller, fileURL: page.url,
                   undoManager: page.undoManager, documentID: ObjectIdentifier(page),
                   stateKey: AnyHashable(page.url.standardizedFileURL),
                   inLibrary: true, showOutline: $showOutline, onNewPage: newPage)
            .overlay(alignment: .top) {
                if let conflict = page.conflict {
                    ConflictBanner(copy: conflict.copy) { page.dismissConflict() }
                        .padding(.top, 60)
                        .transition(.opacity)
                }
            }
            .onDisappear { page.saveNow() }
    }
}

/// Shown when another app changed the page's file while it had unsaved edits.
private struct ConflictBanner: View {
    let copy: URL
    let dismiss: () -> Void
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("Another app changed this page. Your version was kept; the other is saved as “\(copy.deletingPathExtension().lastPathComponent)”.")
                .font(.callout)
                .lineLimit(2)
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .frame(maxWidth: 640)
        .padding(.horizontal, 24)
    }
}
