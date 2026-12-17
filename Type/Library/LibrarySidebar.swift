import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drag payload

extension UTType {
    /// A notebook or page dragged inside the sidebar. Private to Type, so a drag
    /// can never move a notebook or page into Finder or another app by accident.
    static let typeLibraryItem = UTType(exportedAs: "com.ajm.type.library-item")
}

struct LibraryItem: Codable, Transferable {
    let path: String
    var url: URL { URL(fileURLWithPath: path).standardizedFileURL }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .typeLibraryItem)
    }
}

/// The page being dragged from a sidebar, noted as its drag starts (a drag's data only arrives
/// later), so the page list can open a gap for it at once.
enum LibraryDrag {
    nonisolated(unsafe) static var page: URL?

    /// A page row's drag data. Called when the drag starts.
    static func item(forPage url: URL) -> LibraryItem {
        page = url.standardizedFileURL
        Task { @MainActor in SidebarHover.shared.dragStarted() }
        return LibraryItem(path: url.path)
    }

    /// A notebook row's drag data. Called when the drag starts.
    static func item(forNotebook url: URL) -> LibraryItem {
        page = nil
        Task { @MainActor in SidebarHover.shared.dragStarted() }
        return LibraryItem(path: url.path)
    }
}

/// Hover in the sidebars while a page or notebook dragged from one is under way, and just after.
/// A drag tells views nothing of the pointer, so a row it slid past (or one the list moved under
/// it) could stay lit, or light up, once it's over. Until the pointer next moves, no row lights up;
/// by then AppKit has told each row where the pointer really is.
@MainActor
final class SidebarHover: ObservableObject {
    static let shared = SidebarHover()

    /// Rows don't light up on hover.
    @Published private(set) var held = false
    private var monitor: Any?

    /// A page or notebook started being dragged from a sidebar.
    func dragStarted() {
        if !held { held = true }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            // Not a scroll while the drag still holds a button down.
            if event.type != .scrollWheel || NSEvent.pressedMouseButtons == 0 {
                // Once AppKit has handled the event, and so updated the rows' hover.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.release() }
            }
            return event
        }
    }

    /// The pointer moved, clicked or scrolled after the drag: rows light up as usual again.
    func release() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if held { held = false }
    }
}

extension EnvironmentValues {
    /// Sidebar rows don't light up on hover (see `SidebarHover`).
    @Entry var sidebarHoverHeld = false
}

// MARK: - Sidebar

