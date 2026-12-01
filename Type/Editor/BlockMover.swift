import Foundation

/// Moving blocks up and down past their neighbour (⌥⌘↑ / ⌥⌘↓), worked out as one edit of the text.
/// The blank lines between blocks stay where they were, list items stay in their list at their level,
/// and a numbered list keeps counting in order.
enum BlockMover {
    enum Direction { case up, down }

    struct Move {
        /// The text replaced, and what replaces it.
        var range: NSRange
        var text: String
        /// Where the selection goes (it stays on the moved blocks).
        var selection: NSRange
        /// The moved blocks and the block they passed, before and after (without their last newline).
        var moved: NSRange
        var neighbour: NSRange
        var oldMoved: NSRange
        var oldNeighbour: NSRange
        /// Where a location in the old text ends up.
        var map: (Int) -> Int
    }

    /// What can move at `selection`, or nil when nothing does (the edge of the page, its list, or the zoomed section).
    /// `folded` holds the anchors of folded headings: a folded section moves as one block. `limit` keeps the
    /// move inside a range (the zoomed section, its heading excluded).
    static func move(in string: String, selection: NSRange, direction: Direction, folded: Set<Int> = [], limit: NSRange? = nil) -> Move? {
        let ns = string as NSString
        guard ns.length > 0 else { return nil }
        let map = BlockMap(ns)
        let first = min(selection.location, ns.length - 1)
        let last = min(selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location, ns.length - 1)
        func inside(_ r: NSRange) -> Bool {
            guard let limit else { return true }
            return r.location >= limit.location && NSMaxRange(r) <= NSMaxRange(limit)
        }

        var units: [NSRange] = []
        var neighbour: NSRange?
        var siblings: [Int] = []   // list items whose numbers follow their places (list moves only)

        if let a = map.itemIndex(containing: first), let b = map.itemIndex(containing: last), map.items[a].list == map.items[b].list,
           let (from, to) = commonSiblings(map, a, b) {
            let row = map.siblings(of: from)
            guard let i = row.firstIndex(of: from), let j = row.firstIndex(of: to) else { return nil }
            units = row[i...j].map { map.items[$0].range }
            let n = direction == .up ? i - 1 : j + 1
            guard row.indices.contains(n) else { return nil }
            neighbour = map.items[row[n]].range
            siblings = direction == .up ? Array(row[n...j]) : Array(row[i...n])
        } else {
            let blocks = map.blocks(folded: folded)
            let touched = blocks.indices.filter { NSIntersectionRange(blocks[$0].range, NSRange(location: first, length: last - first + 1)).length > 0 }
            guard let i = touched.first, let j = touched.last else { return nil }
            units = blocks[i...j].map(\.range)
            let n = direction == .up ? i - 1 : j + 1
            guard blocks.indices.contains(n) else { return nil }
            neighbour = blocks[n].range
        }
        guard let neighbour, let unitStart = units.first?.location, let lastUnit = units.last,
              inside(neighbour), units.allSatisfy(inside) else { return nil }

        func contentEnd(_ r: NSRange) -> Int {
            let end = NSMaxRange(r)
            return end > r.location && ns.character(at: end - 1) == 10 ? end - 1 : end
        }
        let unitEnd = contentEnd(lastUnit)
        let neighbourEnd = contentEnd(neighbour)
        let unit = NSRange(location: unitStart, length: unitEnd - unitStart)
        let other = NSRange(location: neighbour.location, length: neighbourEnd - neighbour.location)

        let region: NSRange
        let separator: NSRange
        let pieces: [NSRange]
        if direction == .up {
            region = NSRange(location: other.location, length: unitEnd - other.location)
            separator = NSRange(location: neighbourEnd, length: unitStart - neighbourEnd)
            pieces = [unit, separator, other]
        } else {
            region = NSRange(location: unitStart, length: neighbourEnd - unitStart)
            separator = NSRange(location: unitEnd, length: neighbour.location - unitEnd)
            pieces = [other, separator, unit]
        }
        // Where each piece starts in the new text.
        var starts: [Int] = []
        var at = region.location
        for p in pieces { starts.append(at); at += p.length }
        let unitPiece = direction == .up ? 0 : 2
        let shifted: (Int) -> Int = { p in
            // The moved blocks keep both their ends (a selection running to the end of the last one stays on it).
            let u = pieces[unitPiece]
            if p >= u.location && p <= NSMaxRange(u) { return p - u.location + starts[unitPiece] }
            for (k, piece) in pieces.enumerated() where p >= piece.location && p < NSMaxRange(piece) {
                return p - piece.location + starts[k]
            }
            return p
        }
        var text = pieces.map { ns.substring(with: $0) }.joined()

        // A numbered list keeps its numbers in order: each place keeps the number it had.
        var renumbers: [(location: Int, delta: Int)] = []   // in the shifted text
        if !siblings.isEmpty {
            let markers = siblings.compactMap { i -> (old: NSRange, number: String)? in
                let line = map.items[i].line
                guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) else { return nil }
                let marker = m.range(at: 2)
                let digits = NSRange(location: line.location + marker.location, length: marker.length - 1)
                guard digits.length > 0, ns.substring(with: digits).allSatisfy(\.isNumber) else { return nil }
                return (digits, ns.substring(with: digits))
            }
            if markers.count == siblings.count {
                let numbers = markers.map(\.number)   // in their old order, top to bottom
                let placed = markers.map { (new: shifted($0.old.location), length: $0.old.length) }.sorted { $0.new < $1.new }
                let mutable = NSMutableString(string: text)
                for (k, p) in placed.enumerated().reversed() {
                    let local = NSRange(location: p.new - region.location, length: p.length)
                    guard mutable.substring(with: local) != numbers[k] else { continue }
                    mutable.replaceCharacters(in: local, with: numbers[k])
                    renumbers.append((p.new, (numbers[k] as NSString).length - p.length))
                }
                text = mutable as String
            }
        }
        let mapped: (Int) -> Int = { p in
            let s = shifted(p)
            return s + renumbers.filter { $0.location < s }.reduce(0) { $0 + $1.delta }
        }
        let selStart = mapped(selection.location)
        let selEnd = mapped(NSMaxRange(selection))
        return Move(range: region, text: text,
                    selection: NSRange(location: selStart, length: max(0, selEnd - selStart)),
                    moved: NSRange(location: mapped(unit.location), length: mapped(NSMaxRange(unit)) - mapped(unit.location)),
                    neighbour: NSRange(location: mapped(other.location), length: mapped(NSMaxRange(other)) - mapped(other.location)),
                    oldMoved: unit, oldNeighbour: other, map: mapped)
    }

    /// The items at one level that hold `a` and `b` (climbing to their parents until they are siblings).
    private static func commonSiblings(_ map: BlockMap, _ a: Int, _ b: Int) -> (Int, Int)? {
        func chain(_ i: Int) -> [Int] {
            var out = [i]
            while let p = map.items[out.last!].parent { out.append(p) }
            return out.reversed()   // outermost first
        }
        let ca = chain(a), cb = chain(b)
        var depth = 0
        while depth < min(ca.count, cb.count), ca[depth] == cb[depth] { depth += 1 }
        if depth == ca.count || depth == cb.count {
            // One holds the other: move the outer one.
            let i = ca[max(0, depth - 1)]
            return (i, i)
        }
        guard map.items[ca[depth]].parent == map.items[cb[depth]].parent else { return nil }
        return (ca[depth], cb[depth])
    }
}
