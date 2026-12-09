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

// MARK: - Sidebar

/// The library sidebar: a collapsible notebook switcher at the top, the current
/// notebook's pages below it, and New Page pinned to the bottom.
struct LibrarySidebar: View {
    @ObservedObject var state: LibraryWindowState
    @ObservedObject private var search: LibrarySearchModel
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var pageTags = PageTags.shared
    @EnvironmentObject private var settings: AppSettings
    @Namespace private var selectionSpace
    /// The page order shown while you stay in a notebook, so a page you edit doesn't jump to the top.
    @State private var order: [URL] = []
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

    /// The current notebook's pages: in sort order when you arrive, then kept in place.
    private var pages: [PageInfo] {
        let sorted = library.pages(in: state.notebook, sort: settings.pageSort)
        let byURL = Dictionary(sorted.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        return Self.stableOrder(previous: order, sorted: sorted.map(\.url), renames: library.renames).compactMap { byURL[$0] }
    }

    /// The tags the current notebook's pages have (the filter above the bottom bar offers these).
    private func tagsInUse(_ pages: [PageInfo]) -> [PageTag] { pageTags.inUse(among: pages.map(\.url)) }

    /// `pages`, or only those with the tag being filtered by.
    private func filtered(_ pages: [PageInfo]) -> [PageInfo] { Self.filter(pages, by: state.tagFilter, tags: pageTags) }

    static func filter(_ pages: [PageInfo], by tag: PageTag?, tags: PageTags) -> [PageInfo] {
        guard let tag else { return pages }
        return pages.filter { tags.has(tag, $0.url) }
    }

    var body: some View {
        let all = self.pages
        let pages = filtered(all)
        let urls = pages.map(\.url)
        let inUse = tagsInUse(all)
        VStack(spacing: 0) {
            SidebarSearchField(state: state, search: search)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            if search.isActive {
                SearchResultsList(state: state, search: search)
                    .transition(.opacity)
            } else {
                browser(pages)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: search.isActive)
        // The dots filter the page list: not while searching, nor while the notebook list covers it.
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar(tags: search.isActive || state.notebookListOpen ? [] : inUse) }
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
        .onChange(of: all.map(\.url), initial: true) { _, new in order = new }
        .onChange(of: urls, initial: true) { _, new in state.pageOrder = new }
        // A filter whose tag no page here has any more would leave the list empty with nothing to undo it.
        .onChange(of: inUse) { _, tags in
            if let tag = state.tagFilter, !tags.contains(tag) { state.tagFilter = nil }
        }
        .onChange(of: state.notebook) {
            order = []
            state.tagFilter = nil
        }
        .onChange(of: settings.pageSort) { order = [] }
        .confirmationDialog(trashTitle, isPresented: trashPrompt, titleVisibility: .visible, presenting: state.pendingTrash) { url in
            Button("Move to Trash", role: .destructive) { state.confirmTrash(url) }
            Button("Cancel", role: .cancel) { state.pendingTrash = nil }
        } message: { url in
            Text(trashMessage(url))
        }
    }

    /// The notebook switcher and the current notebook's pages (shown when not searching).
    private func browser(_ pages: [PageInfo]) -> some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 0) {
                    if state.notebookListOpen {
                        notebookPanel
                            .transition(Motion.transition(.asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -8)),
                                removal: .opacity.combined(with: .offset(y: -4)))))
                    }
                    pageList(pages)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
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

    @ViewBuilder
    private func pageList(_ pages: [PageInfo]) -> some View {
        if state.notebook == nil {
            EmptyView()
        } else if pages.isEmpty {
            VStack(spacing: 4) {
                Text("No pages yet").foregroundStyle(.secondary)
                Text("Press ⌘N or use New Page below.").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
            .transition(.opacity)
        } else {
            // Ticks once a minute so the "5m", "2h" dates stay current.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                LazyVStack(spacing: 1) {
                    ForEach(pages) { page in
                        PageRow(page: page, now: context.date, state: state,
                                live: page.url == state.page ? state.model : nil, tags: pageTags.tags(for: page.url),
                                tint: settings.theme.tint, selectionSpace: selectionSpace) {
                            let editorOpens = state.model == nil
                            state.page = page.url
                            listFocused = true
                            // A page opening where none was builds the editor, which takes the keyboard.
                            if editorOpens { state.pageListFocusRequest += 1 }
                        }
                        .transition(Motion.transition(.opacity.combined(with: .offset(y: -6))))
                    }
                }
            }
            .animation(Motion.animation(.spring(response: 0.3, dampingFraction: 0.86)), value: state.page)
            .animation(Motion.animation(.snappy(duration: 0.25)), value: pages.map(\.url))
        }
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
                PopUpMenu.show(title: "Sort Pages By", PageSort.allCases.map { sort in
                    PopUpMenu.Choice(title: sort.label, isOn: settings.pageSort == sort) { settings.pageSort = sort }
                })
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
            .help("Sort Pages")
            .accessibilityLabel("Sort Pages")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(alignment: .top) { Divider().padding(.horizontal, 8) }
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
    static func stableOrder(previous: [URL], sorted: [URL], renames: [URL: URL] = [:]) -> [URL] {
        let present = Set(sorted)
        var result: [URL] = []
        var used = Set<URL>()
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

// MARK: - Rows

private struct NotebookRow: View {
    let notebook: Notebook
    @ObservedObject var state: LibraryWindowState
    let tint: Color
    let onDrop: (LibraryItem) -> Bool
    @State private var hovering = false
    @State private var targeted = false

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
                .fill(tint.opacity(targeted ? 0.16 : hovering && !isRenaming ? 0.06 : 0))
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
        .draggable(LibraryItem(path: notebook.url.path)) {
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

private struct PageRow: View {
    let page: PageInfo
    let now: Date
    @ObservedObject var state: LibraryWindowState
    /// The open page's model, so its name follows the heading as you type.
    let live: PageModel?
    let tags: [PageTag]
    let tint: Color
    let selectionSpace: Namespace.ID
    let select: () -> Void
    @State private var hovering = false

    private var isSelected: Bool { state.page == page.url }
    private var isRenaming: Bool { state.renaming == page.url }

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
                Text(CompactDate.string(for: page.modified, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .help(page.modified.formatted(date: .complete, time: .shortened))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isRenaming ? 4 : 0)
        .frame(minHeight: 30)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(hovering && !isSelected && !isRenaming ? 0.06 : 0))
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
        .draggable(LibraryItem(path: page.url.path)) {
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
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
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

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(configuration.isPressed ? 0.12 : hovering && isEnabled ? 0.06 : 0))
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
