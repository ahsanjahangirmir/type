import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SlashState: Equatable {
    var anchor: Int          // location of the "/"
    var query: String = ""
    var rect: CGRect = .zero // caret rect in editor (top-left origin) coordinates
    var selection = 0
    /// Set for the Format menu: the text selection it applies to (`anchor` and `query` then mean nothing
    /// to the text; the query filters the list only).
    var format: NSRange?
    /// Format menu: top line of the selection, where the menu goes when it flips above (`rect` is the last line).
    var aboveRect: CGRect?
    /// Format menu: inline formats the whole selection already has (checkmarked), worked out once on opening.
    var active: Set<InlineFormat> = []
    /// Format menu: everything typed since the "/" (the query leaves out a leading space), which
    /// replaces the selection if the typing turns out not to be for the menu.
    var typed = ""
}

struct SlashCommand: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let keywords: [String]
    /// Format menu: key equivalent shown beside the title, and the inline format whose active state gets a checkmark.
    var shortcut: String? = nil
    var format: InlineFormat? = nil
    let run: (EditorController, NSRange) -> Void
}

/// Per-window bridge between SwiftUI (toolbar, menus, overlays) and the text view.
struct EditorViewState {
    var selection: NSRange
    var scrollY: CGFloat
    /// Folds and zoom (see TypeTextView+Outline).
    var outline = OutlineViewState()
    /// Each board's collapsed columns and folded cards, in page order.
    var boards: [BoardMemory] = []
    /// The diagram editor left open on this page, with its code as typed.
    var diagramEditor: DiagramEditorState?
}

@MainActor
final class EditorController: ObservableObject {
    weak var textView: TypeTextView?

    @Published var stats = DocumentStats()
    private(set) var rollsWordCount = false
    private var awaitingInitialCount = true
    @Published var outline: [OutlineItem] = []
    @Published var slash: SlashState?
    @Published var chromeVisible = true
    @Published var currentHeading: OutlineItem?
    /// The library search shown on the page (see EditorController+Tooling).
    @Published var searchQuery = ""
    /// The floating format bar over the selection, when it shows.
    @Published var formatBar: FormatBarState?
    /// The headings down to the section the page is zoomed into, outermost first; empty when the whole page shows.
    @Published var zoomTrail: [OutlineItem] = []
    /// The diagram editor, while it is open (see EditorController+Diagrams).
    @Published var diagramEditor: DiagramEditorState?
    /// The code in the open diagram editor as typed so far (kept with the page when the window leaves it).
    var diagramDraft: String?

    /// Where the page is scrolled to, and where its headings and search matches fall.
    let rail = EditorScrollRail()
    /// Page links, backlinks and Back/Forward for this editor (see EditorNavigation).
    lazy var navigation = EditorNavigation(controller: self)
    var formatBarTask: Task<Void, Never>?
    var formatBarActing = false
    var findQuery = ""
    var findFieldObserver: NSObjectProtocol?
    var findMarksTask: Task<Void, Never>?
    /// A search result was opened: go to its first match once its page has loaded.
    var revealSearchPending = false

    var fileURL: URL?
    var title: String { fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    private var analysisTask: Task<Void, Never>?
    /// Closes the Format menu when the editor scrolls away from the selection it was opened on.
    var formatScrollObserver: NSObjectProtocol?
    private var chrome = ChromeVisibility()

    init() {
        rail.onScroll = { [weak self] in self?.editorScrolled() }
    }

    // MARK: Activity

    /// Hides the chrome on a keystroke (once; repeated keys don't re-run the animation).
    func userTyped() {
        hideFormatBar()
        guard AppSettings.shared.autoHideChrome else { return }
        guard chrome.hide(at: ProcessInfo.processInfo.systemUptime) else { return }
        withAnimation(.smooth(duration: 0.35)) { chromeVisible = false }
    }

    /// Shows the chrome only for real pointer movement (see `ChromeVisibility`).
    /// Reads the screen position, so it is safe to call from hover and mouse-move
    /// callbacks that fire while the content shifts under a still pointer.
    func mouseMoved() {
        guard chrome.pointerMoved(to: NSEvent.mouseLocation, at: ProcessInfo.processInfo.systemUptime) else { return }
        withAnimation(.smooth(duration: 0.25)) { chromeVisible = true }
    }

    // MARK: Analysis

    func documentWillLoad() {
        analysisTask?.cancel()
        awaitingInitialCount = true
    }

    func scheduleAnalysis(_ text: String) {
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let zoom = self?.textView?.zoomedRange
            let result = await Task.detached(priority: .utility) { EditorController.analyze(text, zoom: zoom) }.value
            guard !Task.isCancelled, let self else { return }
            // Only a completed analysis consumes the first count, even if typing cancelled the load's analysis.
            self.rollsWordCount = !self.awaitingInitialCount
            self.awaitingInitialCount = false
            if self.stats != result.0 { self.stats = result.0 }
            if self.outline != result.1 { self.outline = result.1 }
            self.rail.setHeadings(self.outline)
            self.updateCurrentHeading()
            self.refreshZoomTrail()
        }
    }