/// The library sidebar: a collapsible notebook switcher at the top, the current
/// notebook's pages below it, and New Page pinned to the bottom.
struct LibrarySidebar: View {
    @ObservedObject var state: LibraryWindowState
    @ObservedObject private var search: LibrarySearchModel
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var pageTags = PageTags.shared
    @ObservedObject private var arrangement = PageArrangement.shared
    @ObservedObject private var hover = SidebarHover.shared
    @EnvironmentObject private var settings: AppSettings
    @Namespace private var selectionSpace
    @State private var model = PageListModel()
    @State private var frames = RowFrames()
    @State private var fit = ListFit()
    @State private var rows = RowState()
    /// The page list's scroll view: scrolled while a page is dragged near its top or bottom edge.
    @State private var listScroll = ScrollPosition()
    @State private var listViewport = ListViewport()
    /// The notebook list waits to slide in while the pages go back to the top (see `notebookListOpened`).
    @State private var notebookPanelWaits = false
    /// Changed to start the list's scroll view afresh, at the top.
    @State private var listGeneration = 0
    @State private var springLoad: Task<Void, Never>?
    @FocusState private var listFocused: Bool
    @Environment(\.undoManager) private var undoManager

    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.88)

    init(state: LibraryWindowState) {
        self.state = state
        self.search = state.search
    }

    private var notebooks: [Notebook] { settings.ordered(library.notebooks) }
    private var current: Notebook? { library.notebooks.first { $0.url == state.notebook } }

    /// How the current notebook's pages are sorted: its own choice, else the default in Settings.
    private var sort: PageSort { arrangement.sort(for: state.notebook, fallback: settings.pageSort) }

    private var lists: PageListModel.Lists {
        model.lists(library: library, notebook: state.notebook, sort: sort, filter: state.tagFilter)
    }

    /// `sorted` split into pinned pages and the rest. Sorted by date or name, pages already on
    /// screen keep their places within their group. Arranged by hand, that's their order, except
    /// that pages not yet arranged (added from outside), which come first, keep their places too.
    static func grouped(_ sorted: [PageInfo], sort: PageSort, isPinned: (URL) -> Bool, isArranged: (URL) -> Bool = { _ in true },
                        previous: [URL], renames: [URL: URL] = [:]) -> PageGroups {
        let pinned = sorted.filter { isPinned($0.url) }
        let rest = sorted.filter { !isPinned($0.url) }
        func stable(_ pages: [PageInfo]) -> [PageInfo] {
            let byURL = Dictionary(pages.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
            return stableOrder(previous: previous, sorted: pages.map(\.url), renames: renames).compactMap { byURL[$0] }
        }
        guard sort == .manual else { return PageGroups(pinned: stable(pinned), rest: stable(rest)) }
        func manual(_ pages: [PageInfo]) -> [PageInfo] {
            stable(pages.filter { !isArranged($0.url) }) + pages.filter { isArranged($0.url) }
        }
        return PageGroups(pinned: manual(pinned), rest: manual(rest))
    }

    static func filter(_ pages: [PageInfo], by tag: PageTag?, tags: PageTags) -> [PageInfo] {
        guard let tag else { return pages }
        return pages.filter { tags.has(tag, $0.url) }
    }

    var body: some View {
        let lists = search.isActive ? nil : self.lists
        VStack(spacing: 0) {
            SidebarSearchField(state: state, search: search)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            if search.isActive {
                SearchResultsList(state: state, search: search)
                    .transition(.opacity)
            } else if let lists {
                browser(lists)
                    .transition(.opacity)
            }
            // Below the lists, not over them: they end at its hairline, so nothing shows through it.
            // The dots filter the page list: not while searching, nor while the notebook list covers it.
            bottomBar(tags: state.notebookListOpen ? [] : lists?.inUse ?? [])
        }
        .environment(\.sidebarHoverHeld, hover.held)
        .animation(.easeOut(duration: 0.15), value: search.isActive)
        .background {
            // A faint wash of the theme inside the sidebar's glass, so the window reads as one surface.
            if let chrome = settings.theme.palette.chrome {
                Color(nsColor: chrome).opacity(0.5).ignoresSafeArea()
            }
        }
        #if DEBUG
        // Debug builds: `-TypePage /path/page.md` opens a page, `-TypeSearch "words"` starts a search and
        // `-TypeTagFilter green` filters by a tag and `-TypeFullScreen YES` enters full screen, for screenshots.
        .onAppear {
            if let path = LaunchArguments().string(forKey: "TypePage") {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                state.page = url
                state.notebook = url.deletingLastPathComponent()
            }
            if let query = LaunchArguments().string(forKey: "TypeSearch") { search.query = query }
            if LaunchArguments().bool(forKey: "TypeFullScreen") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.toggleFullScreen(nil)
                }
            }
            if let tag = LaunchArguments().string(forKey: "TypeTagFilter") {
                // After the notebook opened above has settled (opening one clears the filter).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { state.tagFilter = PageTag(rawValue: tag) }
            }
        }
        #endif
        .onChange(of: lists?.stamp, initial: true) {
            guard let lists else { return }
            state.pageOrder = lists.urls
            // Clear a filter when its last tag disappears.
            if let tag = state.tagFilter, !lists.inUse.contains(tag) { state.tagFilter = nil }
        }
        .onChange(of: state.notebookListOpen) { _, open in if open { notebookListOpened() } }
        .onChange(of: state.notebook) {
            rows.clear()
            frames.rows.removeAll()
            frames.hairline = nil
            state.tagFilter = nil
        }
        #if DEBUG
        // Tests draw the list mid-drag (a real drag needs the window server).
        .onChange(of: state.previewDrag) { _, preview in
            if let lists { rows.setDrag(preview, lists, frames: frames) }
        }
        #endif
        .confirmationDialog(trashTitle, isPresented: trashPrompt, titleVisibility: .visible, presenting: state.pendingTrash) { url in
            Button("Move to Trash", role: .destructive) { state.confirmTrash(url) }
            Button("Cancel", role: .cancel) { state.pendingTrash = nil }
        } message: { url in
            Text(trashMessage(url))
        }
    }

    /// The notebook switcher and the current notebook's pages (shown when not searching).
    private func browser(_ lists: PageListModel.Lists) -> some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 0) {
                    if state.notebookListOpen && !notebookPanelWaits {
                        notebookPanel
                            .transition(Motion.transition(.asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -8)),
                                removal: .opacity.combined(with: .offset(y: -4)))))
                    }
                    pageList(lists)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: {
                            listViewport.listTop = $0
                            fitListToViewport()
                        }
                }
                .padding(.horizontal, 8)
                .coordinateSpace(.named(Self.contentSpace))
            }
            .id(listGeneration)
            .fadingIntoSidebarBar()
            .scrollPosition($listScroll)
            .onScrollGeometryChange(for: ListViewport.Scroll.self) { geometry in
                // Only the band between the scroll view's insets (if it ever has any) shows the list.
                ListViewport.Scroll(offset: geometry.contentOffset.y, visibleTop: geometry.contentOffset.y + geometry.contentInsets.top,
                                    visibleHeight: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom,
                                    minOffset: -geometry.contentInsets.top,
                                    maxOffset: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
            } action: { _, scroll in
                listViewport.scroll = scroll
                fitListToViewport()
            }
            .scrollIndicators(.never)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.downArrow) { movePageSelection(by: 1) }
            .onKeyPress(.upArrow) { movePageSelection(by: -1) }
            .onKeyPress(.return) {
                guard state.renaming == nil, let page = state.page else { return .ignored }
                state.renaming = page
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { press in
                guard press.modifiers.contains(.command), state.renaming == nil, !Self.typingInText, state.page != nil else { return .ignored }
                trashSelectedPage()
                return .handled
            }
            .background {
                // ⌘⌫ as a shortcut too, so it reaches the list before anything else can take it; it
                // exists only while the list has the keyboard, so in a page ⌘⌫ is left alone.
                // Its action reads the selection when it runs: SwiftUI can keep a shortcut's first
                // action, so a page captured here was trashed again (or a page no longer selected was).
                if listFocused, state.renaming == nil, !state.creatingNotebook, state.page != nil {
                    Button("Move to Trash") { trashFromShortcut() }
                        .keyboardShortcut(.delete, modifiers: .command)
                        .focusable(false)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: state.pageListFocusRequest) {
                // After the editor that opens has taken the keyboard (it does so a turn later).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { listFocused = true }
            }
        }
    }

    /// The notebook list opened. With the pages scrolled down, the notebooks would sit above what
    /// shows, so the pages start over at the top, at once, and the notebooks slide in a moment
    /// later. At the top already, the list just opens.
    ///
    /// The scroll view starts afresh rather than scrolling up: a long list scrolled far draws the
    /// rows it lands on late, sliding them into place, where a new one draws them as it first did.
    private func notebookListOpened() {
        guard let scroll = listViewport.scroll, scroll.offset > scroll.minOffset + 0.5 else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            notebookPanelWaits = true
            listScroll = ScrollPosition(edge: .top)
            listViewport.scroll = nil
            listGeneration += 1
        }
        DispatchQueue.main.async {
            withAnimation(Self.spring) { notebookPanelWaits = false }
        }
    }

    // MARK: Header (notebook switcher)

    private var header: some View {
        Button {
            withAnimation(Self.spring) {
                state.notebookListOpen.toggle()
                if !state.notebookListOpen { state.creatingNotebook = false }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: state.notebookListOpen ? "book" : "book.closed")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .contentTransition(.symbolEffect(.replace))
                Text(current?.name ?? (library.notebooks.isEmpty ? "No Notebooks" : "Choose a Notebook"))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(state.notebookListOpen ? 180 : 0))
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
        .help(state.notebookListOpen ? "Hide Notebooks" : "Show Notebooks")
        .accessibilityLabel("Notebook: \(current?.name ?? "none")")
        .accessibilityHint(state.notebookListOpen ? "Hides the notebook list" : "Shows the notebook list")
        // Hovering a dragged page over the header opens the notebook list, so it can be dropped on another notebook.
        .dropDestination(for: LibraryItem.self) { _, _ in false } isTargeted: { targeted in
            springLoad?.cancel()
            guard targeted, !state.notebookListOpen else { return }
            springLoad = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled else { return }
                withAnimation(Self.spring) { state.notebookListOpen = true }
            }
        }
    }

    private var notebookPanel: some View {
        VStack(spacing: 1) {
            ForEach(notebooks) { notebook in
                NotebookRow(notebook: notebook, state: state, tint: settings.theme.tint) { item in
                    drop(item, on: notebook)
                }
                .transition(Motion.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top))))
            }
            if state.creatingNotebook {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "book.closed").foregroundStyle(.secondary).frame(width: 18)
                    InlineNameField(initial: "", placeholder: "Notebook name", tint: settings.theme.tint) { name in
                        state.createNotebook(named: name)
                    } cancel: {
                        withAnimation(Self.spring) { state.creatingNotebook = false }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .transition(Motion.transition(.opacity.combined(with: .offset(y: -6))))
            } else {
                Button { state.newNotebook() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").frame(width: 18)
                        Text("New Notebook")
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
                .help("New Notebook (⇧⌘N)")
            }
            Divider()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .animation(Motion.animation(Self.spring), value: notebooks.map(\.url))
    }

    // MARK: Pages

    static let listSpace = "pageList"
    static let contentSpace = "sidebarContent"

    @ViewBuilder
    private func pageList(_ lists: PageListModel.Lists) -> some View {
        if state.notebook == nil {
            // Room for the fade at the foot of the list, under the notebooks.
            Color.clear.frame(height: SidebarListEdge.fade)
        } else if lists.shown.isEmpty {
            VStack(spacing: 4) {
                Text("No pages yet").foregroundStyle(.secondary)
                Text("Press ⌘N or use New Page below.").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
            .transition(.opacity)
        } else {
            PageListView(lists: lists, rows: rows, frames: frames, fit: fit, state: state,
                         selected: state.page, live: state.model, renaming: state.renaming,
                         tags: pageTags, tint: settings.theme.tint, selectionSpace: selectionSpace,
                         autoscroll: autoscroll(near:), commit: { page, target in
                dropPage(page, at: target, shown: lists.shown, all: lists.all)
            }, select: { url in
                let editorOpens = state.model == nil
                state.page = url
                listFocused = true
                // A page opening where none was builds the editor, which takes the keyboard.
                if editorOpens { state.pageListFocusRequest += 1 }
            })
            .equatable()
        }
    }

    /// Scrolls the list a little when a page is dragged near the top or bottom of what shows of it
    /// (`y` in the list's coordinates), so a page can be taken anywhere in a long notebook.
    private func autoscroll(near y: CGFloat) {
        let viewport = listViewport
        guard let scroll = viewport.scroll,
              let to = PageReorder.autoscroll(pointer: viewport.listTop + y - scroll.visibleTop, height: scroll.visibleHeight,
                                               offset: scroll.offset, minOffset: scroll.minOffset, maxOffset: scroll.maxOffset) else { return }
        listScroll.scrollTo(y: to)
    }

    /// Stretches the page list (not its rows) down to the bottom of what shows of the scroll view.
    private func fitListToViewport() {
        guard let scroll = listViewport.scroll else { return }
        // Less the room kept for the fade below it, so a short list never scrolls.
        let fit = max(0, (scroll.visibleHeight - listViewport.listTop - SidebarListEdge.fade).rounded(.down))
        if abs(fit - self.fit.height) >= 1 { self.fit.height = fit }
    }

    /// Puts a dragged page where it was dropped: the notebook is arranged by hand from then on,
    /// starting from the order shown. Dropped among the pinned pages it is pinned, below them not.
    private func dropPage(_ page: URL, at target: PageReorder.Target, shown: PageGroups, all: PageGroups) {
        guard let notebook = state.notebook, page.deletingLastPathComponent() == notebook,
              library.pages[notebook]?.contains(where: { $0.url == page }) == true else { return }
        let before = all.all.map(\.url)
        let result = PageReorder.drop(page, at: target, shownPinned: shown.pinned.map(\.url), shownRest: shown.rest.map(\.url),
                                      allPinned: all.pinned.map(\.url), allRest: all.rest.map(\.url))
        // Dropped where it was: nothing changes, and the sort stays as it is.
        guard result.order != before || result.pinned != arrangement.isPinned(page) else { return }
        arrangement.setPinned(result.pinned, page)
        let names = Dictionary(uniqueKeysWithValues: all.all.map { ($0.url, $0.name) })
        arrangement.arrange(names: result.order.compactMap { names[$0] }, in: notebook)
    }

    /// Whether the keyboard is in a text field (a rename, a new notebook's name) or a page, where
    /// ⌘⌫ deletes to the start of the line.
    private static var typingInText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    /// The ⌘⌫ shortcut: the selected page, unless the keyboard is in text after all, where ⌘⌫
    /// keeps its usual meaning.
    private func trashFromShortcut() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
            return
        }
        trashSelectedPage()
    }

    /// Trashes the selected page at once (Edit ▸ Undo puts it back) and selects the page after it,
    /// or before. Reads the selection and the list as they are now, never as a view last saw them.
    private func trashSelectedPage() {
        // The undo manager ⌘Z reaches from here (the window's), not one a view may hold.
        state.trashSelectedPage(undoManager: NSApp.keyWindow?.firstResponder?.undoManager ?? undoManager)
        listFocused = true
    }

    private func movePageSelection(by step: Int) -> KeyPress.Result {
        let urls = state.pageOrder
        guard state.renaming == nil, !urls.isEmpty else { return .ignored }
        let index = state.page.flatMap { urls.firstIndex(of: $0) }
        let next = index.map { min(max($0 + step, 0), urls.count - 1) } ?? (step > 0 ? 0 : urls.count - 1)
        state.page = urls[next]
        return .handled
    }

    // MARK: Bottom bar

    /// The tag filter (when any page here is tagged), then New Page and Sort under a hairline.
    private func bottomBar(tags: [PageTag]) -> some View {
        VStack(spacing: 0) {
            if !tags.isEmpty {
                TagFilterDots(tags: tags, active: state.tagFilter) { tag in
                    withAnimation(Motion.animation(.snappy(duration: 0.22))) {
                        state.tagFilter = state.tagFilter == tag ? nil : tag
                    }
                }
                // The first dot lines up with the page titles above and the New Page icon below.
                .padding(.leading, 8 + 10 - TagFilterDots.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
            actionBar
        }
        .animation(Motion.animation(.snappy(duration: 0.22)), value: tags)
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            Button { state.newPage() } label: {
                HStack(spacing: 0) {
                    NewPageLabel()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint, pressScale: 0.97))
            .disabled(state.notebook == nil)
            .help("New Page (⌘N)")

            Button {
                let current = sort
                PopUpMenu.show(title: "Sort Pages By", [PageSort.manual, .modified, .name].map { choice in
                    PopUpMenu.Choice(title: choice.label, isOn: current == choice) { setSort(choice) }
                })
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
            .disabled(state.notebook == nil)
            .help("Sort Pages")
            .accessibilityLabel("Sort Pages")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(alignment: .top) { Divider().padding(.horizontal, 8) }
    }

    /// Sorts the current notebook's pages. Manual keeps the notebook's earlier arrangement, or
    /// starts one from the order shown.
    private func setSort(_ choice: PageSort) {
        guard let notebook = state.notebook else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.25))) {
            if choice == .manual, arrangement.order(for: notebook).isEmpty {
                arrangement.arrange(names: lists.all.all.map(\.name), in: notebook)
            } else {
                arrangement.setSort(choice, for: notebook)
            }
        }
    }

    // MARK: Drag and drop

    /// A page dropped on a notebook moves there; a notebook dropped on another takes its place in the order.
    private func drop(_ item: LibraryItem, on notebook: Notebook) -> Bool {
        let url = item.url
        if let dragged = library.notebooks.first(where: { $0.url == url }) {
            guard dragged.url != notebook.url else { return false }
            withAnimation(Self.spring) { settings.moveNotebook(dragged.name, to: notebook.name, in: library.notebooks) }
            return true
        }
        guard url.path.hasPrefix(library.rootURL.standardizedFileURL.path + "/"),
              LibraryStore.pageExtensions.contains(url.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: url.path) else { return false }
        state.move(url, to: notebook.url)
        return true
    }

    // MARK: Trash confirmation

    private var trashPrompt: Binding<Bool> {
        Binding { state.pendingTrash != nil } set: { if !$0 { state.pendingTrash = nil } }
    }

    private var trashTitle: String {
        guard let url = state.pendingTrash else { return "" }
        if let nb = library.notebooks.first(where: { $0.url == url }) { return "Move “\(nb.name)” to the Trash?" }
        let title = library.pages[url.deletingLastPathComponent().standardizedFileURL]?.first { $0.url == url }?.title
        return "Move “\(title ?? url.deletingPathExtension().lastPathComponent)” to the Trash?"
    }

    private func trashMessage(_ url: URL) -> String {
        if let nb = library.notebooks.first(where: { $0.url == url }) {
            let pages = nb.pageCount == 1 ? "its page" : "its \(nb.pageCount) pages"
            return nb.pageCount == 0 ? "You can put it back from the Trash in Finder." : "The notebook and \(pages) will go to the Trash. You can put them back from the Trash in Finder."
        }
        return "You can put it back from the Trash in Finder."
    }

    // MARK: Ordering

    /// `sorted`, but with pages already on screen kept where they were (following
    /// renames); new pages go where the sort puts them.
    static func stableOrder<Key: Hashable>(previous: [Key], sorted: [Key], renames: [Key: Key] = [:]) -> [Key] {
        let present = Set(sorted)
        var result: [Key] = []
        var used = Set<Key>()
        for var url in previous {
            var hops = 0
            while !present.contains(url), let next = renames[url], hops < 16 { url = next; hops += 1 }
            if present.contains(url), used.insert(url).inserted { result.append(url) }
        }
        for (index, url) in sorted.enumerated() where !used.contains(url) {
            result.insert(url, at: min(index, result.count))
            used.insert(url)
        }
        return result
    }
}

