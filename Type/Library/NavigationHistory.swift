import Foundation

/// A place in the library: a page, with where the caret and the scroll were.
struct HistoryEntry: Equatable {
    var page: URL
    var selection: NSRange
    var scrollY: CGFloat
}

/// Where a window has been, for Back and Forward. Visiting somewhere new clears Forward, like a browser.
struct NavigationHistory: Equatable {
    private(set) var back: [HistoryEntry] = []
    private(set) var forward: [HistoryEntry] = []
    static let limit = 100

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// Records `entry` as the place being left for somewhere new.
    mutating func push(_ entry: HistoryEntry) {
        // Leaving the same spot twice in a row adds nothing.
        if let last = back.last, last.page == entry.page, last.selection == entry.selection { back.removeLast() }
        back.append(entry)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
    }

    /// Steps back from `current`, which Forward then returns to.
    mutating func goBack(from current: HistoryEntry) -> HistoryEntry? {
        guard let entry = back.popLast() else { return nil }
        forward.append(current)
        return entry
    }

    /// Steps forward from `current`, which Back then returns to.
    mutating func goForward(from current: HistoryEntry) -> HistoryEntry? {
        guard let entry = forward.popLast() else { return nil }
        back.append(current)
        return entry
    }

    /// A page (or a notebook folder, with everything in it) moved: its entries follow it.
    mutating func relocate(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path, newPath = new.standardizedFileURL.path
        func move(_ e: HistoryEntry) -> HistoryEntry {
            let path = e.page.standardizedFileURL.path
            guard path == oldPath || path.hasPrefix(oldPath + "/") else { return e }
            var moved = e
            moved.page = URL(fileURLWithPath: newPath + path.dropFirst(oldPath.count))
            return moved
        }
        back = back.map(move)
        forward = forward.map(move)
    }

    /// Forgets entries for pages that no longer exist.
    mutating func prune(keeping exists: (URL) -> Bool) {
        back = back.filter { exists($0.page) }
        forward = forward.filter { exists($0.page) }
    }
}

/// Pages opened recently, most recent first, across every window (kept in memory only).
@MainActor
final class RecentPages {
    static let shared = RecentPages()
    private(set) var urls: [URL] = []

    func visited(_ url: URL) {
        let url = url.standardizedFileURL
        urls.removeAll { $0 == url }
        urls.insert(url, at: 0)
        if urls.count > 50 { urls.removeLast(urls.count - 50) }
    }

    func relocate(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path, newPath = new.standardizedFileURL.path
        urls = urls.map { url in
            let path = url.path
            guard path == oldPath || path.hasPrefix(oldPath + "/") else { return url }
            return URL(fileURLWithPath: newPath + path.dropFirst(oldPath.count))
        }
    }
}
