import Foundation
import CoreGraphics

/// Reordering the sidebar's page list by dragging: where a dragged page would land, how far the
/// rows slide to open a gap for it, and the notebook's order once it's dropped. Pure, so it can be
/// tested; the sidebar measures the rows and draws the result.
enum PageReorder {
    /// Where a dragged page would land: in the pinned group or the rest, before the row at
    /// `index` of that group as shown without the dragged page.
    struct Target: Equatable {
        var pinned: Bool
        var index: Int
    }

    /// The list as laid out with nothing moved: the pinned rows, the hairline under them (only
    /// when both groups show), then the other rows.
    struct Layout {
        var pinned: [URL]
        var rest: [URL]
        /// Rows' frames as last drawn; only their heights count (rows never drawn are estimated).
        var frames: [URL: CGRect]
        /// The hairline's frame, once drawn (for its height).
        var hairline: CGRect?
        var spacing: CGFloat = 1
        var estimatedRowHeight: CGFloat = 30
        var estimatedHairlineHeight: CGFloat = 9

        /// The hairline shows when both groups do.
        var hasHairline: Bool { !pinned.isEmpty && !rest.isEmpty }

        fileprivate enum Item: Equatable {
            case row(URL)
            case hairline
        }

        fileprivate var items: [Item] {
            pinned.map(Item.row) + (hasHairline ? [.hairline] : []) + rest.map(Item.row)
        }

        fileprivate func height(_ item: Item) -> CGFloat {
            switch item {
            case .row(let url): frames[url]?.height ?? estimatedRowHeight
            case .hairline: hairline?.height ?? estimatedHairlineHeight
            }
        }

        /// Where each item sits with nothing moved, adding up the heights above it. (Only heights
        /// are taken from what was measured: a row the list hasn't drawn since the order changed
        /// still reports where it used to be.)
        fileprivate var tops: [CGFloat] {
            var tops: [CGFloat] = []
            var y: CGFloat = 0
            for item in items {
                tops.append(y)
                y += height(item) + spacing
            }
            return tops
        }
    }

    /// Where `page`, dragged to `y` (in the list's coordinates), would land: past the middle of
    /// another row (as the list lies with nothing moved), it goes to that row's far side, and past
    /// the hairline's middle, into the other group. Anywhere over its own row it stays put, so a
    /// page let go where it was picked up never moves.
    static func target(for page: URL, at y: CGFloat, in layout: Layout) -> Target {
        let items = layout.items
        let tops = layout.tops
        guard let source = items.firstIndex(of: .row(page)) else { return Target(pinned: false, index: 0) }
        func center(_ i: Int) -> CGFloat { tops[i] + layout.height(items[i]) / 2 }
        let pinnedGroup: Bool
        if layout.hasHairline, let line = items.firstIndex(of: .hairline) {
            pinnedGroup = y < center(line)
        } else {
            pinnedGroup = layout.pinned.contains(page)
        }
        var index = 0
        for (i, item) in items.enumerated() where i != source {
            guard case .row(let url) = item, layout.pinned.contains(url) == pinnedGroup else { continue }
            if center(i) < y { index += 1 }
        }
        return Target(pinned: pinnedGroup, index: index)
    }

    /// How far each row (and the hairline) slides while `page` is dragged to `target`: the rows
    /// below the dragged one close up, and those from the target on make room. The dragged row
    /// itself (drawn invisibly) moves into the gap, so it is already in place when dropped.
    static func offsets(for page: URL, target: Target?, in layout: Layout) -> (rows: [URL: CGFloat], hairline: CGFloat) {
        guard let target else { return ([:], 0) }
        let items = layout.items
        let tops = layout.tops
        guard let source = items.firstIndex(of: .row(page)) else { return ([:], 0) }
        let gap = layout.height(.row(page)) + layout.spacing
        // Where the gap goes among the items other than the dragged row.
        let others = items.indices.filter { $0 != source }
        let pinnedOthers = layout.pinned.filter { $0 != page }.count
        let hairline = layout.hasHairline ? 1 : 0
        let gapPosition = min(target.pinned ? min(target.index, pinnedOthers) : pinnedOthers + hairline + target.index, others.count)
        var rows: [URL: CGFloat] = [:]
        var hairlineOffset: CGFloat = 0
        for (position, i) in others.enumerated() {
            let offset = (i > source ? -gap : 0) + (position >= gapPosition ? gap : 0)
            switch items[i] {
            case .row(let url): rows[url] = offset
            case .hairline: hairlineOffset = offset
            }
        }
        // The gap's top: where the item now at its position sits once the list closes up.
        let gapTop: CGFloat
        if gapPosition < others.count {
            let i = others[gapPosition]
            gapTop = tops[i] - (i > source ? gap : 0)
        } else if let last = others.last {
            gapTop = tops[last] - (last > source ? gap : 0) + layout.height(items[last]) + layout.spacing
        } else {
            gapTop = tops[source]
        }
        rows[page] = gapTop - tops[source]
        return (rows, hairlineOffset)
    }

    /// Where to scroll a list that shows `height` of itself, at `offset` (between `minOffset` and
    /// `maxOffset`), while something is dragged at `pointer` (measured from the top of what
    /// shows): faster the nearer an edge it is, nil away from the edges or when it can't scroll further.
    static func autoscroll(pointer: CGFloat, height: CGFloat, offset: CGFloat, minOffset: CGFloat = 0, maxOffset: CGFloat,
                           edge: CGFloat = 28) -> CGFloat? {
        guard height > edge * 2 else { return nil }
        var step: CGFloat = 0
        if pointer < edge {
            step = -(2 + (edge - max(pointer, 0)) * 0.5)
        } else if pointer > height - edge {
            step = 2 + (min(pointer, height) - (height - edge)) * 0.5
        }
        guard step != 0 else { return nil }
        let to = min(max(minOffset, offset + step), max(minOffset, maxOffset))
        return abs(to - offset) < 0.5 ? nil : to
    }

    /// The notebook's whole order (pinned pages first) after `page` is dropped at `target`, and
    /// whether it is pinned there. `shown` are the groups as listed (perhaps filtered by a tag),
    /// `all` the notebook's whole groups in the order shown.
    static func drop(_ page: URL, at target: Target, shownPinned: [URL], shownRest: [URL],
                     allPinned: [URL], allRest: [URL]) -> (order: [URL], pinned: Bool) {
        let wasPinned = allPinned.contains(page)
        var pinned = allPinned.filter { $0 != page }
        var rest = allRest.filter { $0 != page }
        let shown = (target.pinned ? shownPinned : shownRest).filter { $0 != page }
        let group = target.pinned ? pinned : rest
        let index: Int
        if target.index < shown.count, let before = group.firstIndex(of: shown[max(0, target.index)]) {
            index = before
        } else if target.index > 0, let after = shown.last.flatMap({ group.firstIndex(of: $0) }) {
            index = after + 1
        } else if wasPinned == target.pinned, let original = (target.pinned ? allPinned : allRest).firstIndex(of: page) {
            // The only row shown in its group: it stays where it was among the others.
            index = min(original, group.count)
        } else {
            // Into a group with nothing shown: next to the hairline.
            index = target.pinned ? group.count : 0
        }
        if target.pinned { pinned.insert(page, at: index) } else { rest.insert(page, at: index) }
        return (pinned + rest, target.pinned)
    }
}
