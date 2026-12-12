import SwiftUI

/// The search field at the top of the sidebar. ↑ and ↓ move through the results, Return opens
/// one, and Esc clears the search (or, when it's already empty, goes back to the page).
struct SidebarSearchField: View {
    @ObservedObject var state: LibraryWindowState
    @ObservedObject var search: LibrarySearchModel
    @EnvironmentObject private var settings: AppSettings
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.sidebarHoverHeld) private var hoverHeld

    /// The pointer's over the field (not just a drag passing over it).
    private var lit: Bool { hovering && !hoverHeld }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(focused ? AnyShapeStyle(settings.theme.tint) : AnyShapeStyle(.secondary))
            TextField("Search", text: $search.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(openSelection)
                .onKeyPress(.downArrow) { search.moveSelection(by: 1); return search.isActive ? .handled : .ignored }
                .onKeyPress(.upArrow) { search.moveSelection(by: -1); return search.isActive ? .handled : .ignored }
                .onKeyPress(.escape) {
                    if search.query.isEmpty {
                        focused = false
                        state.focusEditorRequest += 1
                    } else {
                        search.clear()
                    }
                    return .handled
                }
                .accessibilityLabel("Search all pages")
            if !search.query.isEmpty {
                Button { search.clear(); focused = true } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Clear Search")
                .accessibilityLabel("Clear search")
                .transition(.opacity)
            } else if !focused {
                Text("⌥⌘F")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .opacity(lit ? 1 : 0.7)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(settings.theme.tint.opacity(focused ? 0.08 : lit ? 0.07 : 0.05))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(settings.theme.tint.opacity(focused ? 0.32 : 0), lineWidth: 1)
        }
        .contentShape(.rect)
        .onTapGesture { focused = true }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: focused)
        .animation(.easeOut(duration: 0.14), value: search.query.isEmpty)
        .onChange(of: state.searchFocusRequest) { focused = true }
        .help("Search all notebooks (⌥⌘F)")
    }

    private func openSelection() {
        guard let hit = search.results.first(where: { $0.url == search.selection }) ?? search.results.first else { return }
        focused = false
        state.open(hit, focusEditor: true)
    }
}

/// Every page that matches the search, grouped by notebook, with a line of text around the match.
struct SearchResultsList: View {
    @ObservedObject var state: LibraryWindowState
    @ObservedObject var search: LibrarySearchModel
    @ObservedObject private var library = LibraryStore.shared
    @EnvironmentObject private var settings: AppSettings

    private struct Group: Identifiable {
        let notebook: URL
        var hits: [SearchHit]
        var id: URL { notebook }
    }

    /// Results come sorted by notebook, so runs of the same notebook form its group.
    private var groups: [Group] {
        var groups: [Group] = []
        for hit in search.results {
            if groups.last?.notebook == hit.notebook { groups[groups.count - 1].hits.append(hit) } else { groups.append(Group(notebook: hit.notebook, hits: [hit])) }
        }
        return groups
    }

    var body: some View {
        let finished = !search.isSearching && search.resultsQuery == search.query
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if finished && search.results.isEmpty {
                        VStack(spacing: 4) {
                            Text("No Results").foregroundStyle(.secondary)
                            Text("No pages contain “\(search.query.trimmingCharacters(in: .whitespaces))”.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                        .padding(.horizontal, 12)
                    } else if !search.results.isEmpty {
                        Text(search.results.count == 1 ? "1 page" : "\(search.results.count) pages")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, 2)
                            .padding(.bottom, 2)
                        ForEach(groups) { group in
                            Text(group.notebook.lastPathComponent)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.hits) { hit in
                                SearchResultRow(hit: hit, selected: search.selection == hit.url, open: state.page == hit.url,
                                                tint: settings.theme.tint, accent: Color(nsColor: settings.theme.palette.accent)) {
                                    state.open(hit, focusEditor: true)
                                }
                                .id(hit.url)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            // The list ends at the bottom bar's hairline, fading out above it; a result picked with
            // the arrow keys scrolls in clear of the fade.
            .safeAreaPadding(.bottom, SidebarListEdge.fade)
            .fadingIntoSidebarBar()
            .scrollIndicators(.never)
            // Pages were saved, added, renamed or removed.
            .onChange(of: library.pages) { search.refresh() }
            .onChange(of: search.selection) { _, selection in
                guard let selection else { return }
                withAnimation(Motion.animation(.easeOut(duration: 0.15))) { proxy.scrollTo(selection) }
            }
        }
        .accessibilityLabel("Search results")
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit
    let selected: Bool
    let open: Bool
    let tint: Color
    let accent: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Self.marked(hit.title, hit.titleMatches, accent: accent))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if hit.count > 1 {
                        Text("\(hit.count)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                            .help("\(hit.count) matches")
                    }
                }
                if !hit.snippet.isEmpty {
                    Text(Self.marked(hit.snippet, hit.snippetMatches, accent: accent))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(selected ? 0.12 : hovering ? 0.06 : 0))
            }
            .overlay(alignment: .leading) {
                // The page that's open in the editor.
                if open {
                    Capsule().fill(tint.opacity(0.7)).frame(width: 2.5, height: 14).offset(x: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// `text` with `ranges` (UTF-16) picked out in the accent colour.
    static func marked(_ text: String, _ ranges: [NSRange], accent: Color) -> AttributedString {
        var result = AttributedString(text)
        for range in ranges {
            guard let r = Range(range, in: result) else { continue }
            result[r].foregroundColor = accent
            result[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }
}
