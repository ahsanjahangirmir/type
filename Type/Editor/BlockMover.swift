import Foundation

/// Moving blocks up and down past their neighbour (⌥⌘↑ / ⌥⌘↓), worked out as one edit of the text.
/// The blank lines between blocks stay where they were, list items stay in their list at their level,
/// and a numbered list keeps counting in order. A move never joins blocks: where one would land right
/// against another and read as one with it (two paragraphs with no blank line between), a blank line
/// goes between them.
///
/// What moves:
/// - A list item moves with the lines nested under it, among the items of its list at its level. At
///   the first or last of them it stays (it never leaves its list or its parent item).
/// - A whole list (a one-item list, or a selection holding every item of a list) is one block: it moves
///   past the blocks around it. Anything else passing a list passes all of it, never splitting it.
/// - A folded section is one block (its heading and everything under it); an unfolded heading is a
///   line of its own.
/// - A bulleted and a numbered list next to each other are two lists.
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

    /// The blocks a press would move (their lines, without the last newline) and the block they would
    /// pass, which is nil at an edge (the page's, the list's or the limit's): there they only nudge.
    struct Plan {
        var units: NSRange
        var neighbour: NSRange?
        /// List items whose numbers follow their places (moves within a list only).
        var siblings: [Int] = []
    }

    /// What can move at `selection`, or nil when nothing does (the edge of the page, its list, or the zoomed section).
    /// `folded` holds the anchors of folded headings: a folded section moves as one block. `limit` keeps the
    /// move inside a range (the zoomed section, its heading excluded).
    static func move(in string: String, selection: NSRange, direction: Direction, folded: Set<Int> = [],
                     hidden: [Int: NSRange] = [:], limit: NSRange? = nil) -> Move? {
        let ns = string as NSString
        let map = BlockMap(ns)
        guard let plan = plan(map, selection: selection, direction: direction, folded: folded, hidden: hidden, limit: limit),
              let neighbour = plan.neighbour else { return nil }
        let unit = plan.units, other = neighbour

        let region: NSRange
        let separator: NSRange
        let pieces: [NSRange]
        if direction == .up {
            region = NSRange(location: other.location, length: NSMaxRange(unit) - other.location)
            separator = NSRange(location: NSMaxRange(other), length: unit.location - NSMaxRange(other))
            pieces = [unit, separator, other]
        } else {
            region = NSRange(location: unit.location, length: NSMaxRange(other) - unit.location)
            separator = NSRange(location: NSMaxRange(unit), length: other.location - NSMaxRange(unit))
            pieces = [other, separator, unit]
        }
        // Blank lines the move adds where it would otherwise join blocks (list items stay as tight as their list).
        let gaps = plan.siblings.isEmpty && !isNestedItem(map, unit) ? spacing(ns, region: region, pieces: pieces) : Spacing()
        // Where each piece starts in the new text.
        var starts: [Int] = []
        var at = region.location + (gaps.above ? 1 : 0)
        for (k, p) in pieces.enumerated() { starts.append(at); at += p.length + (k == 1 && gaps.between ? 1 : 0) }
        let unitPiece = direction == .up ? 0 : 2, otherPiece = 2 - unitPiece
        /// Where `p` goes; with `piece`, a location at that piece's end stays at its end.
        func shifted(_ p: Int, end piece: Int? = nil) -> Int {
            if let k = piece, p == NSMaxRange(pieces[k]) { return p - pieces[k].location + starts[k] }
            for (k, piece) in pieces.enumerated() where p >= piece.location && p < NSMaxRange(piece) {
                return p - piece.location + starts[k]
            }
            return p < region.location ? p : p + gaps.added
        }
        var text = gaps.text(ns, pieces)

        // A numbered list keeps its numbers in order: each place keeps the number it had.
        var renumbers: [(location: Int, delta: Int)] = []   // in the shifted text
        if !plan.siblings.isEmpty {
            let markers = plan.siblings.compactMap { i -> (old: NSRange, number: String)? in
                let line = map.items[i].line
                guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) else { return nil }
                let marker = m.range(at: 2)
                let digits = NSRange(location: line.location + marker.location, length: marker.length - 1)
                guard digits.length > 0, ns.substring(with: digits).allSatisfy(\.isNumber) else { return nil }
                return (digits, ns.substring(with: digits))
            }
            if markers.count == plan.siblings.count {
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
        func mapped(_ p: Int, end piece: Int? = nil) -> Int {
            let s = shifted(p, end: piece)
            return s + renumbers.filter { $0.location < s }.reduce(0) { $0 + $1.delta }
        }
        let moved = NSRange(location: mapped(unit.location), length: mapped(NSMaxRange(unit), end: unitPiece) - mapped(unit.location))
        let passed = NSRange(location: mapped(other.location), length: mapped(NSMaxRange(other), end: otherPiece) - mapped(other.location))

        // The selection stays on the moved blocks: blank lines it took in around them are left behind,
        // and a selection running past their last line still ends after it (when a newline follows it).
        let newLength = ns.length + gaps.added + renumbers.reduce(0) { $0 + $1.delta }
        let newlineFollows: Bool = {
            if direction == .up { return true }   // the blank lines (or the newline) before the neighbour follow
            return NSMaxRange(other) < ns.length  // the neighbour's own last newline
        }()
        let start = selection.location <= unit.location ? moved.location
            : selection.location >= NSMaxRange(unit) ? NSMaxRange(moved) : mapped(selection.location)
        var end = NSMaxRange(selection) <= unit.location ? moved.location
            : NSMaxRange(selection) <= NSMaxRange(unit) ? mapped(NSMaxRange(selection), end: unitPiece)
            : NSMaxRange(moved) + (newlineFollows ? 1 : 0)
        end = min(max(end, start), newLength)
        return Move(range: region, text: text,
                    selection: NSRange(location: start, length: end - start),
                    moved: moved, neighbour: passed, oldMoved: unit, oldNeighbour: other, map: { mapped($0) })
    }

    /// Blank lines a move adds so it never joins blocks: above the pair, between them, below them.
    struct Spacing {
        var above = false, between = false, below = false
        var added: Int { [above, between, below].filter { $0 }.count }

        /// The pair's new text: `pieces` (the block now first, the gap, the block now second) with the blank lines.
        func text(_ ns: NSString, _ pieces: [NSRange]) -> String {
            (above ? "\n" : "") + ns.substring(with: pieces[0]) + ns.substring(with: pieces[1]) + (between ? "\n" : "")
                + ns.substring(with: pieces[2]) + (below ? "\n" : "")
        }
    }

    /// Where a block would land right against another (no blank line between) and read as one block with
    /// it, as two paragraphs do, a blank line goes between them. Blocks that join across a blank line
    /// too (two lists of one kind) are left as they come.
    static func spacing(_ ns: NSString, region: NSRange, pieces: [NSRange]) -> Spacing {
        func blank(_ line: NSRange) -> Bool { ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let end = NSMaxRange(region)
        let touchesAbove = region.location > 0 && !blank(ns.lineRange(for: NSRange(location: region.location - 1, length: 0)))
        let touchesBelow = end + 1 < ns.length && !blank(ns.lineRange(for: NSRange(location: end + 1, length: 0)))
        let touchesBetween = pieces[1].length == 1
        guard touchesAbove || touchesBetween || touchesBelow else { return Spacing() }
        /// Which of the three meetings start a new block in the text the move makes with `gaps`.
        func apart(_ gaps: Spacing) -> (above: Bool, between: Bool, below: Bool) {
            let new = ns.replacingCharacters(in: region, with: gaps.text(ns, pieces)) as NSString
            let starts = Set(blocks(BlockMap(new), folded: []).map(\.location))
            let first = region.location + (gaps.above ? 1 : 0)
            let second = first + pieces[0].length + pieces[1].length + (gaps.between ? 1 : 0)
            let next = end + 1 + gaps.added
            return (starts.contains(first), starts.contains(second), starts.contains(next))
        }
        let tight = apart(Spacing())
        var gaps = Spacing(above: touchesAbove && !tight.above, between: touchesBetween && !tight.between,
                           below: touchesBelow && !tight.below)
        guard gaps.added > 0 else { return gaps }
        // Only where the blank line keeps them apart.
        let spaced = apart(gaps)
        gaps.above = gaps.above && spaced.above
        gaps.between = gaps.between && spaced.between
        gaps.below = gaps.below && spaced.below
        return gaps
    }

    /// The unit is a list item under another (its moves keep to its list, as tight or loose as it is).
    private static func isNestedItem(_ map: BlockMap, _ range: NSRange) -> Bool {
        guard let i = map.itemIndex(at: range.location) else { return false }
        return map.items[i].parent != nil
    }

    /// The blocks at `selection` and the block they would pass `direction`; nil when no block is there
    /// (a blank line, an empty page). Ranges are whole lines without their last newline.
    static func plan(_ map: BlockMap, selection: NSRange, direction: Direction, folded: Set<Int> = [],
                     hidden: [Int: NSRange] = [:], limit: NSRange? = nil) -> Plan? {
        let ns = map.text
        guard ns.length > 0 else { return nil }
        var first = selection.location, last = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        // A caret after a final newline is on the page's empty last line, where nothing is.
        if selection.length == 0, selection.location >= ns.length, ns.character(at: ns.length - 1) == 10 { return nil }
        first = min(first, ns.length - 1)
        last = min(max(last, first), ns.length - 1)
        // Blank lines at the selection's edges are the gaps between blocks, which stay where they are:
        // the blocks are the ones it holds (a list item selected with the blank line after it moves alone).
        if selection.length > 0 {
            func blank(_ p: Int) -> NSRange? {
                let line = ns.lineRange(for: NSRange(location: p, length: 0))
                return ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? line : nil
            }
            var a = first, b = last
            while a <= b, let line = blank(a) { a = NSMaxRange(line) }
            while b >= a, let line = blank(b) { b = line.location - 1 }
            if a <= b { first = a; last = b }
        }
        func inside(_ r: NSRange) -> Bool {
            guard let limit else { return true }
            return r.location >= limit.location && NSMaxRange(r) <= NSMaxRange(limit)
        }
        func contentEnd(_ r: NSRange) -> Int {
            let end = NSMaxRange(r)
            return end > r.location && ns.character(at: end - 1) == 10 ? end - 1 : end
        }
        func span(_ ranges: [NSRange]) -> NSRange {
            let start = ranges.map(\.location).min()!, end = ranges.map(contentEnd).max()!
            return NSRange(location: start, length: end - start)
        }
        func plan(_ units: [NSRange], _ neighbour: [NSRange]?, siblings: [Int] = []) -> Plan? {
            guard !units.isEmpty, units.allSatisfy(inside) else { return nil }
            let n = neighbour.flatMap { $0.isEmpty || !$0.allSatisfy(inside) ? nil : $0 }
            return Plan(units: span(units), neighbour: n.map(span), siblings: n == nil ? [] : siblings)
        }

        // List items: among their siblings, in their list (a run of one kind of marker).
        if let a = map.itemIndex(containing: first), let b = map.itemIndex(containing: last), map.items[a].list == map.items[b].list,
           let (from, to) = commonSiblings(map, a, b) {
            let runs = self.runs(map.siblings(of: from), map)
            if let r = runs.firstIndex(where: { $0.contains(from) }), runs[r].contains(to) {
                let run = runs[r]
                let i = run.firstIndex(of: from)!, j = run.firstIndex(of: to)!
                if i > run.startIndex || j < run.endIndex - 1 {
                    let n = direction == .up ? i - 1 : j + 1
                    let units = run[i...j].map { map.items[$0].range }
                    guard run.indices.contains(n) else { return plan(units, nil) }
                    return plan(units, [map.items[run[n]].range], siblings: direction == .up ? Array(run[n...j]) : Array(run[i...n]))
                }
            }
            // Whole lists. Nested ones trade places with the list beside them under the same item;
            // top-level ones move among the page's blocks (below).
            if map.items[from].parent != nil, let r = runs.firstIndex(where: { $0.contains(from) }),
               let s = runs.firstIndex(where: { $0.contains(to) }) {
                let units = runs[r...s].flatMap { $0.map { map.items[$0].range } }
                let n = direction == .up ? r - 1 : s + 1
                return plan(units, runs.indices.contains(n) ? runs[n].map { map.items[$0].range } : nil)
            }
        }

        // Blocks: paragraphs, headings, whole lists, tables, code, images, dividers, quotes, comments,
        // boards and folded sections.
        let blocks = self.blocks(map, folded: folded, hidden: hidden)
        let touched = blocks.indices.filter { NSIntersectionRange(blocks[$0], NSRange(location: first, length: last - first + 1)).length > 0 }
        guard let i = touched.first, let j = touched.last else { return nil }
        let n = direction == .up ? i - 1 : j + 1
        return plan(Array(blocks[i...j]), blocks.indices.contains(n) ? [blocks[n]] : nil)
    }

    /// The page's blocks, each list taken whole (a top-level item and its siblings of the same kind).
    /// `hidden` is what each fold hides, when that is less than its section (lines written below a folded
    /// heading show): the folded block is the heading and the lines it hides, and the lines that show
    /// below it are blocks of their own.
    static func blocks(_ map: BlockMap, folded: Set<Int>, hidden: [Int: NSRange] = [:]) -> [NSRange] {
        var out: [NSRange] = []
        var lastList: (list: Int, ordered: Bool)?
        for block in foldedBlocks(map, folded: folded, hidden: hidden) {
            if block.kind == .listItem, let i = map.itemIndex(at: block.range.location) {
                let key = (list: map.items[i].list, ordered: isOrdered(map, i))
                if let last = lastList, last == key, let previous = out.last {
                    out[out.count - 1] = NSRange(location: previous.location, length: NSMaxRange(block.range) - previous.location)
                    continue
                }
                lastList = key
            } else {
                lastList = nil
            }
            out.append(block.range)
        }
        return out
    }

    /// The page's blocks with each folded section one block, as far as its fold hides.
    private static func foldedBlocks(_ map: BlockMap, folded: Set<Int>, hidden: [Int: NSRange]) -> [BlockMap.Block] {
        let blocks = map.blocks(folded: folded)
        var out: [BlockMap.Block] = []
        for block in blocks {
            guard block.kind == .section, let h = hidden[block.range.location], h.location > block.range.location,
                  NSMaxRange(h) < NSMaxRange(block.range) else { out.append(block); continue }
            out.append(BlockMap.Block(range: NSRange(location: block.range.location, length: NSMaxRange(h) - block.range.location), kind: .section))
            let shown = NSRange(location: NSMaxRange(h), length: NSMaxRange(block.range) - NSMaxRange(h))
            out += map.blocks(folded: folded.subtracting([block.range.location]))
                .filter { $0.range.location >= shown.location && NSMaxRange($0.range) <= NSMaxRange(shown) }
        }
        return out
    }

    /// `row` (sibling items, in order) split where a numbered list meets a bulleted one: two lists.
    private static func runs(_ row: [Int], _ map: BlockMap) -> [[Int]] {
        var out: [[Int]] = []
        for i in row {
            if let last = out.last?.last, isOrdered(map, last) == isOrdered(map, i) { out[out.count - 1].append(i) } else { out.append([i]) }
        }
        return out
    }

    private static func isOrdered(_ map: BlockMap, _ item: Int) -> Bool {
        let line = map.items[item].line
        let text = map.text.substring(with: line)
        guard let m = MDPattern.list.firstMatch(in: text, range: NSRange(location: 0, length: line.length)) else { return false }
        return (text as NSString).substring(with: m.range(at: 2)).first?.isNumber == true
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