// MARK: - The foot of the sidebar's lists

/// Where the sidebar's lists meet the bar at its foot (New Page, Sort, the tag dots): they end at
/// its hairline, fading out over the last few points above it.
enum SidebarListEdge {
    static let fade: CGFloat = 16
}

extension View {
    /// Fades the lowest `SidebarListEdge.fade` points of a sidebar list out, down to the bar below it.
    func fadingIntoSidebarBar() -> some View {
        mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: SidebarListEdge.fade)
            }
        }
    }
}

// MARK: - Page groups and dragging

/// A notebook's pages as the sidebar lists them: the pinned ones, then the rest.
struct PageGroups {
    var pinned: [PageInfo]
    var rest: [PageInfo]

    var all: [PageInfo] { pinned + rest }
    var isEmpty: Bool { pinned.isEmpty && rest.isEmpty }

    enum Item: Identifiable {
        case page(PageInfo, pinned: Bool)
        case hairline

        var id: String {
            switch self {
            case .page(let page, _): page.path
            case .hairline: "pinned-hairline"
            }
        }
    }

    struct Placed: Identifiable {
        let item: Item
        let index: Int
        let id: String
    }

    func placed() -> [Placed] {
        items(hairline: !pinned.isEmpty && !rest.isEmpty).enumerated().map { Placed(item: $1, index: $0, id: $1.id) }
    }

