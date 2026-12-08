import SwiftUI

/// Everything page links float over the editor: the `[[` suggestions, the hover preview, the
/// "create this page?" confirmation and the rename prompt. In the editor's (top-left origin) coordinates.
struct PageLinkOverlays: View {
    @ObservedObject var navigation: EditorNavigation
    /// The editor's size, to keep the cards inside it.
    let size: CGSize
    /// Room kept at the bottom (the statistics pill).
    let bottomInset: CGFloat
    let chromeShown: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if let suggest = navigation.suggest { menu(suggest) }
            if let preview = navigation.preview, navigation.suggest == nil { previewCard(preview) }
            if let prompt = navigation.createPrompt { createCard(prompt) }
        }
        .overlay(alignment: .top) {
            if let prompt = navigation.renamePrompt {
                RenamePromptCard(prompt: prompt, navigation: navigation)
                    .padding(.top, chromeShown ? 62 : 16)
                    .transition(Motion.transition(.move(edge: .top).combined(with: .opacity)))
            }
        }
    }

    private func menu(_ state: LinkSuggestState) -> some View {
        let height = PageLinkMenu.height(for: state.items.count)
        let below = size.height == 0 || state.rect.maxY + 8 + height <= size.height - bottomInset || state.rect.minY - 8 - height < 8
        let x = min(max(12, state.rect.minX - 10), max(12, size.width - PageLinkMenu.width - 12))
        let y = below ? state.rect.maxY + 8 : state.rect.minY - 8 - height
        return PageLinkMenu(navigation: navigation, state: state)
            .offset(x: x, y: max(8, y))
            .transition(Motion.transition(.scale(scale: 0.92, anchor: below ? .topLeading : .bottomLeading).combined(with: .opacity)))
    }

    private func previewCard(_ preview: LinkPreviewState) -> some View {
        let width = LinkPreviewCard.width
        let x = min(max(12, preview.rect.minX - 12), max(12, size.width - width - 12))
        let estimated: CGFloat = 150
        let below = preview.rect.maxY + 10 + estimated <= size.height - bottomInset
        return LinkPreviewCard(preview: preview, navigation: navigation)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width)
            .alignmentGuide(.top) { d in below ? 0 : d.height }
            .offset(x: x, y: below ? preview.rect.maxY + 8 : preview.rect.minY - 8)
            .transition(Motion.transition(.scale(scale: 0.97, anchor: below ? .topLeading : .bottomLeading).combined(with: .opacity)))
    }

    private func createCard(_ prompt: CreatePagePrompt) -> some View {
        let width: CGFloat = 300
        let x = min(max(12, prompt.rect.minX - 12), max(12, size.width - width - 12))
        return CreatePageCard(prompt: prompt, navigation: navigation)
            .frame(width: width)
            .offset(x: x, y: prompt.rect.maxY + 8)
            .transition(Motion.transition(.scale(scale: 0.96, anchor: .topLeading).combined(with: .opacity)))
    }
}

// MARK: - Suggestions

/// The `[[` suggestions: pages first (fuzzy, like Open Quickly), a page's headings after `#`.
/// Looks and works like the slash menu.
struct PageLinkMenu: View {
    @ObservedObject var navigation: EditorNavigation
    let state: LinkSuggestState
    @EnvironmentObject private var settings: AppSettings

    static let width: CGFloat = 290
    static func height(for count: Int) -> CGFloat { min(CGFloat(max(count, 1)) * 44 + 12, 320) }

    var body: some View {
        let items = state.items
        let accent = Color(nsColor: settings.theme.palette.accent)
        VStack(alignment: .leading, spacing: 2) {
            if items.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.query.isEmpty ? "No pages yet" : "No page called “\(state.query)”")
                        .font(.callout.weight(.medium))
                    Text("Return keeps it as a link to a new page")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                Button { navigation.choose(item) } label: {
                                    row(item, selected: index == state.selection, accent: accent)
                                }
                                .buttonStyle(.plain)
                                .pointerStyle(.link)
                                .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: state.selection) { _, sel in
                        if sel < items.count { withAnimation { proxy.scrollTo(items[sel].id, anchor: .center) } }
                    }
                }
            }
        }
        .frame(width: Self.width, height: items.isEmpty ? 58 : Self.height(for: items.count))
        .background(Color(nsColor: settings.theme.palette.page).opacity(0.78), in: .rect(cornerRadius: 16))
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }

    private func row(_ item: QuickItem, selected: Bool, accent: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.heading == nil ? "doc.text" : "number")
                .frame(width: 26, height: 26)
                .background(.quaternary, in: .rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(markedText(item.text, item.matches, accent: accent))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(item.heading == nil ? item.page.notebookName : item.page.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            if selected { RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.18)) }
        }
        .contentShape(.rect)
    }
}

// MARK: - Hover preview

/// A small glass card for the page a link points at: its title, notebook and first few lines.
/// Clicking it opens the page.
struct LinkPreviewCard: View {
    let preview: LinkPreviewState
    @ObservedObject var navigation: EditorNavigation
    @EnvironmentObject private var settings: AppSettings
    @State private var hovering = false

