import SwiftUI

/// `text` with `ranges` (UTF-16) picked out in the accent colour and emphasised, as search results mark matches.
func markedText(_ text: String, _ ranges: [NSRange], accent: Color) -> AttributedString {
    var result = AttributedString(text)
    for range in ranges {
        guard let r = Range(range, in: result) else { continue }
        result[r].foregroundColor = accent
        result[r].inlinePresentationIntent = .stronglyEmphasized
    }
    return result
}

/// Open Quickly (⇧⌘O): a glass panel near the top of the window with a field and the pages (or
/// headings) that match it. ↑↓ move, Return opens, ⌘Return opens in a new window, Esc or a click
/// outside closes it.
struct OpenQuicklyPanel: View {
    @ObservedObject var navigation: WindowNavigation
    @ObservedObject var quick: OpenQuicklyModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    static let width: CGFloat = 560
    static let rowHeight: CGFloat = 40

    var body: some View {
        ZStack(alignment: .top) {
            if quick.isOpen {
                // A click anywhere else closes the panel.
                Color.black.opacity(0.04)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { close() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
                card
                    .padding(.top, 64)
                    .transition(Motion.transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity)))
            }
        }
        .onAppear { WindowNavigation.openWindow = { openWindow(id: "library") } }
    }

    private var card: some View {
        VStack(spacing: 0) {
            field
            Rectangle()
                .fill(Color(nsColor: settings.theme.palette.rule).opacity(0.8))
                .frame(height: 1)
                .padding(.horizontal, 14)
            results
        }
        .frame(width: Self.width)
        // The page's own colour under the glass, so large text behind it doesn't read through.
        .background(Color(nsColor: settings.theme.palette.page).opacity(0.78), in: .rect(cornerRadius: 20, style: .continuous))
        .glassEffect(settings.theme.palette.chromeGlass, in: .rect(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 28, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Quickly")
    }

    private var field: some View {
        OpenQuicklyField(quick: quick, tint: settings.theme.tint) { newWindow in
            if let item = quick.selected { navigation.openQuickItem(item, newWindow: newWindow) }
        } onCancel: {
            close()
        }
    }

    @ViewBuilder
    private var results: some View {
        let items = quick.results
        let accent = Color(nsColor: settings.theme.palette.accent)
        if items.isEmpty {
            Text(emptyMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let caption {
                    Text(caption)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(items) { item in
                                QuickRow(item: item, selected: item.id == quick.selection,
                                         tint: settings.theme.tint, accent: accent) {
                                    navigation.openQuickItem(item, newWindow: NSEvent.modifierFlags.contains(.command))
                                }
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .frame(height: min(CGFloat(items.count), 9) * (Self.rowHeight + 1) + 12)
                    .hairlineScroll(ink: Color(nsColor: settings.theme.palette.muted), hitWidth: 9)
                    .onChange(of: quick.selection) { _, id in
                        guard let id else { return }
                        withAnimation(Motion.animation(.easeOut(duration: 0.12))) { proxy.scrollTo(id) }
                    }
                }
            }
            .animation(Motion.animation(.snappy(duration: 0.18)), value: items.map(\.id))
        }
    }

    private var caption: String? {
        switch QuickOpen.Query(quick.query) {
        case .pages(let q): return q.isEmpty ? "Recent" : nil
        case .currentHeadings: return "Headings on this page"
        case .headings: return quick.results.first.map { "Headings in “\($0.page.title)”" }
        }
    }

    private var emptyMessage: String {
        switch QuickOpen.Query(quick.query) {
        case .pages(let q): return q.isEmpty ? "No pages yet." : "No pages match “\(q)”."
        case .currentHeadings, .headings: return "No headings match."
        }
    }

    private func close() {
        quick.close()
        navigation.state?.focusEditorRequest += 1
    }
}

/// The panel's search field. Keys: ↑↓ move through the results, Return opens (⌘Return in a new window), Esc closes.
private struct OpenQuicklyField: View {
    @ObservedObject var quick: OpenQuicklyModel
    let tint: Color
    let onOpen: (_ newWindow: Bool) -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
            TextField("Open page or #heading", text: $quick.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($focused)
                .onSubmit { onOpen(false) }
                .onKeyPress(.downArrow) { quick.moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { quick.moveSelection(by: -1); return .handled }
                .onKeyPress(.escape) { onCancel(); return .handled }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    onOpen(press.modifiers.contains(.command))
                    return .handled
                }
                .accessibilityLabel("Page name")
            Text("⇧⌘O")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .onAppear { focused = true }
        .onChange(of: quick.focusRequest) { focused = true }
    }
}

/// One result: the title (or heading) with its matched letters marked, and where it lives in muted grey.
private struct QuickRow: View {
    let item: QuickItem
    let selected: Bool
    let tint: Color
    let accent: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.heading == nil ? "doc.text" : "number")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(selected ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                    .frame(width: 18)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(markedText(item.text, item.matches, accent: accent))
                        .font(.system(size: 14))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(item.heading == nil ? item.page.notebookName : "\(item.page.title) · \(item.page.notebookName)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "return")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
            }
            .padding(.leading, CGFloat(max(0, item.level - 1)) * 10)
            .padding(.horizontal, 12)
            .frame(height: OpenQuicklyPanel.rowHeight)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(selected ? 0.15 : hovering ? 0.06 : 0))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .animation(.easeOut(duration: 0.1), value: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
