import Foundation

/// Moving blocks (⌥⌘↑ / ⌥⌘↓, see `moveBlocks` and BlockMover): what the folds do when blocks move.
extension TypeTextView {
    /// The folds after `move`, each following its heading or list item, and the lines each then hides.
    /// A fold stays only while it hides the same lines as before and its section takes in nothing new:
    /// one the move would make hide more (a block moved in under a folded heading, or the lines under a
    /// heading moved up past it) opens, so a move never hides text. A fold keeps to exactly the lines it
    /// hid, so lines written below it since it closed (which its section took in, and which show) stay
    /// in sight and leave it folded.
    func foldsKept(by move: BlockMover.Move) -> (folds: Set<Int>, hidden: [Int: NSRange]) {
        guard !outlining.folds.isEmpty else { return ([], [:]) }
        let ns = string as NSString
        let new = ns.replacingCharacters(in: move.range, with: move.text) as NSString
        let oldMap = BlockMap(ns), newMap = BlockMap(new)
        var folds = Set<Int>()
        var hidden: [Int: NSRange] = [:]
        for anchor in outlining.folds {
            guard let section = oldMap.foldRange(at: anchor) else { continue }
            let was = outlining.hidden[anchor] ?? section
            let moved = move.map(anchor)
            guard NSMaxRange(was) <= ns.length, NSMaxRange(was) <= NSMaxRange(section),
                  let after = newMap.foldRange(at: moved) else { continue }
            let now = NSRange(location: moved + (was.location - anchor), length: was.length)
            guard now.location == after.location, NSMaxRange(now) <= NSMaxRange(after),
                  ns.substring(with: was) == new.substring(with: now) else { continue }
            // What shows below the fold within its section must be what showed there before.
            let below = ns.substring(with: NSRange(location: NSMaxRange(was), length: NSMaxRange(section) - NSMaxRange(was)))
            let nowBelow = new.substring(with: NSRange(location: NSMaxRange(now), length: NSMaxRange(after) - NSMaxRange(now)))
            guard below == nowBelow else { continue }
            folds.insert(moved)
            hidden[moved] = now
        }
        return (folds, hidden)
    }

    /// Before `range` is replaced with `text` (a move, or its undo): boards and diagrams keep their
    /// views, each with its own state (collapsed columns, folded cards, the room it measured, its
    /// drawing), when blocks swap places. Their views go by order on the page, so they are put in
    /// the order the blocks will come in, each found in the new text by its own source.
    func carryBlockViews(replacing range: NSRange, with text: String) {
        let ns = string as NSString
        let new = text as NSString
        let delta = new.length - range.length
        /// Where each block (by its source range) starts after the edit, or nil when it can't be told.
        func places(_ ranges: [NSRange]) -> [Int]? {
            var taken: [NSRange] = []
            var out: [Int] = []
            for r in ranges {
                guard NSMaxRange(r) <= ns.length else { return nil }
                if NSMaxRange(r) <= range.location { out.append(r.location); continue }
                if r.location >= NSMaxRange(range) { out.append(r.location + delta); continue }
                guard NSIntersectionRange(r, range).length == r.length else { return nil }
                let source = ns.substring(with: r)
                var search = NSRange(location: 0, length: new.length)
                var found = NSRange(location: NSNotFound, length: 0)
                while search.length > 0 {
                    let f = new.range(of: source, options: .literal, range: search)
                    guard f.location != NSNotFound else { break }
                    if !taken.contains(where: { NSIntersectionRange($0, f).length > 0 }) { found = f; break }
                    search = NSRange(location: f.location + 1, length: new.length - f.location - 1)
                }
                guard found.location != NSNotFound else { return nil }
                taken.append(found)
                out.append(range.location + found.location)
            }
            return out
        }
        /// The order the blocks come in after the edit, by their place now (nil: as they are).
        func order(_ ranges: [NSRange]) -> [Int]? {
            guard ranges.count > 1, let after = places(ranges) else { return nil }
            let order = after.indices.sorted { after[$0] < after[$1] }
            return order == Array(after.indices) ? nil : order
        }
        if !boardRunsStale, boardViews.count == boardSpecs.count, let order = order(boardSpecs.map(\.range)) {
            boardViews = order.map { boardViews[$0] }
            var heights: [Int: CGFloat] = [:]
            for (k, i) in order.enumerated() {
                heights[k] = boardHeights[i]
                // A board's room glides by its place on the page: one that changes place ends its glide
                // (the restyle of the moved lines gives it the room it was going to).
                if k != i { boardHeightAnimations.removeValue(forKey: i)?.invalidate() }
            }
            boardHeights = heights
        }
        if diagramViews.count == diagramRuns.count, let order = order(diagramRuns.map(\.spec.block)) {
            diagramViews = order.map { diagramViews[$0] }
        }
    }
}
