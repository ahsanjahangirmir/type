import SwiftUI
import AppKit

/// Which text a font choice applies to.
enum FontRole: String, CaseIterable, Identifiable {
    case body, headings, code
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// A row in the font picker.
struct FontOption: Identifiable, Hashable {
    enum Source { case builtIn, catalogue, installed }
    /// The token stored in settings (see `FontResolver`).
    let id: String
    let name: String
    let source: Source
    let category: FontCategory?
    var isDisplay = false
}

/// The chips above the font list.
enum FontFilter: Hashable {
    /// Everything: built in, your catalogue and installed fonts.
    case all
    /// Only fonts from your catalogue folder.
    case mine
    case favorites
    case category(FontCategory)
}

extension AppSettings {
    /// The font token chosen for `role`.
    func fontToken(_ role: FontRole) -> String {
        switch role {
        case .body: FontResolver.token(for: fontChoice, family: customFontFamily)
        case .headings: headingFontFamily
        case .code: codeFontFamily
        }
    }

    func setFont(_ token: String, for role: FontRole) {
        switch role {
        case .body:
            if token.hasPrefix(FontResolver.systemPrefix), let choice = FontChoice(rawValue: String(token.dropFirst(FontResolver.systemPrefix.count))) {
                fontChoice = choice
            } else if !token.isEmpty {
                customFontFamily = token
                fontChoice = .custom
            }
        case .headings: headingFontFamily = token
        case .code: codeFontFamily = token
        }
    }

    func isFavorite(_ token: String) -> Bool { favoriteFonts.contains(token) }

    func toggleFavorite(_ token: String) {
        if let i = favoriteFonts.firstIndex(of: token) { favoriteFonts.remove(at: i) } else { favoriteFonts.append(token) }
    }

    /// Switches the body font to the next (or previous) favourite, or through the whole catalogue
    /// when nothing is starred, and announces the new font's name.
    func cycleBodyFont(by step: Int, families: [CatalogueFamily] = FontCatalogue.families) {
        let all = FontOptions.list(for: .body, families: families)
        var ring = all.filter { favoriteFonts.contains($0.id) }
        if ring.isEmpty { ring = all.filter { $0.source == .catalogue } }
        if ring.isEmpty { ring = all.filter { $0.source == .builtIn } }
        guard !ring.isEmpty else { return }
        let current = fontToken(.body)
        let next: FontOption
        if let i = ring.firstIndex(where: { $0.id == current }) {
            next = ring[(i + step + ring.count) % ring.count]
        } else {
            next = step >= 0 ? ring[0] : ring[ring.count - 1]
        }
        setFont(next.id, for: .body)
        fontNotice = (next.name, (fontNotice?.id ?? 0) + 1)
    }
}

/// Builds the picker's rows.
enum FontOptions {
    static let builtIns: [FontOption] = [
        FontOption(id: "system:serif", name: "New York", source: .builtIn, category: .serif),
        FontOption(id: "system:sans", name: "SF Pro", source: .builtIn, category: .sans),
        FontOption(id: "system:rounded", name: "SF Pro Rounded", source: .builtIn, category: .sans),
        FontOption(id: "system:mono", name: "SF Mono", source: .builtIn, category: .mono),
    ]

    /// Every font offered for `role`: built-in faces, then the catalogue, then installed families.
    static func list(for role: FontRole, families: [CatalogueFamily], installed: [String] = installedFamilies()) -> [FontOption] {
        var options: [FontOption]
        switch role {
        case .body: options = builtIns
        case .headings: options = [FontOption(id: "", name: "Same as Body", source: .builtIn, category: nil)] + builtIns
        case .code: options = [FontOption(id: "", name: "SF Mono", source: .builtIn, category: .mono)]
        }
        options += families.map { FontOption(id: $0.family, name: $0.name, source: .catalogue, category: $0.category, isDisplay: $0.isDisplay) }
        let catalogued = Set(families.map(\.family))
        options += installed.filter { !catalogued.contains($0) }.map { FontOption(id: $0, name: $0, source: .installed, category: nil) }
        return options
    }

    /// The rows that match a search and a chip. The "Same as Body" / default row only shows
    /// when nothing narrows the list (or, for code, under Mono, where it belongs).
    static func filtered(_ options: [FontOption], role: FontRole, query: String, filter: FontFilter, favorites: [String]) -> [FontOption] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return options.filter { option in
            if option.id.isEmpty { return query.isEmpty && (filter == .all || (role == .code && filter == .category(.mono))) }
            if !query.isEmpty, !option.name.localizedCaseInsensitiveContains(query) { return false }
            switch filter {
            case .all: return true
            case .mine: return option.source == .catalogue
            case .favorites: return favorites.contains(option.id)
            case .category(let c): return option.category == c
            }
        }
    }

