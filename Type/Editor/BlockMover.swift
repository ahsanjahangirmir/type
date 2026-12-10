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
/// - A heading, folded or not, carries its section (everything under it, up to the next heading of the
///   same or a higher level) and moves among the sections beside it at its level, under the same heading:
///   it passes the one above or below whole. At the first or last of them it crosses into its parent's
///   sibling, as in an outliner: down, it becomes the first subsection of the parent's next sibling (after
///   that one's own text); up, the last of the previous one's, passing its own parent's heading and text.
///   Where it can't (no sibling parent there, a higher heading next, a skipped level, a deeper section
///   before its first sibling, the page's edge, the zoom's), it nudges: a section never takes in what it
///   passes, and keeps its level. See `sectionRun` and `crossing`.
/// - Anything else passes a folded section whole (its heading and what the fold hides), and an unfolded
///   heading as its line, so a paragraph steps into or out of a section.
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

    /// What can move at `selection`, or nil when nothing does (the edge of the page, its list, its section,
    /// or the zoomed section). `folded` holds the anchors of folded headings and items, `hidden` what each
    /// hides: anything but a heading passes a folded section as one block. `limit` keeps the move inside a
    /// range (the zoomed section, its heading excluded). Without `sections`, a heading is a line of its own
    /// (on the page under a zoomed list item, where a `#` line is text on the page).
    static func move(in string: String, selection: NSRange, direction: Direction, folded: Set<Int> = [],
                     hidden: [Int: NSRange] = [:], limit: NSRange? = nil, sections: Bool = true) -> Move? {
        let ns = string as NSString
        let map = BlockMap(ns)
        guard let plan = plan(map, selection: selection, direction: direction, folded: folded, hidden: hidden, limit: limit,
                              sections: sections),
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
                     hidden: [Int: NSRange] = [:], limit: NSRange? = nil, sections: Bool = true) -> Plan? {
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
        let open = openEnd(map)
        func plan(_ units: [NSRange], _ neighbour: [NSRange]?, siblings: [Int] = []) -> Plan? {
            guard !units.isEmpty, units.allSatisfy(inside) else { return nil }
            var n = neighbour.flatMap { $0.isEmpty || !$0.allSatisfy(inside) ? nil : $0 }
            // Nothing trades places with code or a comment left open at the page's end: what went after it
            // would become code (or hidden), and it would take in what came after it. They nudge.
            if let open, let m = n, (units + m).contains(where: { NSMaxRange($0) > open.location }) { n = nil }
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

        // A heading among them (folded or not): sections move, each heading carrying its own.
        if sections, blocks[i...j].contains(where: { map.section(at: $0.location) != nil }) {
            /// A section's heading and what's under it, without the blank lines after it.
            func whole(_ s: BlockMap.Section) -> NSRange {
                NSRange(location: s.range.location, length: max(NSMaxRange(s.body), NSMaxRange(s.heading)) - s.range.location)
            }
            guard let run = sectionRun(map, first: blocks[i].location, last: blocks[j].location),
                  inside(whole(run.first)), inside(whole(run.last)) else {
                // The page (or the zoomed section) holds them: they nudge, each heading with its section.
                let held = blocks[i...j].compactMap { map.section(at: $0.location).map(whole) }
                return plan(Array(blocks[i...j]) + held, nil)
            }
            let units = [whole(run.first), whole(run.last)]
            // Only a run at one level moves (siblings past a skipped level would take in the one passed).
            guard run.first.level == run.last.level else { return plan(units, nil) }
            let level = run.first.level
            let other = direction == .up
                ? map.sections.first { $0.level == level && NSMaxRange($0.range) == run.first.range.location }
                : map.sections.first { $0.level == level && $0.range.location == NSMaxRange(run.last.range) }
            if let other { return plan(units, [whole(other)]) }
            // At the edge of its parent, it crosses into the parent's sibling (or nudges where it can't).
            return plan(units, crossing(map, run, direction).map { [$0] })
        }

        let n = direction == .up ? i - 1 : j + 1
        return plan(Array(blocks[i...j]), blocks.indices.contains(n) ? [blocks[n]] : nil)
    }

    /// The sections a press moves when the blocks it touches (from the one at `first` to the one at `last`)
    /// hold a heading: the fewest sections side by side under one heading (or at the page's top) that hold
    /// them all. A block in a section's own text counts as that section, and a section holding another moves
    /// whole, as a list item's notes and children count as the item. Nil when only the page holds them (its
    /// text before the first heading, and a section).
    ///
    /// Moving among its siblings, a section never takes in anything: the one passed is a section at the same
    /// level, which ends where the run starts (or starts where it ends). Past the first or last of them it
    /// crosses into its parent's sibling (see `crossing`); a deeper section before the first sibling (a skipped
    /// level) is no sibling at that level, and the run nudges there.
    static func sectionRun(_ map: BlockMap, first: Int, last: Int) -> (first: BlockMap.Section, last: BlockMap.Section)? {
        func chain(_ p: Int) -> [BlockMap.Section] {
            guard let s = map.section(containing: p) else { return [] }
            return map.ancestors(of: s) + [s]
        }
        let a = chain(first), b = chain(last)
        var d = 0
        while d < min(a.count, b.count), a[d] == b[d] { d += 1 }
        // One holds the other: the outer one moves (none: the page holds them).
        if d == a.count || d == b.count { return d == 0 ? nil : (a[d - 1], a[d - 1]) }
        return (a[d], b[d])
    }

    /// What a run of sibling sections at the edge of their parent passes to cross into the parent's sibling,
    /// as an outliner moves an item past its parent's first or last child: going down, the next parent's
    /// heading and its own text, so the run is that parent's first subsections; going up, their own parent's
    /// heading and its own text, so the run is the previous parent's last subsections, after everything in it.
    /// The parent's own text always stays with it, under its heading, and the run keeps its level.
    ///
    /// Nil (the run nudges) where the parent has no sibling at its level beside it under the same heading
    /// (the first or last section under it or on the page, or a higher heading next), or where a skipped level
    /// would trap it: the subsection it ends up just before (or leaves just after, going up) must be at its own
    /// level, or none, and the one it ends up just after (or leaves just before, going down) at its level or
    /// deeper, or none. Before a deeper one it would take that one in; after a shallower one it would go into
    /// it; before a shallower one it would sit deeper than its next sibling. A deeper one before it is passed
    /// as it is on the way back. So every crossing has its way back, byte for byte, with the other key.
    static func crossing(_ map: BlockMap, _ run: (first: BlockMap.Section, last: BlockMap.Section),
                         _ direction: Direction) -> NSRange? {
        guard let parent = map.ancestors(of: run.first).last else { return nil }
        let siblings = subsections(map, of: parent)
        guard let i = siblings.firstIndex(of: run.first), let j = siblings.firstIndex(of: run.last) else { return nil }
        // The subsection it leaves beside in its parent, and the parent it crosses into.
        let left: BlockMap.Section?
        let target: BlockMap.Section?
        switch direction {
        case .up:
            guard i == siblings.startIndex else { return nil }
            left = j + 1 < siblings.endIndex ? siblings[j + 1] : nil
            target = map.sections.first { $0.level == parent.level && NSMaxRange($0.range) == parent.range.location }
        case .down:
            guard j == siblings.endIndex - 1 else { return nil }
            left = i > siblings.startIndex ? siblings[i - 1] : nil
            target = map.sections.first { $0.level == parent.level && $0.range.location == NSMaxRange(parent.range) }
        }
        guard let target else { return nil }
        // The subsection it lands beside there: the target's last going up, its first going down.
        let there = subsections(map, of: target)
        let landed = direction == .up ? there.last : there.first
        // Before and after it once it has crossed (going down, it leaves `left` before it; going up, `landed` is).
        let (before, after) = direction == .down ? (left, landed) : (landed, left)
        if let after, after.level != run.first.level { return nil }
        if let before, before.level < run.first.level { return nil }
        return head(map, direction == .up ? parent : target)
    }

    /// Code or a comment left open at the page's end, if any: an unclosed fence or `<!--` runs on to the
    /// end (taking in any heading after it), so it is the page's last block.
    static func openEnd(_ map: BlockMap) -> NSRange? {
        guard let last = map.blocks.last, last.kind == .code || last.kind == .comment else { return nil }
        let text = map.text.substring(with: last.range)
        if last.kind == .comment { return text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("-->") ? nil : last.range }
        // Closed by a line of the opening fence's run exactly (as `MarkdownStyler.scanBlocks` takes it).
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let opening = lines.first, let mark = opening.first else { return nil }
        let fence = String(opening.prefix { $0 == mark })
        return lines.count >= 2 && lines.last == fence ? nil : last.range
    }

    /// The sections right under `section` (none between them), in order.
    static func subsections(_ map: BlockMap, of section: BlockMap.Section) -> [BlockMap.Section] {
        var out: [BlockMap.Section] = []
        for s in map.sections where s.range.location > section.range.location && s.range.location < NSMaxRange(section.range) {
            // Each section under it is right under it, or inside the last one that is.
            if let last = out.last, NSLocationInRange(s.range.location, last.range) { continue }
            out.append(s)
        }
        return out
    }

    /// A section's heading and its own text, up to its first subsection, without the blank lines after them.
    static func head(_ map: BlockMap, _ section: BlockMap.Section) -> NSRange {
        let ns = map.text
        var end = subsections(map, of: section).first?.range.location ?? NSMaxRange(section.range)
        while end > NSMaxRange(section.heading) {
            let line = ns.lineRange(for: NSRange(location: end - 1, length: 0))
            guard ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            end = line.location
        }
        return NSRange(location: section.range.location, length: max(end, NSMaxRange(section.heading)) - section.range.location)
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

    /// The page's blocks with each folded section one block, as far as its fold hides: its heading and the
    /// lines the fold hides. What shows below them is blocks of its own, a block that starts in the hidden
    /// lines and runs on below them (a paragraph written on under the fold) only as far as it shows.
    private static func foldedBlocks(_ map: BlockMap, folded: Set<Int>, hidden: [Int: NSRange]) -> [BlockMap.Block] {
        // Outermost first: a folded section whose heading a fold hides is part of that fold.
        var units: [NSRange] = []
        for s in map.sections where folded.contains(s.heading.location) && s.body.length > 0 {
            guard !units.contains(where: { NSLocationInRange(s.range.location, $0) }) else { continue }
            let end = hidden[s.heading.location].map { min(NSMaxRange($0), NSMaxRange(s.body)) } ?? NSMaxRange(s.body)
            units.append(NSRange(location: s.range.location, length: max(end, NSMaxRange(s.heading)) - s.range.location))
        }
        guard !units.isEmpty else { return map.blocks }
        var out = units.map { BlockMap.Block(range: $0, kind: .section) }
        for block in map.blocks {
            // A block never holds a heading, so it lies before a fold, after it, in it, or runs on out of it.
            var range = block.range
            for unit in units where NSLocationInRange(range.location, unit) {
                range = NSRange(location: NSMaxRange(unit), length: max(0, NSMaxRange(range) - NSMaxRange(unit)))
            }
            guard range.length > 0, !units.contains(where: { NSLocationInRange(range.location, $0) }) else { continue }
            out.append(BlockMap.Block(range: range, kind: block.kind))
        }
        return out.sorted { $0.range.location < $1.range.location }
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

extension BlockMover {
    /// The lines under a list item zoomed into, read as a page of their own: the indentation that nests them
    /// in the item taken off, so what shows at the zoom's top level (its child items and the notes written
    /// under it) are that page's blocks, and move as blocks on a page do. A move worked out there is carried
    /// back to the page, each line keeping the indentation it had (a blank line the move adds has none).
    struct Nested {
        /// The page, and the lines under the item in it.
        let text: NSString
        let range: NSRange
        /// Those lines with the item's indentation taken off (`columns` of it: a tab counts four).
        let page: NSString
        let columns: Int
        private let lines: [Line]

        /// A line: where it starts here and on the nested page, the characters taken off its start, and the
        /// spaces put back for a tab that reached deeper than the item's indentation.
        private struct Line {
            var text: Int, page: Int, cut: Int, pad: Int
        }

        /// `range` is whole lines; `columns` is how deep the lines under the item are indented (a tab counts four).
        init(_ text: NSString, lines range: NSRange, columns: Int) {
            self.text = text
            self.range = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
            self.columns = columns
            let page = NSMutableString()
            var lines: [Line] = []
            var at = self.range.location
            while at < NSMaxRange(self.range) {
                let end = min(NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0))), NSMaxRange(self.range))
                var i = at, taken = 0
                while i < end, taken < columns, text.character(at: i) == 32 || text.character(at: i) == 9 {
                    taken += text.character(at: i) == 9 ? 4 : 1
                    i += 1
                }
                let pad = max(0, taken - columns)
                let start = page.length
                page.append(String(repeating: " ", count: pad))
                page.append(text.substring(with: NSRange(location: i, length: end - i)))
                lines.append(Line(text: at, page: start, cut: i - at, pad: pad))
                at = end
            }
            self.page = page
            self.lines = lines
        }

        private func line(text p: Int) -> Line {
            var lo = 0, hi = lines.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lines[mid].text <= p { lo = mid } else { hi = mid - 1 }
            }
            return lines[lo]
        }

        private func line(page p: Int) -> Line {
            var lo = 0, hi = lines.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lines[mid].page <= p { lo = mid } else { hi = mid - 1 }
            }
            return lines[lo]
        }

        /// Where `p` (here) is on the nested page. A line's start is its start there; a place in the indentation
        /// taken off is where the line's text starts.
        func toPage(_ p: Int) -> Int {
            guard !lines.isEmpty, p > range.location else { return 0 }
            guard p < NSMaxRange(range) else { return page.length }
            let l = line(text: p)
            let offset = p - l.text
            if offset == 0 { return l.page }
            return offset < l.cut ? l.page + l.pad : l.page + l.pad + offset - l.cut
        }

        /// Where `p` (on the nested page) is here. A line's start is its start here, before its indentation.
        func toText(_ p: Int) -> Int {
            guard !lines.isEmpty, p > 0 else { return range.location }
            guard p < page.length else { return NSMaxRange(range) }
            let l = line(page: p)
            let offset = p - l.page
            if offset == 0 { return l.text }
            return offset < l.pad ? l.text + l.cut : l.text + l.cut + offset - l.pad
        }

        private func onPage(_ r: NSRange) -> NSRange {
            let start = toPage(r.location)
            return NSRange(location: start, length: max(0, toPage(NSMaxRange(r)) - start))
        }

        private func here(_ r: NSRange) -> NSRange {
            let start = toText(r.location)
            return NSRange(location: start, length: max(0, toText(NSMaxRange(r)) - start))
        }

        /// The folds on the nested page: those whose lines are under the item.
        private func pageFolds(_ folded: Set<Int>, _ hidden: [Int: NSRange]) -> (Set<Int>, [Int: NSRange]) {
            let inside = folded.filter { $0 >= range.location && $0 < NSMaxRange(range) }
            var pageHidden: [Int: NSRange] = [:]
            for anchor in inside { if let h = hidden[anchor] { pageHidden[toPage(anchor)] = onPage(h) } }
            return (Set(inside.map(toPage)), pageHidden)
        }

        /// The blocks a press would move, here (see `BlockMover.plan`); nil when the selection reaches out of
        /// the lines under the item (onto its title) or holds no block. A `#` line here is text on the page
        /// (a heading starts its line there), so it moves as its line, carrying nothing.
        func plan(selection: NSRange, direction: Direction, folded: Set<Int> = [], hidden: [Int: NSRange] = [:]) -> Plan? {
            guard page.length > 0, selection.location >= range.location else { return nil }
            let (f, h) = pageFolds(folded, hidden)
            guard let plan = BlockMover.plan(BlockMap(page), selection: onPage(selection), direction: direction, folded: f, hidden: h,
                                             sections: false) else { return nil }
            return Plan(units: here(plan.units), neighbour: plan.neighbour.map(here), siblings: [])
        }

        /// The move a press makes (see `BlockMover.move`), here; nil where nothing moves.
        func move(selection: NSRange, direction: Direction, folded: Set<Int> = [], hidden: [Int: NSRange] = [:]) -> Move? {
            guard page.length > 0, selection.location >= range.location else { return nil }
            let (f, h) = pageFolds(folded, hidden)
            guard let m = BlockMover.move(in: page as String, selection: onPage(selection), direction: direction, folded: f, hidden: h,
                                          sections: false) else { return nil }
            // Each line the move writes, back with the indentation of the line it was (one it adds has none).
            var source: [Int: Line] = [:]
            for l in lines where l.page >= m.range.location && l.page <= NSMaxRange(m.range) { source[m.map(l.page)] = l }
            let written = m.text as NSString
            var out = ""
            var at = 0
            while true {
                let newline = written.range(of: "\n", options: .literal, range: NSRange(location: at, length: written.length - at))
                let end = newline.location == NSNotFound ? written.length : newline.location
                let segment = written.substring(with: NSRange(location: at, length: end - at))
                if let l = source[m.range.location + at] {
                    let pad = segment.prefix(l.pad)
                    guard pad.count == l.pad, pad.allSatisfy({ $0 == " " }) else { return nil }
                    out += text.substring(with: NSRange(location: l.text, length: l.cut)) + segment.dropFirst(l.pad)
                } else {
                    out += segment
                }
                guard newline.location != NSNotFound else { break }
                out += "\n"
                at = end + 1
            }
            let replaced = here(m.range)
            let delta = (out as NSString).length - replaced.length
            let newText = text.replacingCharacters(in: replaced, with: out) as NSString
            let after = Nested(newText, lines: NSRange(location: range.location, length: range.length + delta), columns: columns)
            // The page after the move, read again from the text it makes: they must agree, or nothing moves.
            guard after.page.isEqual(to: page.replacingCharacters(in: m.range, with: m.text)) else { return nil }
            let start = range.location, end = NSMaxRange(range)
            /// Where a place here goes: each line keeps its indentation, and a place in its text goes where the
            /// move takes the line's text.
            let map: (Int) -> Int = { [self] p in
                if p < start { return p }
                if p >= end { return p + delta }
                let l = line(text: p)
                let lineStart = after.toText(m.map(l.page))
                let offset = p - l.text
                if offset <= l.cut { return lineStart + offset }
                return lineStart + l.cut + m.map(toPage(p)) - m.map(l.page) - l.pad
            }
            /// A selection's end: moved with its text when the move kept it there, else where the move put it.
            func placed(_ p: Int, _ onPageNow: Int) -> Int {
                m.map(toPage(p)) == onPageNow ? map(p) : after.toText(onPageNow)
            }
            let selStart = placed(selection.location, m.selection.location)
            let selEnd = max(selStart, placed(NSMaxRange(selection), NSMaxRange(m.selection)))
            return Move(range: replaced, text: out, selection: NSRange(location: selStart, length: selEnd - selStart),
                        moved: after.here(m.moved), neighbour: after.here(m.neighbour),
                        oldMoved: here(m.oldMoved), oldNeighbour: here(m.oldNeighbour), map: map)
        }
    }
}
