import SwiftUI
import AppKit

/// A page's colour tag, Finder's seven colours. Kept by Type (not on the file), for organising
/// pages inside notebooks.
enum PageTag: String, CaseIterable, Identifiable, Hashable {
    case red, orange, yellow, green, blue, purple, gray

    var id: String { rawValue }

    var name: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .gray: "Gray"
        }
    }

    /// The tag's dot for the page menu: Finder's size, drawn centred in its own square (a symbol
    /// image sits off centre in a menu's palette), with a check when the page has the tag.
    func menuDot(tagged: Bool) -> NSImage {
        let color = nsColor
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.setFill()
            dot.fill()
            if tagged, let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 7, weight: .bold).applying(.init(paletteColors: [.white]))) {
                let s = check.size
                check.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            }
            return true
        }
        image.accessibilityDescription = tagged ? "\(name), on" : name
        return image
    }

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }
}

/// Which colour tags each page has, kept in Type's settings by the page's path (like writing
/// goals). The library carries them along when a page or notebook is renamed, moved, duplicated,
/// trashed or put back.
@MainActor
final class PageTags: ObservableObject {
    static let shared = PageTags(defaults: .standard)
    static let key = "pageTags"

    private let defaults: UserDefaults
    /// Page path → its tags' raw values, in `PageTag` order.
    @Published private(set) var byPath: [String: [String]] { didSet { version += 1 } }
    private(set) var version = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
        byPath = (defaults.dictionary(forKey: Self.key) as? [String: [String]]) ?? [:]
    }

    private static func path(_ url: URL) -> String { url.standardizedFileURL.path }

    /// The page's tags, in Finder's order.
    func tags(for url: URL) -> [PageTag] {
        tags(path: Self.path(url))
    }

    func tags(path: String) -> [PageTag] {
        guard let raw = byPath[path] else { return [] }
        return PageTag.allCases.filter { raw.contains($0.rawValue) }
    }

    func has(_ tag: PageTag, _ url: URL) -> Bool { byPath[Self.path(url)]?.contains(tag.rawValue) == true }

    func set(_ tags: Set<PageTag>, for url: URL) {
        let raw = PageTag.allCases.filter(tags.contains).map(\.rawValue)
        let path = Self.path(url)
        guard (byPath[path] ?? []) != raw else { return }
        var all = byPath
        all[path] = raw.isEmpty ? nil : raw
        save(all)
    }

    func toggle(_ tag: PageTag, for url: URL) {
        var tags = Set(self.tags(for: url))
        if !tags.insert(tag).inserted { tags.remove(tag) }
        set(tags, for: url)
    }

    /// The tags any of `pages` has, in Finder's order.
    func inUse(among pages: [URL]) -> [PageTag] {
        var used = Set<String>()
        for url in pages { used.formUnion(byPath[Self.path(url)] ?? []) }
        return PageTag.allCases.filter { used.contains($0.rawValue) }
    }

    /// A page or notebook folder moved from `old` to `new`: its tags (and its pages') go with it,
    /// and only they are at `new` afterwards (never tags left there by something gone before).
    func move(from old: URL, to new: URL) {
        let oldPath = Self.path(old), newPath = Self.path(new)
        guard oldPath != newPath else { return }
        var all = Self.removing(newPath, from: byPath)
        for (path, tags) in byPath where Self.isWithin(path, oldPath) {
            all[path] = nil
            all[newPath + path.dropFirst(oldPath.count)] = tags
        }
        if all != byPath { save(all) }
    }

    /// A page was copied to `copy`: the copy has the same tags, as in Finder.
    func copy(from original: URL, to copy: URL) {
        let copyPath = Self.path(copy)
        var all = Self.removing(copyPath, from: byPath)
        all[copyPath] = byPath[Self.path(original)]
        if all != byPath { save(all) }
    }

    /// A page or notebook that is gone (or new): no tags at its path or under it.
    func forget(_ url: URL) {
        let all = Self.removing(Self.path(url), from: byPath)
        if all != byPath { save(all) }
    }

    private static func isWithin(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }

    private static func removing(_ root: String, from all: [String: [String]]) -> [String: [String]] {
        all.filter { !isWithin($0.key, root) }
    }

    private func save(_ all: [String: [String]]) {
        byPath = all
        defaults.set(all, forKey: Self.key)
    }
}
