import SwiftUI

/// A page's tags as small overlapping dots, as Finder shows them after a name.
struct TagDots: View {
    let tags: [PageTag]
    var size: CGFloat = 8

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(tags) { tag in
                Circle()
                    .fill(tag.color)
                    .overlay { Circle().strokeBorder(.black.opacity(0.14), lineWidth: 0.5) }
                    .frame(width: size, height: size)
            }
        }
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
                Label(tag.name, systemImage: tags.has(tag, url) ? "checkmark.circle.fill" : "circle.fill")
                    .tint(tag.color)
                    .tag(Optional(tag))
            }
        }
        .pickerStyle(.palette)
        .paletteSelectionEffect(.custom)
    }
}

/// The bottom bar's filter: a dot for each tag the notebook's pages have. Clicking one shows only
/// the pages with that tag (its dot gets a ring); clicking it again shows them all.
struct TagFilterDots: View {
    let tags: [PageTag]
    let active: PageTag?
    let toggle: (PageTag) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tags) { tag in
                let on = active == tag
                Button { toggle(tag) } label: {
                    Circle()
                        .fill(tag.color)
                        .frame(width: 10, height: 10)
                        .opacity(active == nil || on ? 1 : 0.45)
                        .padding(3)
                        .overlay { Circle().strokeBorder(tag.color, lineWidth: 1.5).opacity(on ? 1 : 0) }
                        .scaleEffect(on && !Motion.reduced ? 1.08 : 1)
                        .frame(width: 16, height: 32)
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