    /// The rows in order, with the hairline between the groups when asked for.
    func items(hairline: Bool) -> [Item] {
        pinned.map { .page($0, pinned: true) } + (hairline ? [.hairline] : []) + rest.map { .page($0, pinned: false) }
    }
}

/// Geometry reports never invalidate the sidebar. Only the minimum-height modifier observes the viewport fit.
final class RowFrames {
    var rows: [URL: CGRect] = [:]
    var hairline: CGRect?
}

final class ListFit: ObservableObject {
    @Published var height: CGFloat = 0
}

private struct AtLeastAsTall: ViewModifier {
    @ObservedObject var fit: ListFit

    func body(content: Content) -> some View {
        content.frame(minHeight: fit.height, alignment: .top)
    }
}

/// Where the page list sits in its scroll view, kept without redrawing the sidebar as it scrolls.
final class ListViewport {
    struct Scroll: Equatable {
        var offset: CGFloat
        /// The part of the content that shows (between the scroll view's insets), in its coordinates.
        var visibleTop: CGFloat
        var visibleHeight: CGFloat
        var minOffset: CGFloat
        var maxOffset: CGFloat
    }
    var scroll: Scroll?
    /// The list's top in the scrolled content (below the notebook list when that's open).
    var listTop: CGFloat = 0
}

