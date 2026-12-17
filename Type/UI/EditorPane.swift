import SwiftUI

/// Per-file writing goals, persisted by path.
enum GoalStore {
    static let key = "writingGoals"
    /// Where goals are kept (replaced in tests).
    nonisolated(unsafe) static var defaults = UserDefaults.standard
    static func goal(for url: URL?) -> Int {
        guard let url else { return 0 }
        return (defaults.dictionary(forKey: key)?[url.standardizedFileURL.path] as? Int) ?? 0
    }
    static func set(_ goal: Int, for url: URL?) {
        guard let url else { return }
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[url.standardizedFileURL.path] = goal > 0 ? goal : nil
        defaults.set(all, forKey: key)
    }
}

/// The complete writing surface: editor, slash menu, format bar, scroll rail, stats pill, goal toast,
/// glass toolbar and the floating outline card. Shared by library pages and standalone documents.
struct EditorPane: View {
    @Binding var text: String
    var page: PageModel? = nil
    var revision: Int = 0
    @ObservedObject var controller: EditorController
    let fileURL: URL?
    var undoManager: UndoManager? = nil
    /// Identifies the document shown; when it changes the editor swaps its text in place.
    var documentID: AnyHashable? = nil
    /// Stable key under which view state is kept (defaults to `documentID` when nil).
    var stateKey: AnyHashable? = nil
    var inLibrary = false
    @Binding var showOutline: Bool
    /// Library pages: a New Page button in the toolbar (standalone documents have no notebook to add to).
    var onNewPage: (() -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @State private var goal = 0
    @State private var celebration = GoalCelebration()
    @State private var showGoalToast = false
    @State private var toastHide: Task<Void, Never>?
    @State private var paneSize: CGSize = .zero
    @State private var formatBarSize: CGSize = .zero
    @State private var showFontNotice = false
    @State private var fontNoticeHide: Task<Void, Never>?

    private var chromeShown: Bool { controller.chromeVisible || !settings.autoHideChrome }

    /// How much narrower the page gets so its text stays clear of the outline card.
    private var reserve: CGFloat {
        showOutline ? OutlineLayout.trailingReserve(width: paneSize.width, textWidth: settings.textWidth.points) : 0
    }

    /// The editor's size (the pane less the room kept for the outline).
    private var editorSize: CGSize { CGSize(width: max(0, paneSize.width - reserve), height: paneSize.height) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            editor
                .padding(.trailing, reserve)
            if showOutline {
                OutlineCard(controller: controller, maxHeight: max(120, paneSize.height - OutlineLayout.top - (settings.showStats ? 72 : 24)))
                    .padding(.top, OutlineLayout.top)
                    .padding(.trailing, OutlineLayout.edge)
                    .transition(Motion.transition(.scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity)))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { paneSize = $0 }
        .animation(Motion.animation(.snappy(duration: 0.26)), value: showOutline)
        .background(settings.theme.color.ignoresSafeArea())
        .toolbar { EditorToolbar(controller: controller, showOutline: $showOutline, onNewPage: onNewPage) }
        .toolbarVisibility(chromeShown ? .visible : .hidden, for: .windowToolbar)
        // The toolbar floats over the page with no band or divider behind it, even when text scrolls under it,
        // and in full screen (where AppKit gives it a window and a strip of its own) over the page's colour.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background { FullScreenToolbarTinter(color: settings.theme.palette.page) }
        .onContinuousHover { phase in
            if case .active = phase { controller.mouseMoved() }
        }
        .animation(Motion.animation(.smooth(duration: 0.3)), value: chromeShown)
        .onAppear {
            controller.fileURL = fileURL
            controller.inLibrary = inLibrary
            goal = GoalStore.goal(for: fileURL)
            applyDebugPreview()
        }
        .onChange(of: fileURL) { _, url in
            controller.fileURL = url
            goal = GoalStore.goal(for: url)
            // `controller.stats` still describes the previous page here, so count this page's text.
            celebration.reset(goal: goal, words: goal > 0 ? DocumentAnalysis.analyze(text).0.words : 0)
            toastHide?.cancel()
            showGoalToast = false
        }
        .onChange(of: controller.stats.words) { _, words in checkGoal(words) }
        .onChange(of: settings.fontNotice?.id) { _, id in
            guard id != nil else { return }
            withAnimation(Motion.animation(.snappy)) { showFontNotice = true }
            fontNoticeHide?.cancel()
            fontNoticeHide = Task {
                try? await Task.sleep(for: .seconds(1.4))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.animation(.smooth)) { showFontNotice = false }
            }
        }
        .onChange(of: goal) { _, newGoal in
            GoalStore.set(newGoal, for: fileURL)
            celebration.reset(goal: newGoal, words: newGoal > 0 ? DocumentAnalysis.analyze(text).0.words : 0)
        }
    }

