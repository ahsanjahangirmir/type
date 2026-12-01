import SwiftUI

// MARK: - Status pill (word count, goal)

struct StatusPill: View {
    @ObservedObject var controller: EditorController
    @Binding var goal: Int
    @EnvironmentObject private var settings: AppSettings
    @State private var showDetails = false

    private var stats: DocumentStats { controller.stats }
    private var progress: Double { goal > 0 ? min(1, Double(stats.words) / Double(goal)) : 0 }

    var body: some View {
        Button { showDetails.toggle() } label: {
            HStack(spacing: 10) {
                if goal > 0 {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.25), lineWidth: 2.5)
                        Circle().trim(from: 0, to: progress)
                            .stroke(progress >= 1 ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(Motion.animation(.smooth), value: progress)
                    }
                    .frame(width: 14, height: 14)
                }
                Text(summary)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(Motion.animation(.snappy), value: stats.words)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(settings.theme.palette.chromeGlass.interactive(), in: .capsule)
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            StatsDetails(controller: controller, goal: $goal)
                .environmentObject(settings)
        }
        .help("Document statistics")
    }

    private var summary: String {
        stats.summary(goal: goal, showCharacters: settings.showCharacters, countSpaces: settings.countSpaces,
                      showReadingTime: settings.showReadingTime, wordsPerMinute: settings.wordsPerMinute)
    }
}

struct StatsDetails: View {
    @ObservedObject var controller: EditorController
    @Binding var goal: Int
    @EnvironmentObject private var settings: AppSettings
    @State private var goalText = ""

    var body: some View {
        let s = controller.stats
        VStack(alignment: .leading, spacing: 14) {
            Text("Statistics").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                row("Words", s.words)
                row("Characters", s.characters)
                row("Without spaces", s.charactersNoSpaces)
                row("Paragraphs", s.paragraphs)
                GridRow {
                    Text("Reading time").foregroundStyle(.secondary)
                    Text("\(s.readingMinutes(wordsPerMinute: settings.wordsPerMinute)) min").monospacedDigit()
                }
            }
            Divider()
            Text("Writing Goal").font(.headline)
            HStack {
                TextField("Words", text: $goalText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .onSubmit(applyGoal)
                Button("Set", action: applyGoal).buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                if goal > 0 {
                    Button("Clear") { goal = 0; goalText = "" }.buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                }
            }
            HStack(spacing: 6) {
                ForEach([250, 500, 1000, 2000], id: \.self) { preset in
                    Button(preset.formatted()) { goal = preset; goalText = "\(preset)" }
                        .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                        .controlSize(.small)
                }
            }
            Divider()
            Toggle("Show characters", isOn: $settings.showCharacters)
            Toggle("Count spaces", isOn: $settings.countSpaces)
            Toggle("Show reading time", isOn: $settings.showReadingTime)
        }
        .padding(18)
        .frame(width: 280)
        .onAppear { goalText = goal > 0 ? "\(goal)" : "" }
    }

    private func row(_ label: String, _ value: Int) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value.formatted()).monospacedDigit()
        }
    }

    private func applyGoal() {
        goal = max(0, Int(goalText.filter(\.isNumber)) ?? 0)
    }
}

struct GoalToast: View {
    let goal: Int
    @State private var bounce = false

    var body: some View {
        Label("Goal reached — \(DocumentStats.count(goal, "word"))", systemImage: "checkmark.seal.fill")
            .font(.callout.weight(.medium))
            .symbolEffect(.bounce, value: bounce)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular.tint(.green.opacity(0.35)), in: .capsule)
            .onAppear { bounce.toggle() }
    }
}

// MARK: - Slash menu

struct SlashMenu: View {
    @ObservedObject var controller: EditorController
    let state: SlashState

    static let width: CGFloat = 250
    static func height(for count: Int) -> CGFloat { min(CGFloat(max(count, 1)) * 44 + 12, 320) }

    var body: some View {
        let items = controller.filteredSlashCommands
        VStack(alignment: .leading, spacing: 2) {
            if items.isEmpty {
                Text("No matches").foregroundStyle(.secondary).padding(10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            Button { controller.runSlash(item) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol)
                                        .frame(width: 26, height: 26)
                                        .background(.quaternary, in: .rect(cornerRadius: 7))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).font(.callout.weight(.medium))
                                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    if let shortcut = item.shortcut {
                                        Text(shortcut).font(.caption).foregroundStyle(.tertiary)
                                    }
                                    if controller.slash?.format != nil {
                                        // A fixed slot keeps the shortcuts aligned whether or not a row is checked.
                                        Image(systemName: "checkmark").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor)
                                            .opacity(controller.isActive(item) ? 1 : 0)
                                            .frame(width: 14)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background {
                                    if index == state.selection {
                                        RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.18))
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                        }
                    }
                    .padding(6)
                }
                .hairlineScroll(ink: .secondary, hitWidth: 9)
                .onChange(of: state.selection) { _, sel in
                    if sel < items.count { withAnimation { proxy.scrollTo(items[sel].id, anchor: .center) } }
                }
            }
        }
        .frame(width: Self.width, height: Self.height(for: items.count))
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }
}

