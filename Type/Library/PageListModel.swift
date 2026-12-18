import Foundation

/// One cache per sidebar. Editing keeps pages in place until the notebook or sort changes.
@MainActor
final class PageListModel {
    private struct Key: Equatable {
        let notebook: URL?
        let sort: PageSort
        let filter: PageTag?
        let pages, arrangement, tags: Int
    }

    struct Lists {
        let all, shown: PageGroups
        let urls: [URL]
        let inUse: [PageTag]
        let stamp: Int
        let items: [PageGroups.Placed]
    }

    private var key: Key?
    private var value: Lists?
    private var previous: [String] = []

    func lists(library: LibraryStore, notebook: URL?, sort: PageSort, filter: PageTag?) -> Lists {
        let arrangement = library.arrangement
        let new = Key(notebook: notebook, sort: sort, filter: filter, pages: library.pagesVersion,
                      arrangement: arrangement.version, tags: library.tags.version)
        if key == new, let value { return value }
        if key?.notebook != notebook || key?.sort != sort { previous = [] }

        let sorted = library.pages(in: notebook, sort: sort)
        let pins = arrangement.pins
        let arranged = Set(sort == .manual ? notebook.map(arrangement.order(for:)) ?? [] : [])
        let renames = Dictionary(library.renames.map { ($0.key.path, $0.value.path) }, uniquingKeysWith: { a, _ in a })

        func stable(_ pages: [PageInfo]) -> [PageInfo] {
            guard !previous.isEmpty, pages.count > 1 else { return pages }
            let byPath = Dictionary(pages.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            return LibrarySidebar.stableOrder(previous: previous, sorted: pages.map(\.path), renames: renames)
                .compactMap { byPath[$0] }
        }

        func group(_ pages: [PageInfo]) -> [PageInfo] {
            guard sort == .manual else { return stable(pages) }
            // Manual sorting puts unarranged pages first. Only those keep their previous places.
            let fresh = pages.prefix { !arranged.contains($0.name) }
            return stable(Array(fresh)) + pages.dropFirst(fresh.count)
        }

        let all = PageGroups(pinned: group(sorted.filter { pins.contains($0.path) }),
                             rest: group(sorted.filter { !pins.contains($0.path) }))
        previous = all.all.map(\.path)
        let byPath = library.tags.byPath
        var used = Set<String>()
        for path in previous {
            if let tags = byPath[path] { used.formUnion(tags) }
        }
        func filtered(_ pages: [PageInfo]) -> [PageInfo] {
            guard let filter else { return pages }
            return pages.filter { byPath[$0.path]?.contains(filter.rawValue) == true }
        }
        let shown = PageGroups(pinned: filtered(all.pinned), rest: filtered(all.rest))
        let result = Lists(all: all, shown: shown, urls: shown.all.map(\.url),
                           inUse: PageTag.allCases.filter { used.contains($0.rawValue) }, stamp: (value?.stamp ?? 0) + 1,
                           items: shown.placed())
        key = new
        value = result
        return result
    }
}