    /// Installed font families a person would pick (hidden system faces left out).
    static func installedFamilies() -> [String] {
        NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

// MARK: - Picker

/// The font panel: choose body, heading and code fonts from your catalogue and installed fonts,
/// with the page changing live as you move through the list, and set the page's text size.
struct FontPicker: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var library = FontLibrary.shared
    @Environment(\.dismiss) private var dismiss

    @State private var role: FontRole = .body
    @State private var search = ""
    @State private var filter: FontFilter = .all
    @State private var original: Snapshot?
    @State private var installed: [String] = []
    @FocusState private var searchFocused: Bool

    /// What was chosen when the panel opened, so Escape can put it back.
    private struct Snapshot {
        let body: String, headings: String, code: String, weight: BodyWeight
    }

    private var options: [FontOption] {
        FontOptions.filtered(FontOptions.list(for: role, families: library.families, installed: installed),
                             role: role, query: search, filter: filter, favorites: settings.favoriteFonts)
    }

    private var current: String { settings.fontToken(role) }

    /// The page's text size as a zoom factor, kept to whole hundredths.
    private var zoom: Binding<Double> {
        Binding { settings.zoom } set: { settings.zoom = ($0 * 100).rounded() / 100 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            list
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 400, height: 540)
        .onAppear {
            installed = FontOptions.installedFamilies()
            original = Snapshot(body: settings.fontToken(.body), headings: settings.headingFontFamily,
                                code: settings.codeFontFamily, weight: settings.bodyWeight)
            if library.families.isEmpty && !library.isScanning { library.refresh() }
            searchFocused = true
        }
        .onKeyPress(.upArrow) { step(-1); return .handled }
        .onKeyPress(.downArrow) { step(1); return .handled }
        .onKeyPress(.return) { dismiss(); return .handled }
        .onExitCommand { revert(); dismiss() }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            Picker("Font for", selection: $role) {
                ForEach(FontRole.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: role) { _, new in
                search = ""
                filter = new == .code ? .category(.mono) : .all
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Search fonts", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    // The arrows try fonts from the search field; Return keeps the font, Escape puts the old one back.
                    .onKeyPress(.upArrow) { step(-1); return .handled }
                    .onKeyPress(.downArrow) { step(1); return .handled }
                    .onKeyPress(.escape) { revert(); dismiss(); return .handled }
                    .onSubmit { dismiss() }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    chip("All", .all)
                    chip("My Fonts", .mine, help: "Fonts from your catalogue folder")
                    chip("★", .favorites, help: "Starred")
                    ForEach(FontCategory.allCases) { chip($0.label, .category($0)) }
                }
            }
        }
        .padding(12)
    }