// MARK: - Outline

/// Where the outline card sits, and how much the page makes room for it.
enum OutlineLayout {
    static let cardWidth: CGFloat = 248
    /// From the window's right edge to the card.
    static let edge: CGFloat = 12
    /// Between the text column and the card.
    static let gap: CGFloat = 20
    /// Below the window's top edge (under the toolbar).
    static let top: CGFloat = 60
    static var space: CGFloat { cardWidth + edge + gap }

    /// How much narrower the page must be for its text column to end clear of the card: nothing
    /// on a wide window, where the card sits in the margin. The page never gets narrower than 320 points.
    static func trailingReserve(width: CGFloat, textWidth: CGFloat?) -> CGFloat {
        func rightEdge(_ w: CGFloat) -> CGFloat {
            let layout = TypeTextView.columnLayout(width: w, textWidth: textWidth)
            return layout.side + layout.column
        }
        guard width > 0, rightEdge(width) > width - space else { return 0 }
        var lo: CGFloat = 0, hi = width
        for _ in 0..<32 {
            let mid = (lo + hi) / 2
            if rightEdge(width - mid) <= width - space { hi = mid } else { lo = mid }
        }
        // Whole points: the smallest that clears the card.
        var reserve = hi.rounded(.down)
        if rightEdge(width - reserve) > width - space { reserve += 1 }
        return min(reserve, max(0, width - 320))
    }
}

/// The page's headings in a glass card floating at the right. Click one to go there; the
/// heading you're in is highlighted.
struct OutlineCard: View {
    @ObservedObject var controller: EditorController
    var maxHeight: CGFloat
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var navigation: EditorNavigation
    @State private var listHeight: CGFloat = 0

    init(controller: EditorController, maxHeight: CGFloat) {
        self.controller = controller
        self.maxHeight = maxHeight
        navigation = controller.navigation
    }

    /// Room the "Linked from" section may take (see BacklinksSection).
    private var backlinksHeight: CGFloat { navigation.backlinks.isEmpty ? 0 : min(260, maxHeight * 0.42) }

    private static let header: CGFloat = 34

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Outline")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .frame(height: Self.header, alignment: .bottomLeading)
                .padding(.bottom, 4)
            if controller.outline.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("No headings yet")
                    Text("Headings you add to this page appear here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 14)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(controller.outline) { item in row(item).id(item.id) }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                    }
                    .frame(height: max(30, min(listHeight, maxHeight - Self.header - 4 - (backlinksHeight > 0 ? backlinksHeight + 34 : 0))))
                    .hairlineScroll(ink: Color(nsColor: settings.theme.palette.muted), hitWidth: 9)
                    .onChange(of: controller.currentHeading) { _, heading in
                        guard let heading else { return }
                        withAnimation(Motion.animation(.easeOut(duration: 0.2))) { proxy.scrollTo(heading.id) }
                    }
                }
            }
            BacklinksSection(navigation: navigation, maxHeight: backlinksHeight)
        }
        .animation(Motion.animation(.easeOut(duration: 0.2)), value: navigation.backlinks.isEmpty)
        .frame(width: OutlineLayout.cardWidth, alignment: .leading)
        .glassEffect(settings.theme.palette.chromeGlass, in: .rect(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 18, y: 6)
    }

    private func row(_ item: OutlineItem) -> some View {
        let current = item == controller.currentHeading
        // Plain buttons, so clicking the heading that is already highlighted still scrolls to it.
        return Button { controller.reveal(item) } label: {
            Text(item.title)
                .font(item.level == 1 ? .callout.weight(.semibold) : .callout)
                .foregroundStyle(item.level <= 2 ? .primary : .secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.leading, CGFloat(item.level - 1) * 12)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if current { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(settings.theme.tint.opacity(0.13)) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

// MARK: - Link editor

/// The ⌘K popover: a URL field (and a text field when nothing was selected).
struct LinkEditorView: View {
    @State var label: String
    @State var url: String
    let needsLabel: Bool
    let isExisting: Bool
    let onApply: (String, String) -> Void
    let onRemove: () -> Void
    let onCancel: () -> Void

    private enum Field { case label, url }
    @FocusState private var focus: Field?

    private var canApply: Bool { !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if needsLabel {
                field("textformat", "Text to display", text: $label, focus: .label)
            }
            field("link", "Paste or type a link", text: $url, focus: .url)
            HStack(spacing: 8) {
                if isExisting {
                    Button("Remove Link", role: .destructive, action: onRemove)
                }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(isExisting ? "Update" : "Add Link", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            DispatchQueue.main.async { focus = needsLabel ? .label : .url }
        }
    }

    private func field(_ symbol: String, _ prompt: String, text: Binding<String>, focus field: Field) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
            TextField(prompt, text: text)
                .textFieldStyle(.plain)
                .focused($focus, equals: field)
                .onSubmit { if field == .label { focus = .url } else { apply() } }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 9))
    }

    private func apply() {
        guard canApply else { return }
        onApply(label, url)
    }
}
