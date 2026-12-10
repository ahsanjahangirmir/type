import Foundation

/// Where the lines of a page go when a stretch of it is replaced (a move, Tab on folded items, or the
/// undo of either): those before it stay, those after it shift by the change in length, and each line
/// in it goes where `moved` says. A line the edit adds or takes away goes nowhere.
struct EditLineMap {
    /// The stretch replaced, in the text before, and its length after.
    var range: NSRange
    var length: Int
    /// Where each line in the stretch starts, before and after.
    var moved: [Int: Int]

    init(range: NSRange, length: Int, moved: [Int: Int]) {
        self.range = range
        self.length = length
        self.moved = moved
    }

    /// The lines of `text` in `range` (which starts a line), each where `map` takes its start.
    init(_ range: NSRange, length: Int, in text: NSString, map: (Int) -> Int) {
        var moved: [Int: Int] = [:]
        var at = range.location
        while at < NSMaxRange(range) {
            moved[at] = map(at)
            at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0)))
        }
        self.init(range: range, length: length, moved: moved)
    }

    /// Line by line in order, for an edit that changes lines where they are (indenting them, say): `old`,
    /// at `range`, replaced with `new`. No line in it goes anywhere when the two have different counts of lines.
    init(inPlace range: NSRange, old: NSString, new: NSString) {
        func starts(_ s: NSString) -> [Int] {
            var out = [0]
            var at = 0
            while true {
                let r = s.range(of: "\n", options: .literal, range: NSRange(location: at, length: s.length - at))
                guard r.location != NSNotFound, r.location + 1 < s.length else { break }
                out.append(r.location + 1)
                at = r.location + 1
            }
            return out
        }
        let a = starts(old), b = starts(new)
        let moved = a.count == b.count ? Dictionary(uniqueKeysWithValues: zip(a, b).map { (range.location + $0, range.location + $1) }) : [:]
        self.init(range: range, length: new.length, moved: moved)
    }

    /// Where the line starting at `p` starts after the edit; nil for a line it took away.
    func callAsFunction(_ p: Int) -> Int? {
        if p < range.location { return p }
        if p >= NSMaxRange(range) { return p + length - range.length }
        return moved[p]
    }

    /// The same lines, the other way (for undoing the edit).
    var inverse: EditLineMap {
        EditLineMap(range: NSRange(location: range.location, length: length), length: range.length,
                    moved: Dictionary(moved.map { ($0.value, $0.key) }, uniquingKeysWith: min))
    }
}

/// Moving blocks (⌥⌘↑ / ⌥⌘↓, see `moveBlocks` and BlockMover): what the folds do when blocks move.
extension TypeTextView {
    /// The folds after `range` is replaced with `text` (a move, Tab on folded items, or the undo of either),
    /// each following its heading or list item where `lines` takes it, and the lines each then hides (by
    /// default, the folds now). A fold stays only while it hides the same lines as before, still right under
    /// its own, and its section takes in nothing new below them: one the edit would make hide more (a block
    /// moved in under a folded heading, or a paragraph moved up past its own heading into it) opens, so an edit
    /// never hides text; so does one whose lines it splits up or rearranges (the undo of a move made inside a
    /// section folded since), so what changes shows. A fold keeps to exactly the lines it hid, so lines
    /// written below it since it closed (which its section took in, and which show) stay in sight, and may
    /// move about or leave its section, without opening it.
    func foldsCarried(replacing range: NSRange, with text: String, lines: EditLineMap,
                      folds: Set<Int>? = nil, hidden: [Int: NSRange]? = nil) -> (folds: Set<Int>, hidden: [Int: NSRange]) {
        let folds = folds ?? outlining.folds, hidden = hidden ?? outlining.hidden
        let ns = string as NSString
        guard !folds.isEmpty, NSMaxRange(range) <= ns.length else { return ([], [:]) }
        let new = ns.replacingCharacters(in: range, with: text) as NSString
        let oldMap = BlockMap(ns), newMap = BlockMap(new)
        func line(_ s: NSString, _ at: Int) -> NSRange { s.lineRange(for: NSRange(location: at, length: 0)) }
        func blank(_ s: NSString, _ r: NSRange) -> Bool { s.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var kept = Set<Int>()
        var keptHidden: [Int: NSRange] = [:]
        for anchor in folds {
            guard let section = oldMap.foldRange(at: anchor) else { continue }
            let was = hidden[anchor] ?? section
            guard was.length > 0, NSMaxRange(was) <= NSMaxRange(section), let moved = lines(anchor),
                  let after = newMap.foldRange(at: moved) else { continue }
            // Its hidden lines, one after another right under its own line, as before.
            var end = after.location, at = was.location, whole = true
            while at < NSMaxRange(was) {
                guard end < new.length, lines(at) == end else { whole = false; break }
                end = NSMaxRange(line(new, end))
                at = NSMaxRange(line(ns, at))
            }
            guard whole, end <= NSMaxRange(after) else { continue }
            // Below them its section takes in nothing new: each line that shows there now showed there before.
            var before = Set<Int>()
            at = NSMaxRange(was)
            while at < NSMaxRange(section) {
                if let p = lines(at) { before.insert(p) }
                at = NSMaxRange(line(ns, at))
            }
            at = end
            var nothingNew = true
            while at < NSMaxRange(after) {
                let l = line(new, at)
                if !blank(new, l), !before.contains(at) { nothingNew = false; break }
                at = NSMaxRange(l)
            }
            guard nothingNew else { continue }
            kept.insert(moved)
            keptHidden[moved] = NSRange(location: after.location, length: end - after.location)
        }
        return (kept, keptHidden)
    }

    /// Before `range` is replaced with `text` (a move, or its undo): boards and diagrams keep their
    /// views, each with its own state (collapsed columns, folded cards, the room it measured, its
    /// drawing), when blocks swap places. Their views go by order on the page, so they are put in
    /// the order the blocks will come in: each where `lines` takes its first line (a board or diagram
    /// starts a line, and moves whole, inside a moved section too), or else found in the new text by
    /// its own source.
    func carryBlockViews(replacing range: NSRange, with text: String, lines: EditLineMap? = nil) {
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
                // Two blocks written alike (two boards copied from one) are told apart by where they go.
                if let p = lines?(r.location) { out.append(p); continue }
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