    private func chip(_ title: String, _ value: FontFilter, help: String? = nil) -> some View {
        let on = filter == value
        return Button(title) { filter = value }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .font(.caption.weight(on ? .semibold : .regular))
            .help(help ?? title)
            .accessibilityLabel(help ?? title)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background(on ? AnyShapeStyle(settings.theme.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.35)), in: .capsule)
    }

    // MARK: List

    private var list: some View {
        let rows = options
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, option in
                        if index == 0 || rows[index - 1].source != option.source {
                            sectionTitle(option.source)
                        }
                        FontRow(option: option, selected: option.id == current, favorite: settings.isFavorite(option.id),
                                tint: settings.theme.tint) {
                            choose(option)
                        } toggleFavorite: {
                            settings.toggleFavorite(option.id)
                        }
                        .id(option.id)
                    }
                    if rows.isEmpty { emptyState }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .onAppear {
                // After the lazy list has laid out its first rows.
                DispatchQueue.main.async { proxy.scrollTo(current, anchor: .center) }
            }
            .onChange(of: current) { _, id in
                withAnimation(Motion.animation(.easeOut(duration: 0.15))) { proxy.scrollTo(id, anchor: nil) }
            }
            .onChange(of: role) { proxy.scrollTo(current, anchor: .center) }
        }
    }

    private func sectionTitle(_ source: FontOption.Source) -> some View {
        let title = switch source {
        case .builtIn: "Built In"
        case .catalogue: library.isScanning && library.families.isEmpty ? "My Fonts (reading…)" : "My Fonts"
        case .installed: "Installed on This Mac"
        }
        return Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 6) {
            if filter == .favorites && search.isEmpty {
                Text("No starred fonts").foregroundStyle(.secondary)
                Text("Star fonts to cycle through them with ⌃⌥← and ⌃⌥→.").font(.caption).foregroundStyle(.tertiary)
            } else if filter == .mine && search.isEmpty && library.isScanning {
                Text("Reading your fonts…").foregroundStyle(.secondary)
            } else if !library.folderFound && filter != .all {
                Text("Catalogue folder not found").foregroundStyle(.secondary)
                Text("Choose it in Settings ▸ Typography.").font(.caption).foregroundStyle(.tertiary)
            } else if filter == .mine && search.isEmpty {
                Text("No fonts in your catalogue folder").foregroundStyle(.secondary)
                Text("Choose another folder in Settings ▸ Typography.").font(.caption).foregroundStyle(.tertiary)
            } else {
                Text("No matching fonts").foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if role == .body {
                HStack {
                    Text("Weight").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Weight", selection: $settings.bodyWeight) {
                        ForEach(BodyWeight.allCases) { w in
                            Text(w.label).tag(w).disabled(!hasWeight(w))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
            HStack(spacing: 10) {
                Text("Size").foregroundStyle(.secondary)
                Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary)
                Slider(value: zoom, in: 0.5...2.5)
                Image(systemName: "textformat.size.larger").foregroundStyle(.secondary)
                Text("\(Int((settings.fontSize * settings.zoom).rounded())) pt")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
                Button { settings.resetZoom() } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .foregroundStyle(.secondary)
                    .opacity(settings.zoom == 1 ? 0.3 : 1)
                    .disabled(settings.zoom == 1)
                    .help("Actual Size (⌘0)")
            }
            HStack {
                Text("↑↓ try fonts · ⏎ keep · esc undo")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                if changed {
                    Button("Revert") { revert() }
                        .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                        .controlSize(.small)
                }
            }
        }
        .font(.callout)
        .padding(12)
    }

    // MARK: Actions

    private var changed: Bool {
        guard let o = original else { return false }
        return o.body != settings.fontToken(.body) || o.headings != settings.headingFontFamily
            || o.code != settings.codeFontFamily || o.weight != settings.bodyWeight
    }

    private func hasWeight(_ weight: BodyWeight) -> Bool {
        let token = settings.fontToken(.body)
        if token.hasPrefix(FontResolver.systemPrefix) { return true }
        if let family = FontCatalogue.family(named: token) { return family.hasWeight(weight.css) }
        let members = NSFontManager.shared.availableMembers(ofFontFamily: token) ?? []
        return weight == .regular || members.contains { ($0[2] as? Int).map { abs($0 - weight.manager) <= 1 } ?? false }
    }

    private func choose(_ option: FontOption) {
        settings.setFont(option.id, for: role)
        if role == .body, !hasWeight(settings.bodyWeight) { settings.bodyWeight = .regular }
    }

    private func step(_ delta: Int) {
        let rows = options
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.id == current }
        let next = i.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        choose(rows[next])
    }

    private func revert() {
        guard let o = original else { return }
        settings.setFont(o.body, for: .body)
        settings.headingFontFamily = o.headings
        settings.codeFontFamily = o.code
        settings.bodyWeight = o.weight
    }
}

/// One font in the list, its name set in the font itself.
private struct FontRow: View {
    let option: FontOption
    let selected: Bool
    let favorite: Bool
    let tint: Color
    let choose: () -> Void
    let toggleFavorite: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .opacity(selected ? 1 : 0)
                .frame(width: 12)
            Text(option.name)
                .font(FontPreviewCache.font(for: option))
                .lineLimit(1)
            if option.isDisplay {
                Text("DISPLAY")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: .capsule)
                    .help("All capitals or very condensed: best for headings")
            }
            Spacer(minLength: 4)
            if !option.id.isEmpty {
                Button(action: toggleFavorite) {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(favorite ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .opacity(favorite || hovering ? 1 : 0)
                .help(favorite ? "Unstar" : "Star")
                .accessibilityLabel(favorite ? "Unstar \(option.name)" : "Star \(option.name)")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(selected ? 0.14 : hovering ? 0.06 : 0))
        }
        .contentShape(.rect)
        .onTapGesture(perform: choose)
        .pointerStyle(.link)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Choose", choose)
    }
}

/// Fonts for the picker's row names, made once per family.
@MainActor
enum FontPreviewCache {
    private static var cache: [String: Font] = [:]
    static let size: CGFloat = 15

    static func font(for option: FontOption) -> Font {
        if let f = cache[option.id] { return f }
        let ns: NSFont? = switch option.source {
        case .builtIn: option.id.isEmpty ? nil : FontResolver.font(option.id, size: size)
        case .catalogue: FontCatalogue.family(named: option.id).flatMap { FontCatalogue.previewFont($0, size: size) }
        case .installed: NSFontManager.shared.font(withFamily: option.id, traits: [], weight: 5, size: size)
        }
        let f = ns.map { Font($0) } ?? .system(size: size)
        cache[option.id] = f
        return f
    }
}