/// A page dragged over the page list, and where it would land (nil until that's known).
struct PageListDrag: Equatable {
    var page: URL
    var target: PageReorder.Target?
}

/// Only the rows observe the gap. Geometry and drop callbacks read the drag without subscribing.
@Observable @MainActor
final class RowState {
    private(set) var dragging = false
    private(set) var shift: Shift?
    @ObservationIgnored private(set) var drag: PageListDrag?
    @ObservationIgnored private var cached: RowPlaces?

    struct Shift: Equatable {
        let source, gapAt: Int
        let gap, own: CGFloat

        func offset(_ index: Int) -> CGFloat {
            if index == source { return own }
            let position = index > source ? index - 1 : index
            return (index > source ? -gap : 0) + (position >= gapAt ? gap : 0)
        }
    }

    func places(_ lists: PageListModel.Lists, frames: RowFrames) -> RowPlaces {
        if let cached, cached.stamp == lists.stamp { return cached }
        let places = RowPlaces(lists, frames: frames)
        cached = places
        return places
    }

    func setDrag(_ new: PageListDrag?, _ lists: PageListModel.Lists, frames: RowFrames) {
        guard let new else { clear(); return }
        let places = places(lists, frames: frames)
        guard let offset = new.target.flatMap({ places.shift(for: new.page, target: $0) }) else {
            clear()
            return
        }
        drag = new
        shift = offset
        if !dragging { dragging = true }
    }

    func clear() {
        drag = nil
        shift = nil
        if dragging { dragging = false }
        cached = nil
    }
}

/// Every row's top, and which rows are whose: what a drag over the list asks about.
@MainActor final class RowPlaces {
    let stamp: Int
    private var index: [URL: Int] = [:]
    private var tops: [CGFloat] = [], heights: [CGFloat] = []
    private let pinned: Int, line: Int?, spacing: CGFloat = 1

