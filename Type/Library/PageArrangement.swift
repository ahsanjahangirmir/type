import Foundation
import SwiftUI

/// How each notebook's pages are ordered, and which pages are pinned to the top of their list.
/// Kept in Type's settings by path (like tags and goals), never in the library folder. The library
/// carries it along when a page or notebook is renamed, moved, duplicated, trashed or put back.
@MainActor
final class PageArrangement: ObservableObject {
    static let shared = PageArrangement(defaults: .standard)
    static let sortsKey = "notebookPageSorts"
    static let ordersKey = "notebookPageOrders"
    static let pinsKey = "pinnedPages"

    private let defaults: UserDefaults
    private(set) var version = 0
    /// Notebook path → the sort picked for it in the sidebar. A notebook with none uses the
    /// default in Settings.
    @Published private(set) var sorts: [String: String] { didSet { version += 1 } }
    /// Notebook path → its pages' file names in the order they were arranged by hand.
    @Published private(set) var orders: [String: [String]] { didSet { version += 1 } }
    /// Paths of pinned pages.
    @Published private(set) var pins: Set<String> { didSet { version += 1 } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        sorts = (defaults.dictionary(forKey: Self.sortsKey) as? [String: String]) ?? [:]
        orders = (defaults.dictionary(forKey: Self.ordersKey) as? [String: [String]]) ?? [:]
        pins = Set(defaults.stringArray(forKey: Self.pinsKey) ?? [])
    }

    private static func path(_ url: URL) -> String { url.standardizedFileURL.path }
    private static func notebookPath(of page: URL) -> String { path(page.deletingLastPathComponent()) }
    private static func name(_ url: URL) -> String { url.standardizedFileURL.lastPathComponent }

    // MARK: Sorting

    /// The sort the notebook's pages are shown in: the one picked for it, else `fallback`.
    func sort(for notebook: URL?, fallback: PageSort) -> PageSort {
        guard let notebook, let raw = sorts[Self.path(notebook)], let sort = PageSort(rawValue: raw) else { return fallback }
        return sort
    }

    func setSort(_ sort: PageSort, for notebook: URL) {
        let key = Self.path(notebook)
        guard sorts[key] != sort.rawValue else { return }
        var all = sorts
        all[key] = sort.rawValue
        sorts = all
        persist()
    }

    /// The notebook's pages' file names, in the order they were arranged (empty when never arranged).
    func order(for notebook: URL) -> [String] { orders[Self.path(notebook)] ?? [] }

    /// Arranges the notebook's pages in `pages`' order and shows them that way (Manual).
    func arrange(_ pages: [URL], in notebook: URL) {
        arrange(names: pages.map(Self.name), in: notebook)
    }

    func arrange(names: [String], in notebook: URL) {
        let key = Self.path(notebook)
        guard orders[key] != names || sorts[key] != PageSort.manual.rawValue else { return }
        orders[key] = names
        if sorts[key] != PageSort.manual.rawValue { sorts[key] = PageSort.manual.rawValue }
        persist()
    }