    /// The text view and everything that floats over it, in its (top-left origin) coordinates.
    private var editor: some View {
        EditorTextView(text: $text, page: page, revision: revision, config: settings.editorConfig, controller: controller,
                       baseURL: fileURL?.deletingLastPathComponent(), undoManager: undoManager,
                       documentID: documentID, stateKey: stateKey)
            // The page runs under the toolbar, as before: the toolbar floats over the text.
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) {
                ToolbarFade(rail: controller.rail, color: settings.theme.color, shown: chromeShown)
            }
            .overlay(alignment: .topTrailing) {
                SearchMatchMarks(rail: controller.rail, accent: Color(nsColor: settings.theme.palette.accent))
                    .padding(.top, chromeShown ? 56 : 12)
                    .padding(.bottom, 10)
                    .padding(.trailing, railInset)
            }
            .overlay(alignment: .trailing) { headingRail }
            .overlay(alignment: .topLeading) { zoomBreadcrumbs }
            .overlay(alignment: .topLeading) { formatBarOverlay }
            .overlay(alignment: .topLeading) { slashOverlay }
            .overlay(alignment: .topLeading) {
                PageLinkOverlays(navigation: controller.navigation, size: editorSize,
                                 bottomInset: settings.showStats ? 64 : 16, chromeShown: chromeShown)
            }
            .overlay { diagramEditorOverlay }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if let notice = settings.fontNotice, showFontNotice {
                        FontNotice(name: notice.name, token: settings.fontToken(.body))
                            .transition(Motion.transition(.move(edge: .bottom).combined(with: .opacity)))
                    }
                    if showGoalToast { GoalToast(goal: goal).transition(Motion.transition(.move(edge: .bottom).combined(with: .opacity))) }
                    if settings.showStats {
                        StatusPill(controller: controller, goal: $goal)
                            .opacity(chromeShown ? 1 : 0.55)
                    }
                }
                .padding(.bottom, 18)
            }
    }

    /// The headings as dashes in the right margin: only when the outline card is closed and the margin has room.
    @ViewBuilder
    private var headingRail: some View {
        let margin = TypeTextView.columnLayout(width: editorSize.width, textWidth: settings.textWidth.points).side
        let bottom: CGFloat = settings.showStats ? 64 : 16
        if !showOutline, margin >= 48, editorSize.height > 0 {
            HeadingRail(rail: controller.rail, ink: Color(nsColor: settings.theme.palette.ink),
                        availableHeight: min(420, editorSize.height - 52 - bottom - 32)) { mark in
                controller.reveal(location: mark.location, length: (mark.title as NSString).length + mark.level + 1)
            } onScrub: { mark in
                controller.rail.scroll(to: mark.y - controller.rail.metrics.visible * 0.3, animated: false)
            } onZoom: { mark in
                controller.zoom(into: mark.location)
            }
            .padding(.trailing, 14)
            .padding(.top, 52)
            .padding(.bottom, bottom)
            .opacity(chromeShown ? 1 : 0)
            .allowsHitTesting(chromeShown)
            .transition(.opacity)
        }
    }

    /// While zoomed: the way back out, over the text column just under the toolbar.
    @ViewBuilder
    private var zoomBreadcrumbs: some View {
        if !controller.zoomTrail.isEmpty, editorSize.width > 0 {
            let layout = TypeTextView.columnLayout(width: editorSize.width, textWidth: settings.textWidth.points)
            ZoomBreadcrumbs(controller: controller, maxWidth: layout.column + 16)
                // The page icon lines up with the text's left edge.
                .padding(.leading, layout.side - 13)
                .padding(.top, chromeShown ? 60 : 14)
                .transition(Motion.transition(.offset(y: -10).combined(with: .opacity)))
        }
    }

    /// Keeps the rail out from under the outline card when the card sits in the page's margin.
    private var railInset: CGFloat {
        guard showOutline else { return 0 }
        return max(0, OutlineLayout.cardWidth + OutlineLayout.edge + 4 - reserve)
    }

    /// The format bar floats just above the selection, or below it when there's no room above (under the toolbar).
    @ViewBuilder
    private var formatBarOverlay: some View {
        if let bar = controller.formatBar, controller.slash == nil {
            let size = formatBarSize == .zero ? CGSize(width: 380, height: 36) : formatBarSize
            let topLimit: CGFloat = chromeShown ? 60 : 10
            let above = bar.top.minY - 8 - size.height >= topLimit
            let y = above ? bar.top.minY - 8 - size.height : min(bar.bottom.maxY + 8, editorSize.height - size.height - 10)
            let x = min(max(12, bar.top.midX - size.width / 2), max(12, editorSize.width - size.width - 12))
            FormatBar(controller: controller, state: bar)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { formatBarSize = $0 }
                .offset(x: x, y: max(topLimit, y))
                .transition(Motion.transition(.scale(scale: 0.94, anchor: above ? .bottom : .top).combined(with: .opacity)))
        }
    }

    /// The slash and Format menus open below the caret (or the selection's last line), or above it when there isn't room
    /// (near the bottom of the window, above the statistics pill).
    @ViewBuilder
    private var slashOverlay: some View {
        if let slash = controller.slash {
            let height = SlashMenu.height(for: controller.filteredSlashCommands.count)
            let bottomLimit = editorSize.height - (settings.showStats ? 64 : 16)
            let below = editorSize.height == 0 || slash.rect.maxY + 8 + height <= bottomLimit || (slash.aboveRect ?? slash.rect).minY - 8 - height < 8
            let x = min(max(12, slash.rect.minX - 10), max(12, editorSize.width - SlashMenu.width - 12))
            let y = below ? slash.rect.maxY + 8 : (slash.aboveRect ?? slash.rect).minY - 8 - height
            SlashMenu(controller: controller, state: slash)
                .offset(x: x, y: max(8, y))
                .transition(Motion.transition(.scale(scale: 0.92, anchor: below ? .topLeading : .bottomLeading).combined(with: .opacity)))
        }
    }

    /// The diagram editor floats over the page, which recedes behind a soft veil of its own color.
    @ViewBuilder
    private var diagramEditorOverlay: some View {
        if let state = controller.diagramEditor, let tv = controller.textView {
            ZStack {
                Color(nsColor: settings.theme.palette.page).opacity(0.72)
                    .contentShape(.rect)
                    .onTapGesture {}
                    .transition(.opacity)
                DiagramEditorPanel(controller: controller, state: state, style: tv.diagramStyle)
                    .id(state.id)
                    .frame(width: min(920, max(560, editorSize.width - 64)),
                           height: min(560, max(360, editorSize.height - 140)))
                    .padding(.top, chromeShown ? 30 : 0)
                    .transition(Motion.transition(.scale(scale: 0.96).combined(with: .opacity)))
            }
        }
    }

    /// Debug builds only: launch arguments that set up a state to look at, with no clicks or keys
    /// (`-TypeOutline YES`, `-TypeScroll 0.4`, `-TypeSelect "some text"`).
    private func applyDebugPreview() {
        #if DEBUG
        let defaults = LaunchArguments()
        if defaults.bool(forKey: "TypeOutline") { showOutline = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if defaults.object(forKey: "TypeScroll") != nil {
                controller.rail.scroll(to: controller.rail.metrics.maxOffset * defaults.double(forKey: "TypeScroll"), animated: false)
            }
            if let text = defaults.string(forKey: "TypeSelect"), let tv = controller.textView {
                let range = (tv.string as NSString).range(of: text)
                guard range.location != NSNotFound else { return }
                tv.window?.makeFirstResponder(tv)
                tv.setSelectedRange(range)
                tv.scrollRangeToVisible(range)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { controller.showFormatBar() }
            }
            controller.navigation.applyDebugPreview()
            controller.applyOutlineDebugPreview()
            // `-TypeDiagramEditor flowchart` (a sample's name, or "empty", or "edit" for the page's first diagram)
            // opens the diagram editor; `-TypeDiagramHover YES` shows the first diagram's Edit button.
            if let sample = defaults.string(forKey: "TypeDiagramEditor") {
                if sample == "edit", let block = controller.textView?.diagramRuns.first?.spec.block {
                    controller.editDiagram(block: block)
                } else {
                    controller.newDiagram(at: (controller.textView?.string as NSString?)?.length ?? 0,
                                          code: DiagramSamples.all.first(where: { $0.0 == sample })?.1 ?? "")
                }
            }
            if defaults.bool(forKey: "TypeDiagramHover") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { controller.textView?.previewDiagramHover() }
            }
        }
        #endif
    }

    private func checkGoal(_ words: Int) {
        guard celebration.update(goal: goal, words: words) else { return }
        withAnimation(.bouncy) { showGoalToast = true }
        toastHide?.cancel()
        toastHide = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { showGoalToast = false }
        }
    }
}