    init(_ lists: PageListModel.Lists, frames: RowFrames) {
        stamp = lists.stamp
        pinned = lists.shown.pinned.count
        line = lists.shown.pinned.isEmpty || lists.shown.rest.isEmpty ? nil : pinned
        var y: CGFloat = 0
        index.reserveCapacity(lists.items.count)
        for (i, placed) in lists.items.enumerated() {
            let h: CGFloat
            switch placed.item {
            case .page(let page, _): h = frames.rows[page.url]?.height ?? 30; index[page.url] = i
            case .hairline: h = frames.hairline?.height ?? 9
            }
            tops.append(y)
            heights.append(h)
            y += h + spacing
        }
    }

    /// The same answer as `PageReorder.target`, found by halving.
    func target(for page: URL, at y: CGFloat) -> PageReorder.Target? {
        guard let source = index[page] else { return nil }
        func center(_ i: Int) -> CGFloat { tops[i] + heights[i] / 2 }
        let inPinned = line.map { y < center($0) } ?? (source < pinned)
        let lo = inPinned ? 0 : (line.map { $0 + 1 } ?? pinned), hi = inPinned ? pinned : tops.count
        var a = lo, b = hi
        while a < b {
            let mid = (a + b) / 2
            if center(mid) < y { a = mid + 1 } else { b = mid }
        }
        let own = source >= lo && source < hi && center(source) < y ? 1 : 0
        return .init(pinned: inPinned, index: a - lo - own)
    }

    /// The same offsets as `PageReorder.offsets`, as one rule for every row.
    func shift(for page: URL, target: PageReorder.Target) -> RowState.Shift? {
        guard let source = index[page] else { return nil }
        let gap = heights[source] + spacing, others = tops.count - 1
        let pinnedOthers = pinned - (source < pinned ? 1 : 0)
        let gapAt = min(target.pinned ? min(target.index, pinnedOthers) : pinnedOthers + (line == nil ? 0 : 1) + target.index, others)
        func other(_ position: Int) -> Int { position >= source ? position + 1 : position }
        let gapTop: CGFloat
        if gapAt < others {
            let i = other(gapAt)
            gapTop = tops[i] - (i > source ? gap : 0)
        } else if others > 0 {
            let i = other(others - 1)
            gapTop = tops[i] - (i > source ? gap : 0) + heights[i] + spacing
        } else {
            gapTop = tops[source]
        }
        return .init(source: source, gapAt: gapAt, gap: gap, own: gapTop - tops[source])
    }
}

struct PageListView: View, Equatable {
    let lists: PageListModel.Lists
    let rows: RowState
    let frames: RowFrames
    let fit: ListFit
    let state: LibraryWindowState
    let selected: URL?
    let live: PageModel?
    let renaming: URL?
    let tags: PageTags
    let tint: Color
    let selectionSpace: Namespace.ID
    let autoscroll: (CGFloat) -> Void
    let commit: (URL, PageReorder.Target) -> Void
    let select: (URL) -> Void
    @State var session = 0

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.lists.stamp == b.lists.stamp && a.rows === b.rows && a.state === b.state && a.tint == b.tint
            && a.selected == b.selected && a.live === b.live && a.renaming == b.renaming && a.selectionSpace == b.selectionSpace
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            LazyVStack(spacing: 1) {
                ForEach(lists.items) { placed in
                    switch placed.item {
                    case .hairline:
                        PinnedHairline()
                            .modifier(Shifted(rows: rows, index: placed.index))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibrarySidebar.listSpace)) } action: {
                                if rows.drag == nil { frames.hairline = $0 }
                            }
                            .transition(.opacity)
                    case .page(let page, let pinned):
                        row(page, pinned: pinned, now: context.date)
                            .modifier(Shifted(rows: rows, index: placed.index))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibrarySidebar.listSpace)) } action: {
                                if rows.drag == nil { frames.rows[page.url] = $0 }
                            }
                            .transition(Motion.transition(.opacity.combined(with: .offset(y: -6))))
                    }
                }
            }
            .coordinateSpace(.named(LibrarySidebar.listSpace))
            .modifier(AtLeastAsTall(fit: fit))
            .padding(.bottom, SidebarListEdge.fade)
            .contentShape(.rect)
            .onDrop(of: [.typeLibraryItem], delegate: delegate)
        }
        .animation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.86)), value: selected)
        .animation(Motion.animation(.snappy(duration: 0.25)), value: lists.urls)
        .onChange(of: lists.stamp) {
            if let drag = rows.drag { rows.setDrag(drag, lists, frames: frames) }
        }
        .onDisappear { session += 1; rows.clear() }
    }

    private func row(_ page: PageInfo, pinned: Bool, now: Date) -> some View {
        let active = selected == page.url
        // A disappearing row can outlive the file. Only use the model the window already owns.
        return PageRow(page: page, when: CompactDate.string(for: page.modified, now: now),
                       isSelected: active, isRenaming: renaming == page.url, state: state,
                       live: active ? live : nil, tags: tags.tags(path: page.path), pinned: pinned,
                       dragging: rows.dragging, tint: tint, selectionSpace: selectionSpace) { select(page.url) }
            .equatable()
    }

    private var delegate: PageReorderDropDelegate {
        PageReorderDropDelegate(
            target: { rows.places(lists, frames: frames).target(for: $0, at: $1) },
            drag: Binding { rows.drag } set: { rows.setDrag($0, lists, frames: frames) },
            session: $session, commit: commit, autoscroll: autoscroll)
    }
}

private struct Shifted: ViewModifier {
    let rows: RowState
    let index: Int

    func body(content: Content) -> some View {
        let shift = rows.shift
        content
            .opacity(shift?.source == index ? 0 : 1)
            .offset(y: shift?.offset(index) ?? 0)
    }
}