    /// `pages` in the hand-arranged `order`. Pages never arranged (new, or added from outside)
    /// come first, newest first.
    nonisolated static func manuallyOrdered(_ pages: [PageInfo], by order: [String]) -> [PageInfo] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var arranged: [(Int, PageInfo)] = []
        var fresh: [PageInfo] = []
        for page in pages {
            if let index = rank[page.name] { arranged.append((index, page)) }
            else { fresh.append(page) }
        }
        fresh.sort {
            $0.modified != $1.modified ? $0.modified > $1.modified : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return fresh + arranged.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: Pins

    func isPinned(_ url: URL) -> Bool { pins.contains(Self.path(url)) }

    func setPinned(_ pinned: Bool, _ url: URL) {
        let key = Self.path(url)
        guard pins.contains(key) != pinned else { return }
        if pinned { pins.insert(key) } else { pins.remove(key) }
        persist()
    }

    func togglePin(_ url: URL) { setPinned(!isPinned(url), url) }

    // MARK: Following the library

    /// A page was made at `url`: it starts unpinned and, in a notebook arranged by hand, at the top.
    func pageCreated(_ url: URL) {
        var changed = pins.remove(Self.path(url)) != nil
        changed = place(Self.name(url), in: Self.notebookPath(of: url), at: 0) || changed
        if changed { persist() }
    }

    /// A page was renamed in its notebook: it keeps its pin and its place.
    func pageRenamed(from old: URL, to new: URL) {
        guard Self.path(old) != Self.path(new) else { return }
        var changed = movePin(from: old, to: new)
        let key = Self.notebookPath(of: old)
        if var names = orders[key] {
            let oldName = Self.name(old), newName = Self.name(new)
            // A name left behind by a page gone from here gives way to this one.
            names.removeAll { $0 == newName }
            if let i = names.firstIndex(of: oldName) { names[i] = newName } else { names.insert(newName, at: 0) }
            if names != orders[key] { orders[key] = names; changed = true }
        }
        if changed { persist() }
    }

    /// A page moved to another notebook: its pin goes with it, and it lands at the top of the new
    /// notebook's arrangement.
    func pageMoved(from old: URL, to new: URL) {
        guard Self.path(old) != Self.path(new) else { return }
        var changed = movePin(from: old, to: new)
        let oldKey = Self.notebookPath(of: old)
        if var names = orders[oldKey], names.contains(Self.name(old)) {
            names.removeAll { $0 == Self.name(old) }
            orders[oldKey] = names
            changed = true
        }
        changed = place(Self.name(new), in: Self.notebookPath(of: new), at: 0) || changed
        if changed { persist() }
    }

    /// A page was duplicated: the copy sits right after the original, unpinned.
    func pageCopied(from original: URL, to copy: URL) {
        var changed = pins.remove(Self.path(copy)) != nil
        let key = Self.notebookPath(of: copy)
        if let names = orders[key] {
            let index = names.firstIndex(of: Self.name(original)).map { $0 + 1 } ?? 0
            changed = place(Self.name(copy), in: key, at: index) || changed
        }
        if changed { persist() }
    }

    /// A page went to the Trash (at `trashed`, when known). Its pin waits there for Undo to bring
    /// back; its place in the arrangement is kept for the same reason.
    func pageTrashed(_ url: URL, to trashed: URL?) {
        let changed = trashed.map { movePin(from: url, to: $0) } ?? (pins.remove(Self.path(url)) != nil)
        if changed { persist() }
    }

    /// A page came back from the Trash to `restored`: its pin comes with it. Back under its old
    /// name it takes its old place; under a new one, the top.
    func pageRestored(from trashed: URL, to restored: URL) {
        var changed = movePin(from: trashed, to: restored)
        let key = Self.notebookPath(of: restored)
        if let names = orders[key], !names.contains(Self.name(restored)) {
            changed = place(Self.name(restored), in: key, at: 0) || changed
        }
        if changed { persist() }
    }

    /// A notebook was renamed: its sort, arrangement and pins go with it.
    func notebookRenamed(from old: URL, to new: URL) {
        let oldKey = Self.path(old), newKey = Self.path(new)
        guard oldKey != newKey else { return }
        var changed = false
        if let sort = sorts.removeValue(forKey: oldKey) { sorts[newKey] = sort; changed = true }
        if let names = orders.removeValue(forKey: oldKey) { orders[newKey] = names; changed = true }
        let moved = pins.filter { $0.hasPrefix(oldKey + "/") }
        if !moved.isEmpty {
            pins.subtract(moved)
            pins.formUnion(moved.map { newKey + $0.dropFirst(oldKey.count) })
            changed = true
        }
        if changed { persist() }
    }

    /// A notebook is gone (or new at a path one used to have): nothing is kept for it.
    func forgetNotebook(_ url: URL) {
        let key = Self.path(url)
        var changed = sorts.removeValue(forKey: key) != nil
        changed = orders.removeValue(forKey: key) != nil || changed
        let gone = pins.filter { $0.hasPrefix(key + "/") }
        if !gone.isEmpty { pins.subtract(gone); changed = true }
        if changed { persist() }
    }

    // MARK: Helpers

    /// Puts `name` at `index` of the notebook's arrangement (when it has one), taking out any
    /// copy of it already there. Returns whether anything changed.
    private func place(_ name: String, in notebook: String, at index: Int) -> Bool {
        guard var names = orders[notebook] else { return false }
        names.removeAll { $0 == name }
        names.insert(name, at: min(max(0, index), names.count))
        guard names != orders[notebook] else { return false }
        orders[notebook] = names
        return true
    }

    private func movePin(from old: URL, to new: URL) -> Bool {
        let was = pins.remove(Self.path(old)) != nil
        // Only the page that was pinned is pinned at `new` afterwards.
        let stale = pins.remove(Self.path(new)) != nil
        if was { pins.insert(Self.path(new)) }
        return was || stale
    }

    private func persist() {
        // The test host shares the app's preferences: never write the user's arrangement from a test.
        if defaults === UserDefaults.standard, AppSettings.isTestHost { return }
        defaults.set(sorts, forKey: Self.sortsKey)
        defaults.set(orders, forKey: Self.ordersKey)
        defaults.set(pins.sorted(), forKey: Self.pinsKey)
    }
}