    func updateCurrentHeading() {
        guard let tv = textView else { return }
        let loc = tv.selectedRange().location
        let h = outline.last { $0.location <= loc }
        if h != currentHeading { currentHeading = h }
    }

    // MARK: Formatting

    func bold() { textView?.toggleFormat(.bold) }
    func italic() { textView?.toggleFormat(.italic) }
    func strikethrough() { textView?.toggleFormat(.strike) }
    func highlight() { textView?.toggleFormat(.highlight) }
    func inlineCode() { textView?.toggleFormat(.code) }
    func heading(_ level: Int) {
        if level == 0 { textView?.setLinePrefix("", kind: .heading) }
        else { textView?.setLinePrefix(String(repeating: "#", count: level) + " ", kind: .heading) }
    }
    func bulletList() { textView?.setLinePrefix("- ", kind: .list) }
    func numberedList() { textView?.setLinePrefix("1. ", kind: .numbered) }
    func taskList() { textView?.setLinePrefix("- [ ] ", kind: .task) }
    func quote() { textView?.setLinePrefix("> ", kind: .quote) }

    var linkPopover: NSPopover?

    /// ⌘K: a small popover to add, edit or remove the link at the selection.
    func link() {
        guard let tv = textView, tv.window != nil else { return }
        hideFormatBar()
        linkPopover?.close()
        let target = tv.linkTarget()
        let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clipURL = clipboard.flatMap { URL(string: $0) }?.scheme?.hasPrefix("http") == true ? clipboard : nil
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let finish: () -> Void = { [weak popover, weak tv] in
            popover?.close()
            if let tv { tv.window?.makeFirstResponder(tv) }
        }
        let editor = LinkEditorView(
            label: target.label, url: target.isExisting ? target.url : (clipURL ?? ""),
            needsLabel: target.label.isEmpty, isExisting: target.isExisting,
            onApply: { [weak tv] label, url in finish(); tv?.applyLink(target, label: label, url: url) },
            onRemove: { [weak tv] in finish(); tv?.removeLink(target) },
            onCancel: finish)
        let host = NSHostingController(rootView: editor)
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.show(relativeTo: tv.firstLineRect(for: target.range).insetBy(dx: 0, dy: -2), of: tv, preferredEdge: .maxY)
        linkPopover = popover
    }