/// The faint line between pinned pages and the rest.
private struct PinnedHairline: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}

/// Dragging a page within its notebook's list: the rows part to show where it will land, and
/// dropping it there arranges the notebook by hand. Other drags (a notebook, a page from another
/// window's notebook) pass over without effect.
private struct PageReorderDropDelegate: DropDelegate {
    let target: (URL, CGFloat) -> PageReorder.Target?
    @Binding var drag: PageListDrag?
    @Binding var session: Int
    let commit: (URL, PageReorder.Target) -> Void
    let autoscroll: (CGFloat) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.typeLibraryItem]) }

    func dropEntered(info: DropInfo) {
        session += 1
        let entered = session
        // The page noted as the drag started opens the gap at once; the drag's own data confirms it.
        if let page = LibraryDrag.page {
            move(page, to: info.location.y)
        }
        let y = info.location.y
        for provider in info.itemProviders(for: [.typeLibraryItem]).prefix(1) {
            _ = provider.loadTransferable(type: LibraryItem.self) { result in
                let url = try? result.get().url
                DispatchQueue.main.async {
                    // Only while the same drag is still over the list.
                    guard session == entered else { return }
                    confirm(url, at: y)
                }
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // Anything else dragged over the list (a notebook, say) has nowhere to go here.
        guard let page = drag?.page else { return DropProposal(operation: .cancel) }
        autoscroll(info.location.y)
        move(page, to: info.location.y)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        session += 1
        withAnimation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.84))) { drag = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        session += 1
        guard let current = drag else { return false }
        guard let target = target(current.page, info.location.y) else {
            drag = nil
            return false
        }
        withAnimation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.84))) {
            commit(current.page, target)
            drag = nil
        }
        return true
    }

    private func move(_ page: URL, to y: CGFloat) {
        guard let target = target(page, y) else { return }
        guard drag?.page != page || drag?.target != target else { return }
        withAnimation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.84))) {
            drag = PageListDrag(page: page, target: target)
        }
    }

    /// The drag's data arrived: the page it carries is the one being dragged (or, when it isn't
    /// one of this list's pages, nothing here is). Data that couldn't be read leaves the page
    /// noted as the drag started.
    private func confirm(_ url: URL?, at y: CGFloat) {
        guard let url else { return }
        guard target(url, y) != nil else {
            if drag != nil { withAnimation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.84))) { drag = nil } }
            return
        }
        if drag?.page != url { move(url, to: y) }
    }
}

// MARK: - Rows

private struct NotebookRow: View {
    let notebook: Notebook
    @ObservedObject var state: LibraryWindowState
    let tint: Color
    let onDrop: (LibraryItem) -> Bool
    @State private var hovering = false
    @State private var targeted = false
    @Environment(\.sidebarHoverHeld) private var hoverHeld

    private var isCurrent: Bool { state.notebook == notebook.url }
    private var isRenaming: Bool { state.renaming == notebook.url }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: targeted ? "book.fill" : "book.closed")
                .foregroundStyle(targeted ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                .frame(width: 18)
                .contentTransition(.symbolEffect(.replace))
            if isRenaming {
                InlineNameField(initial: notebook.name, placeholder: "Notebook name", tint: tint) { name in
                    state.rename(notebook.url, to: name, isNotebook: true)
                } cancel: {
                    state.renaming = nil
                }
            } else {
                Text(notebook.name)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("\(notebook.pageCount)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .opacity(isCurrent ? 1 : 0)
                    .frame(width: 12)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isRenaming ? 4 : 0)
        .frame(minHeight: 30)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(targeted ? 0.16 : hovering && !hoverHeld && !isRenaming ? 0.06 : 0))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(targeted ? 0.35 : 0), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .onTapGesture { choose() }
        .pointerStyle(.link)
        .simultaneousGesture(TapGesture(count: 2).onEnded { state.renaming = notebook.url })
        .draggable(LibraryDrag.item(forNotebook: notebook.url)) {
            Label(notebook.name, systemImage: "book.closed").padding(6)
        }
        .dropDestination(for: LibraryItem.self) { items, _ in
            items.reduce(false) { onDrop($1) || $0 }
        } isTargeted: { t in
            withAnimation(.easeOut(duration: 0.15)) { targeted = t }
        }
        .contextMenu {
            Button("New Page") { state.notebook = notebook.url; state.newPage() }
            Button("Rename") { state.renaming = notebook.url }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([notebook.url]) }
            Button("Copy Path") { copyPath(of: notebook.url) }
            Divider()
            Button("Move to Trash…", role: .destructive) { state.pendingTrash = notebook.url }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    private func choose() {
        guard !isRenaming else { return }
        if !isCurrent { state.notebook = notebook.url }
        withAnimation(LibrarySidebar.spring) {
            state.notebookListOpen = false
            state.creatingNotebook = false
        }
    }
}