// MARK: - Toolbar

/// Only what you reach for while writing: fonts and the writing modes, export, and the outline.
/// Formatting lives in the bar over selected text, the slash menu and the Format menu.
struct EditorToolbar: ToolbarContent {
    @ObservedObject var controller: EditorController
    @Binding var showOutline: Bool
    var onNewPage: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @State private var showFonts = false

    var body: some ToolbarContent {
        if let onNewPage {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onNewPage) { Label("New Page", systemImage: "square.and.pencil") }
                    .help("New Page (⌘N)")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { showFonts.toggle() } label: { Label("Fonts", systemImage: "textformat") }
                .help("Fonts and Text Size")
                .popover(isPresented: $showFonts, arrowEdge: .bottom) {
                    FontPicker().environmentObject(settings)
                }
            Toggle(isOn: $settings.focusMode) { Label("Focus", systemImage: "scope") }
                .help("Focus Mode (⇧⌘F)")
            Toggle(isOn: $settings.typewriterScrolling) { Label("Typewriter", systemImage: "character.cursor.ibeam") }
                .help("Typewriter Scrolling (⌃⌘T)")
            Menu {
                Toggle("Typing Sounds", isOn: $settings.typingSounds)
                Divider()
                Picker("Sound", selection: $settings.soundProfile) {
                    ForEach(SoundProfile.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sounds", systemImage: settings.typingSounds ? "speaker.wave.2" : "speaker.slash")
            } primaryAction: {
                settings.typingSounds.toggle()
            }
            .help("Typing Sounds (⌥⌘S) — hold for sound choices")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.label, systemImage: format.symbol) {
                        controller.export(format, fontChoice: settings.fontChoice, customFamily: settings.customFontFamily)
                    }
                }
                Divider()
                Button("Print…", systemImage: "printer") {
                    controller.printDocument(fontChoice: settings.fontChoice, customFamily: settings.customFontFamily)
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: $showOutline) { Label("Outline", systemImage: "list.bullet.indent") }
                .help(showOutline ? "Hide Outline (⌥⌘O)" : "Show Outline (⌥⌘O)")
        }
    }
}

