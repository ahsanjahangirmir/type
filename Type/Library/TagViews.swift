import SwiftUI

/// A page's tags as small overlapping dots after its title, as Finder shows them: at most three,
/// each clearing a thin gap in the one before so they read apart on any row colour.
struct TagDots: View {
    let tags: [PageTag]
    var size: CGFloat = 7
    static let most = 3

    var body: some View {
        let shown = Array(tags.prefix(Self.most))
        let step = size * 0.72
        ZStack(alignment: .leading) {
            ForEach(Array(shown.enumerated()), id: \.element) { i, tag in
                if i > 0 {
                    Circle()
                        .frame(width: size + 2, height: size + 2)
                        .offset(x: CGFloat(i) * step - 1)
                        .blendMode(.destinationOut)
                }
                Circle()
                    .fill(tag.color)
                    .frame(width: size, height: size)
                    .offset(x: CGFloat(i) * step)
            }
        }
        .frame(width: size + CGFloat(max(0, shown.count - 1)) * step, height: size, alignment: .leading)
        .compositingGroup()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tags: " + tags.map(\.name).formatted(.list(type: .and)))
    }
}

/// The page menu's row of colour dots: click one to tag the page with it, again to take it off.
/// A page can have several.
struct PageTagPalette: View {
    let url: URL
    @ObservedObject private var tags: PageTags

    init(url: URL, tags: PageTags = .shared) {
        self.url = url
        self.tags = tags
    }

    /// A picker picks one value, so nothing reads as picked (each dot shows its own state) and
    /// picking a colour toggles that tag: every click is a change, and the page can keep several.
    var choice: Binding<PageTag?> {
        Binding(get: { nil }, set: { tag in if let tag { tags.toggle(tag, for: url) } })
    }

    var body: some View {
        Picker("Tags", selection: choice) {
            ForEach(PageTag.allCases) { tag in
                Label { Text(tag.name) } icon: { Image(nsImage: tag.menuDot(tagged: tags.has(tag, url))) }
                    .tag(Optional(tag))
            }
        }
        .pickerStyle(.palette)
        .paletteSelectionEffect(.custom)
    }
}

/// The filter above the page list: a dot for each tag the notebook's pages have. Clicking one shows
/// only the pages with that tag (its dot gets a ring, the others dim); clicking it again shows them all.
struct TagFilterDots: View {
    let tags: [PageTag]
    let active: PageTag?
    let toggle: (PageTag) -> Void

    static let dot: CGFloat = 9
    static let cell: CGFloat = 20
    /// From a cell's leading edge to its dot's.
    static var inset: CGFloat { (cell - dot) / 2 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tags) { tag in
                let on = active == tag
                Button { toggle(tag) } label: {
                    Circle()
                        .fill(tag.color)
                        .frame(width: Self.dot, height: Self.dot)
                        .opacity(active == nil || on ? 1 : 0.4)
                        .padding(3)
                        .overlay { Circle().strokeBorder(tag.color, lineWidth: 1.5).opacity(on ? 1 : 0) }
                        .frame(width: Self.cell, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(on ? "Show All Pages" : "Show Only Pages Tagged \(tag.name)")
                .accessibilityLabel("\(tag.name) tag")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityHint(on ? "Shows all pages" : "Shows only pages with this tag")
            }
        }
        .fixedSize()
    }
}