private struct PageRow: View, Equatable {
    let page: PageInfo
    let when: String
    let isSelected: Bool
    let isRenaming: Bool
    let state: LibraryWindowState
    /// The open page's model, so its name follows the heading as you type.
    let live: PageModel?
    let tags: [PageTag]
    /// Pinned to the top of its notebook: a pin shows where the date would be.
    let pinned: Bool
    /// A page is being dragged over the list: rows slide under the pointer, so none lights up.
    var dragging = false
    let tint: Color
    let selectionSpace: Namespace.ID
    let select: () -> Void
    @State private var hovering = false
    @Environment(\.sidebarHoverHeld) private var hoverHeld

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.page == b.page && a.when == b.when && a.isSelected == b.isSelected && a.isRenaming == b.isRenaming
            && a.state === b.state && a.live === b.live && a.tags == b.tags && a.pinned == b.pinned
            && a.dragging == b.dragging && a.tint == b.tint && a.selectionSpace == b.selectionSpace
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if isRenaming {
                InlineNameField(initial: live?.title ?? page.title, placeholder: "Page title", tint: tint) { name in
                    state.rename(page.url, to: name, isNotebook: false)
                } cancel: {
                    state.renaming = nil
                }
            } else {
                Group {
                    if let live { LiveTitle(page: live) } else { Text(page.title) }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                if !tags.isEmpty {
                    TagDots(tags: tags)
                        .alignmentGuide(.firstTextBaseline) { $0.height }
                }
                Spacer(minLength: 6)
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help("Pinned · " + page.modified.formatted(date: .complete, time: .shortened))
                        .accessibilityLabel("Pinned")
                        .transition(Motion.transition(.opacity.combined(with: .scale(scale: 0.6))))
                } else {
                    Text(when)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .help(page.modified.formatted(date: .complete, time: .shortened))
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isRenaming ? 4 : 0)
        .frame(minHeight: 30)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(hovering && !dragging && !hoverHeld && !isSelected && !isRenaming ? 0.06 : 0))
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.11))
                        .matchedGeometryEffect(id: "selection", in: selectionSpace)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .onTapGesture { if !isRenaming { select() } }
        .pointerStyle(isRenaming ? nil : .link)
        .simultaneousGesture(TapGesture(count: 2).onEnded { state.renaming = page.url })
        .draggable(LibraryDrag.item(forPage: page.url)) {
            Label(page.title, systemImage: "doc.text").padding(6)
        }
        .contextMenu { PageMenu(url: page.url, state: state) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct PageMenu: View {
    let url: URL
    @ObservedObject var state: LibraryWindowState
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var arrangement = PageArrangement.shared
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Button(arrangement.isPinned(url) ? "Unpin Page" : "Pin Page") {
            withAnimation(Motion.animation(.snappy(duration: 0.25))) { arrangement.togglePin(url) }
        }
        Divider()
        Button("Rename") { state.renaming = url }
        Menu("Move To") {
            ForEach(settings.ordered(library.notebooks).filter { $0.url != url.deletingLastPathComponent().standardizedFileURL }) { nb in
                Button(nb.name) { state.move(url, to: nb.url) }
            }
        }
        Button("Duplicate") { state.duplicate(url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Copy Path") { copyPath(of: url) }
        Divider()
        PageTagPalette(url: url)
        Divider()
        Button("Move to Trash…", role: .destructive) { state.pendingTrash = url }
    }
}

/// Puts a file's full path on the clipboard as text, like Finder's Copy as Pathname.
@MainActor
func copyPath(of url: URL, to pasteboard: NSPasteboard = .general) {
    pasteboard.clearContents()
    pasteboard.setString(url.standardizedFileURL.path, forType: .string)
}

/// The open page's name, updated live from its first heading.
private struct LiveTitle: View {
    @ObservedObject var page: PageModel
    var body: some View { Text(page.title) }
}

// MARK: - Inline name field

/// Renames (or names) a notebook or page in place: Return saves, Esc cancels,
/// clicking away saves. An empty or unchanged name changes nothing.
/// The field's text sits exactly where the name it replaces was.
struct InlineNameField: View {
    let initial: String
    let placeholder: String
    let tint: Color
    let commit: (String) -> Void
    let cancel: () -> Void
    @State private var draft = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tint.opacity(0.07))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(tint.opacity(focused ? 0.38 : 0.2), lineWidth: 1)
            }
            .padding(.horizontal, -6)
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: focused) { _, isFocused in if !isFocused { finish(save: true) } }
            .onAppear {
                draft = initial
                DispatchQueue.main.async { focused = true }
            }
    }

    private func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if save, !name.isEmpty, name != initial { commit(name) } else { cancel() }
    }
}

// MARK: - Styles

/// New Page's icon and title in the sidebar's bottom bar.
struct NewPageLabel: View {
    /// How far the icon is lifted. The symbol's frame takes in the pencil's tip above the square, so
    /// centred on the title it leaves the square a point below the middle of the capitals.
    static let iconLift: CGFloat = 1

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.and.pencil")
                .frame(width: 18)
                .offset(y: -Self.iconLift)
            Text("New Page")
        }
    }
}

/// A sidebar row button: a soft, theme-tinted fill on hover and a slight press.
struct SidebarRowButtonStyle: ButtonStyle {
    var tint: Color
    var pressScale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        StyledRow(configuration: configuration, tint: tint, pressScale: pressScale)
    }

    private struct StyledRow: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let pressScale: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.sidebarHoverHeld) private var hoverHeld

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(configuration.isPressed ? 0.12 : hovering && isEnabled && !hoverHeld ? 0.06 : 0))
                }
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !Motion.reduced ? pressScale : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
                .pointerStyle(isEnabled ? .link : nil)
        }
    }
}

// MARK: - Dates

/// Short modification dates for page rows: "Now", "5m", "2h", "3d", "Nov 3", "Nov 3, 2024".
enum CompactDate {
    static func string(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if calendar.isDate(date, inSameDayAs: now) || seconds < 6 * 3600 { return "\(Int(seconds / 3600))h" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 7 { return "\(max(days, 1))d" }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