    func comment() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        // On a comment, Insert Comment takes it off rather than putting one inside another.
        if let c = tv.comment(holding: sel.location), NSMaxRange(sel) <= NSMaxRange(c) - 3 {
            tv.uncomment(c, selection: sel)
            return
        }
        let touched = tv.comments(touching: sel)
        if !touched.isEmpty {
            tv.uncomment(touched, selection: sel)
            return
        }
        if sel.length > 0 {
            let inner = (tv.string as NSString).substring(with: sel)
            tv.replace(sel, with: "<!-- \(inner) -->", caret: nil, select: NSRange(location: sel.location + 5, length: (inner as NSString).length))
        } else {
            tv.replace(sel, with: "<!--  -->", caret: sel.location + 5)
        }
    }

    /// Insert Code Block. In a table, the cell's text becomes inline code instead (a fenced block
    /// there would split the table): see `TypeTextView.codeInTable`.
    func codeBlock() {
        guard let tv = textView, !tv.codeInTable() else { return }
        tv.insertSnippet("```\n\n```\n", caretOffset: 4)
    }
    func divider() { textView?.insertSnippet("\n---\n") }
    static let tableSnippet = "|  |  |  |\n| --- | --- | --- |\n|  |  |  |"
    func table() {
        textView?.insertSnippet(Self.tableSnippet + "\n", caretOffset: 2)
    }
    func insertDate() {
        let f = DateFormatter()
        f.dateStyle = .long
        textView?.insertText(f.string(from: .now), replacementRange: textView?.selectedRange() ?? NSRange(location: 0, length: 0))
    }

    func insertImage() {
        guard let tv = textView, let window = tv.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let tv = self.textView else { return }
            let pb = NSPasteboard(name: NSPasteboard.Name("TypeImagePick-\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects(panel.urls as [NSURL])
            if let saved = self.saveImages(from: pb) { tv.insertImages(saved) }
            pb.releaseGlobally()
        }
    }

    /// True for pages inside the notebook library (images go to the notebook's `.assets`).
    var inLibrary = false
    /// Caret and scroll position per document shown in this window, so they
    /// survive switching pages and rebuilding the editor.
    var viewStates: [AnyHashable: EditorViewState] = [:]
    /// Notified when a page or notebook moves so the active editor's `stateKey` follows it.
    var onRelocateViewState: ((_ oldPath: String, _ newPath: String) -> Void)?
    /// Notified when a page or notebook is forgotten so an open editor will not re-save its state.
    var onForgetViewState: ((String) -> Void)?

    /// Moves saved view state (for a page or every page in a notebook) when its path changes.
    func relocateViewState(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path, newPath = new.standardizedFileURL.path
        guard oldPath != newPath else { return }
        let moved = viewStates.compactMap { key, state -> (AnyHashable, AnyHashable, EditorViewState)? in
            guard let url = key.base as? URL,
                  let dest = Self.relocatedURL(url, fromPath: oldPath, toPath: newPath) else { return nil }
            return (key, AnyHashable(dest), state)
        }
        for (oldKey, _, _) in moved { viewStates.removeValue(forKey: oldKey) }
        forgetViewState(for: new)
        for (_, newKey, state) in moved { viewStates[newKey] = state }
        onRelocateViewState?(oldPath, newPath)
    }

    /// Drops saved view state for a page (or every page in a notebook) at `url`.
    func forgetViewState(for url: URL) {
        let target = url.standardizedFileURL.path
        onForgetViewState?(target)
        for key in Array(viewStates.keys) {
            guard let u = key.base as? URL else { continue }
            let path = u.standardizedFileURL.path
            if path == target || path.hasPrefix(target + "/") { viewStates.removeValue(forKey: key) }
        }
    }

    nonisolated static func relocatedURL(_ url: URL, fromPath oldPath: String, toPath newPath: String) -> URL? {
        let path = url.standardizedFileURL.path
        guard path == oldPath || path.hasPrefix(oldPath + "/") else { return nil }
        return URL(fileURLWithPath: newPath + path.dropFirst(oldPath.count)).standardizedFileURL
    }

    /// Copies pasteboard images into the document's assets folder.
    func saveImages(from pb: NSPasteboard) -> [ImageStore.Saved]? {
        do {
            return try ImageStore.saveImages(from: pb, documentURL: fileURL, inLibrary: inLibrary)
        } catch {
            if let window = textView?.window { NSAlert(error: error).beginSheetModal(for: window) }
            return nil
        }
    }

    // MARK: Navigation

    func reveal(_ item: OutlineItem) {
        reveal(location: item.location, length: item.title.utf16.count + item.level + 1)
    }

    /// Puts the caret at `location`, scrolls it a quarter of the way down the window, and flashes `length` characters there.
    func reveal(location: Int, length highlight: Int) {
        guard let tv = textView else { return }
        // The outline can lag behind the text, so its offsets may be past the end.
        let length = (tv.string as NSString).length
        let location = min(max(0, location), length)
        navigation.willReveal(location)
        tv.revealOutline(NSRange(location: location, length: min(max(0, highlight), length - location)))
        tv.setSelectedRange(NSRange(location: location, length: 0))
        tv.window?.makeFirstResponder(tv)
        if let clip = tv.enclosingScrollView?.contentView {
            let caret = tv.caretRect(at: location)
            let y = max(0, caret.minY - clip.bounds.height * 0.25)
            if Motion.reduced {
                clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    ctx.allowsImplicitAnimation = true
                    clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
                }
            }
            tv.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        tv.showFindIndicator(for: NSRange(location: location, length: min(max(0, highlight), length - location)))
    }

    func showFind(replace: Bool = false) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        let item = NSMenuItem()
        item.tag = Int((replace ? NSTextFinder.Action.showReplaceInterface : .showFindInterface).rawValue)
        tv.performTextFinderAction(item)
    }

    // MARK: Slash menu

    static let slashCommands: [SlashCommand] = [
        SlashCommand(id: "h1", title: "Heading 1", subtitle: "Large section title", symbol: "textformat.size.larger", keywords: ["title", "h1"]) { c, r in c.applySlashPrefix(r, "# ", kind: .heading) },
        SlashCommand(id: "h2", title: "Heading 2", subtitle: "Medium section title", symbol: "textformat.size", keywords: ["subtitle", "h2"]) { c, r in c.applySlashPrefix(r, "## ", kind: .heading) },
        SlashCommand(id: "h3", title: "Heading 3", subtitle: "Small section title", symbol: "textformat.size.smaller", keywords: ["h3"]) { c, r in c.applySlashPrefix(r, "### ", kind: .heading) },
        SlashCommand(id: "ul", title: "Bulleted List", subtitle: "Simple bullet points", symbol: "list.bullet", keywords: ["bullet", "unordered", "ul"]) { c, r in c.applySlashPrefix(r, "- ", kind: .list) },
        SlashCommand(id: "ol", title: "Numbered List", subtitle: "Ordered steps", symbol: "list.number", keywords: ["ordered", "ol", "number"]) { c, r in c.applySlashPrefix(r, "1. ", kind: .numbered) },
        SlashCommand(id: "todo", title: "Checklist", subtitle: "Track tasks", symbol: "checklist", keywords: ["task", "todo", "check"]) { c, r in c.applySlashPrefix(r, "- [ ] ", kind: .task) },
        SlashCommand(id: "quote", title: "Quote", subtitle: "Call out a passage", symbol: "text.quote", keywords: ["blockquote", "cite"]) { c, r in c.applySlashPrefix(r, "> ", kind: .quote) },
        SlashCommand(id: "code", title: "Code Block", subtitle: "Monospaced code", symbol: "chevron.left.forwardslash.chevron.right", keywords: ["code", "pre", "snippet"]) { c, r in c.applySlash(r, "```\n\n```", caret: 4) },
        SlashCommand(id: "table", title: "Table", subtitle: "3 × 3 grid", symbol: "tablecells", keywords: ["grid", "table"]) { c, r in
            c.applySlash(r, EditorController.tableSnippet, caret: 2)
        },
        SlashCommand(id: "board", title: "Board", subtitle: "Columns of cards", symbol: "rectangle.split.3x1", keywords: ["board", "kanban", "columns", "cards"]) { c, r in c.insertBoard(r) },
        SlashCommand(id: "image", title: "Image…", subtitle: "Insert a picture", symbol: "photo", keywords: ["picture", "img", "photo"]) { c, r in c.applySlash(r, ""); c.insertImage() },
        SlashCommand(id: "diagram", title: "Diagram", subtitle: "Flowcharts, sequences, mind maps", symbol: "point.3.connected.trianglepath.dotted",
                     keywords: ["mermaid", "flowchart", "chart", "graph", "sequence", "diagram"]) { c, r in
            c.applySlash(r, "")
            c.newDiagram(at: r.location)
        },
        SlashCommand(id: "hr", title: "Divider", subtitle: "Separate sections", symbol: "minus", keywords: ["rule", "hr", "line", "separator"]) { c, r in c.applySlash(r, "---\n") },
        SlashCommand(id: "comment", title: "Comment", subtitle: "Private note, not counted", symbol: "text.bubble", keywords: ["note", "comment"]) { c, r in c.applySlash(r, "<!--  -->", caret: 5) },
        SlashCommand(id: "date", title: "Today’s Date", subtitle: "Insert the current date", symbol: "calendar", keywords: ["date", "today", "time"]) { c, r in
            let f = DateFormatter(); f.dateStyle = .long
            c.applySlash(r, f.string(from: .now))
        },
    ]

    var filteredSlashCommands: [SlashCommand] {
        filteredCommands(slash?.format != nil ? Self.formatCommands : Self.slashCommands, query: slash?.query ?? "")
    }

    func filteredCommands(_ all: [SlashCommand], query: String) -> [SlashCommand] {
        let q = query.lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.lowercased().contains(q) || $0.keywords.contains { $0.hasPrefix(q) } }
    }

    func beginSlash(at location: Int) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        hideFormatBar()
        var state = SlashState(anchor: location)
        state.rect = rectInEditor(tv.caretRect(at: location), tv: tv, scroll: scroll)
        withAnimation(.snappy(duration: 0.2)) { slash = state }
    }

    func updateSlash() {
        guard var state = slash, let tv = textView else { return }
        if let selection = state.format {
            if tv.selectedRange() != selection { cancelSlash() }
            return
        }
        let ns = tv.string as NSString
        let caret = tv.selectedRange().location
        guard state.anchor < ns.length, ns.character(at: state.anchor) == 47 /* "/" */, caret > state.anchor else { cancelSlash(); return }
        let query = ns.substring(with: NSRange(location: state.anchor + 1, length: caret - state.anchor - 1))
        if query.contains(where: { $0.isWhitespace }) || query.count > 20 { cancelSlash(); return }
        state.query = query
        let count = filteredCommands(Self.slashCommands, query: query).count
        if count == 0 && query.count > 3 { cancelSlash(); return }
        state.selection = min(state.selection, max(0, count - 1))
        slash = state
    }

    func cancelSlash() {
        if slash != nil { withAnimation(.snappy(duration: 0.15)) { slash = nil } }
    }

    func handleSlashKey(_ selector: Selector) -> Bool {
        guard var state = slash else { return false }
        if state.format != nil, NSStringFromSelector(selector).hasPrefix("delete") { return backspaceInFormatMenu() }
        let items = filteredSlashCommands
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            state.selection = items.isEmpty ? 0 : (state.selection + 1) % items.count
            slash = state
            return true
        case #selector(NSResponder.moveUp(_:)):
            state.selection = items.isEmpty ? 0 : (state.selection - 1 + items.count) % items.count
            slash = state
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if state.format != nil, items.isEmpty { NSSound.beep(); return true }
            guard !items.isEmpty else { cancelSlash(); return false }
            runSlash(items[state.selection])
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelSlash()
            return true
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            cancelSlash()
            return false
        default:
            // Any other command (selection moves, ⌘A...) leaves the Format menu; the selection stays as the command leaves it.
            if state.format != nil { cancelSlash() }
            return false
        }
    }

    func runSlash(_ command: SlashCommand) {
        guard let state = slash, let tv = textView else { return }
        if state.format != nil {
            slash = nil
            tv.window?.makeFirstResponder(tv)
            command.run(self, tv.selectedRange())
            return
        }
        let caret = tv.selectedRange().location
        let range = NSRange(location: state.anchor, length: max(1, caret - state.anchor))
        slash = nil
        command.run(self, range)
    }

    /// A line style from the slash menu: on a list item's line (after its bullet) it is the Format
    /// menu's for the line, without turning off a style the line already has; elsewhere, its prefix.
    fileprivate func applySlashPrefix(_ range: NSRange, _ prefix: String, kind: TypeTextView.LinePrefixKind) {
        guard let tv = textView else { return }
        guard tv.blockPlaceUnderItem(for: range) != nil else { return applySlash(range, prefix) }
        tv.replace(range, with: "", caret: range.location)
        let ns = tv.string as NSString
        let line = ns.substring(with: tv.contentLineRange(at: range.location))
        let marker = MDPattern.list.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        let numbered = marker.map { (line as NSString).substring(with: $0.range(at: 2)).first?.isNumber == true }
        let boxed = marker.map { $0.range(at: 3).location != NSNotFound } ?? false
        let has: Bool = switch kind {
        case .list: numbered == false && !boxed
        case .task: boxed
        case .numbered: numbered == true
        case .heading, .quote: false
        }
        if !has { tv.setLinePrefix(prefix, kind: kind) }
    }

    fileprivate func applySlash(_ range: NSRange, _ text: String, caret: Int? = nil) {
        guard let tv = textView else { return }
        // A block asked for on a list item's line goes under the item, nested; the line keeps its text.
        if text.contains("\n"), tv.insertBlockUnderItem(text, caret: caret, replacing: range) { return }
        // A block written where the line's indentation is hidden (in a zoomed item, under an item) stays there whole.
        let block = tv.indentedTemplate(text, at: range.location, caret: caret ?? (text as NSString).length)
        tv.replace(range, with: block.text, caret: range.location + block.caret)
    }

    func rectInEditor(_ r: NSRect, tv: NSTextView, scroll: NSScrollView) -> CGRect {
        let inScroll = tv.convert(r, to: scroll)
        let y = scroll.isFlipped ? inScroll.minY : scroll.bounds.height - inScroll.maxY
        return CGRect(x: inScroll.minX, y: y, width: inScroll.width, height: inScroll.height)
    }

    // MARK: Export & print

    func export(_ format: ExportFormat, fontChoice: FontChoice, customFamily: String) {
        guard let tv = textView, let window = tv.window else { return }
        Exporter.export(markdown: tv.string, title: title, baseURL: fileURL?.deletingLastPathComponent(), format: format,
                        fontChoice: fontChoice, customFamily: customFamily, window: window)
    }

    func printDocument(fontChoice: FontChoice, customFamily: String) {
        guard let tv = textView else { return }
        Exporter.print(markdown: tv.string, title: title, baseURL: fileURL?.deletingLastPathComponent(),
                       fontChoice: fontChoice, customFamily: customFamily, window: tv.window)
    }
}