    static let width: CGFloat = 320

    var body: some View {
        Button { navigation.followPageLink(preview.link, newWindow: false) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: preview.page == nil ? "doc.badge.plus" : "doc.text")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(nsColor: settings.theme.palette.accent))
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let page = preview.page {
                        Text(page.notebookName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let heading = preview.heading, !heading.isEmpty {
                    Text("§ \(heading)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(body(for: preview))
                    .font(.system(size: 12.5))
                    .foregroundStyle(preview.page == nil ? .tertiary : .secondary)
                    .lineSpacing(2)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .glassEffect(settings.theme.palette.chromeGlass, in: .rect(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 14, y: 5)
        .onHover { h in
            hovering = h
            if h { navigation.keepPreview() } else { navigation.hoverPageLink(nil) }
        }
        .help(preview.page == nil ? "" : "Open “\(title)” (⌘-click the link)")
        .accessibilityLabel("Preview of \(title)")
    }

    private var title: String {
        preview.page?.title ?? (preview.link.page.isEmpty ? (preview.heading ?? "") : preview.link.page)
    }

    private func body(for preview: LinkPreviewState) -> String {
        if preview.page == nil, !preview.link.isSamePage { return "No page with this name yet. ⌘-click the link to create it." }
        return preview.excerpt.isEmpty ? "Nothing written yet." : preview.excerpt
    }
}

// MARK: - Create a missing page

/// Offered on ⌘-click of a link to a page that doesn't exist: create it in this notebook?
struct CreatePageCard: View {
    let prompt: CreatePagePrompt
    @ObservedObject var navigation: EditorNavigation
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Create “\(prompt.title)”?")
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                Text("A new page in \(prompt.notebook.lastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { navigation.cancelCreate() }
                    .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                    .keyboardShortcut(.cancelAction)
                Button("Create Page") { navigation.confirmCreate() }
                    .buttonStyle(SoftButtonStyle(tint: settings.theme.tint, prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .padding(14)
        .glassEffect(settings.theme.palette.chromeGlass, in: .rect(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 14, y: 5)
    }
}

// MARK: - Rename prompt

/// After a linked page's title changed: "Update 3 links in 2 pages to “New title”?", with the pages
/// listed on request. Nothing changes until Update is clicked.
struct RenamePromptCard: View {
    let prompt: RenamePrompt
    @ObservedObject var navigation: EditorNavigation
    @EnvironmentObject private var settings: AppSettings
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "link")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: settings.theme.palette.accent))
                Button { withAnimation(Motion.animation(.snappy(duration: 0.22))) { expanded.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text(message)
                            .font(.callout)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(expanded ? "Hide the pages" : "Show the pages")
                Spacer(minLength: 8)
                Button("Not Now") { navigation.window?.dismissRename() }
                    .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                Button("Update") { navigation.window?.applyRename(prompt) }
                    .buttonStyle(SoftButtonStyle(tint: settings.theme.tint, prominent: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(prompt.changes) { change in
                        HStack(spacing: 6) {
                            Text(change.page.title).font(.callout)
                            Text(change.page.notebookName).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(change.count == 1 ? "1 link" : "\(change.count) links")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(.leading, 44)
                .padding(.trailing, 18)
                .padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 560)
        .glassEffect(settings.theme.palette.chromeGlass, in: .rect(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 16, y: 6)
        .padding(.horizontal, 24)
    }

    private var message: String {
        let links = prompt.linkCount == 1 ? "1 link" : "\(prompt.linkCount) links"
        let pages = prompt.changes.count == 1 ? "1 page" : "\(prompt.changes.count) pages"
        return "Update \(links) in \(pages) to “\(prompt.newTitle)”?"
    }
}

// MARK: - Backlinks

/// "Linked from": the pages that link to this one, at the bottom of the outline card. Each row shows
/// the page, its notebook and the line around the link, with the link's text marked.
struct BacklinksSection: View {
    @ObservedObject var navigation: EditorNavigation
    var maxHeight: CGFloat
    @EnvironmentObject private var settings: AppSettings
    @State private var listHeight: CGFloat = 0

    var body: some View {
        if !navigation.backlinks.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(Color(nsColor: settings.theme.palette.rule))
                    .frame(height: 1)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                HStack {
                    Text("Linked from")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(navigation.backlinks.count)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(navigation.backlinks) { link in row(link) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: max(30, min(listHeight, maxHeight)))
                .scrollIndicators(.never)
            }
            .transition(.opacity)
        }
    }

    private func row(_ link: Backlink) -> some View {
        Button { navigation.window?.open(link) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(link.source.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(link.source.notebookName)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                if !link.snippet.isEmpty {
                    Text(markedText(link.snippet, link.marks, accent: Color(nsColor: settings.theme.palette.accent)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
        .help("Open “\(link.source.title)”")
    }
}