/// Text scrolled under the toolbar fades into the page's own colour (no line, no tint), so the
/// window title and the toolbar's buttons stay clear of it. Only there while the page is scrolled
/// and the toolbar shows.
private struct ToolbarFade: View {
    @ObservedObject var rail: EditorScrollRail
    let color: Color
    let shown: Bool

    static let height: CGFloat = 92

    var body: some View {
        let scrolled = rail.metrics.offset > 1
        // Solid behind the title and buttons, then an eased fade over the next 40 points.
        LinearGradient(stops: [
            .init(color: color, location: 0),
            .init(color: color, location: 0.52),
            .init(color: color.opacity(0.82), location: 0.66),
            .init(color: color.opacity(0.42), location: 0.8),
            .init(color: color.opacity(0.12), location: 0.92),
            .init(color: color.opacity(0), location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .frame(height: Self.height)
        .opacity(shown && scrolled ? 1 : 0)
        .animation(Motion.animation(.easeOut(duration: 0.2)), value: shown && scrolled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The font's name, set in that font, shown briefly after switching fonts from the keyboard.
private struct FontNotice: View {
    let name: String
    let token: String
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Text(name)
            .font(FontResolver.font(token, size: 15).map { Font($0) } ?? .body)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .glassEffect(settings.theme.palette.chromeGlass, in: .capsule)
            .accessibilityLabel("Font: \(name)")
    }
}
