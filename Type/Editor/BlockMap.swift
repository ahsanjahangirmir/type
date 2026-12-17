import Foundation

/// The page's structure as plain ranges: sections under headings, list items with their
/// children, and the blocks a page is made of. Pure functions of the text, so folding,
/// zooming and moving blocks all agree on where things start and end.
///
/// Every range is whole lines, including the final newline when there is one.
struct BlockMap {
    enum Kind: Equatable {
        case paragraph, heading(Int), listItem, table, code, image, divider, quote, comment, board
        /// A folded section moved as one block (see `blocks(folded:)`).
        case section
    }

    /// One movable block.
    struct Block: Equatable {
        var range: NSRange
        var kind: Kind
    }

    /// A heading and everything under it, up to the next heading of the same or a higher level.
    struct Section: Equatable {
        /// The heading's line.
        var heading: NSRange
        var level: Int
        /// The heading line through the end of the section (trailing blank lines included).
        var range: NSRange
        /// What folding hides: after the heading line, without the blank lines at the end. Empty when nothing is under the heading.
        var body: NSRange
    }

    /// A list item and the lines nested under it.
    struct Item: Equatable {
        /// The item's own line.
        var line: NSRange
        /// The line and its children (no trailing blank lines).
        var range: NSRange
        /// Indentation in columns (a tab counts four).
        var indent: Int
        /// The item it is nested in, as an index into `items`.
        var parent: Int?
        /// Which list it belongs to (items of one list share it).
        var list: Int
        /// What folding hides: the lines under the item's own line. Empty without children.
        var children: NSRange { NSRange(location: NSMaxRange(line), length: NSMaxRange(range) - NSMaxRange(line)) }
    }

    let text: NSString
    /// Every line, in order.
    let lines: [NSRange]
    let sections: [Section]
    let items: [Item]
    /// Each item's index by where its line starts (a long list is looked up, not searched).
    private let itemAtLine: [Int: Int]
    /// The page's blocks, in order (nested list items are part of their top item).
    let blocks: [Block]

    private enum LineKind: Equatable {
        case blank, heading(Int), list(Int), quote, divider, image, table, code, comment, board, text
    }

    init(_ string: String) { self.init(string as NSString) }

    init(_ text: NSString) {
        self.text = text
        var lines: [NSRange] = []
        var loc = 0
        while loc < text.length {
            let line = text.lineRange(for: NSRange(location: loc, length: 0))
            lines.append(line)
            loc = NSMaxRange(line)
        }
        self.lines = lines

        let scanned = MarkdownStyler.scanBlocks(text)
        // Each line's kind, and for lines in a multi-line block (code, comment, table) the block's line span.
        var kinds = [LineKind](repeating: .text, count: lines.count)
        var spans = [Range<Int>?](repeating: nil, count: lines.count)
        func lineIndex(_ location: Int) -> Int {
            var lo = 0, hi = lines.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lines[mid].location <= location { lo = mid } else { hi = mid - 1 }
            }
            return lo
        }
        func mark(_ range: NSRange, _ kind: LineKind) {
            guard range.length > 0, !lines.isEmpty else { return }
            let first = lineIndex(range.location), last = lineIndex(NSMaxRange(range) - 1)
            for i in first...last {
                kinds[i] = kind
                spans[i] = first..<(last + 1)
            }
        }
        scanned.code.forEach { mark($0, .code) }
        scanned.tables.forEach { mark($0, .table) }
        for comment in scanned.comments {
            // Only a comment that has its lines to itself is a block; one inside a paragraph is part of it.
            let first = lines.isEmpty ? NSRange() : lines[lineIndex(comment.location)]
            let last = lines.isEmpty ? NSRange() : lines[lineIndex(max(comment.location, NSMaxRange(comment) - 1))]
            let before = text.substring(with: NSRange(location: first.location, length: comment.location - first.location))
            let after = text.substring(with: NSRange(location: NSMaxRange(comment), length: NSMaxRange(last) - NSMaxRange(comment)))
            guard before.trimmingCharacters(in: .whitespaces).isEmpty, after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
            let isBoard = BoardScanner.isMarker(text.substring(with: comment))
                && lineIndex(range.location) == lineIndex(NSMaxRange(range) - 1)
            mark(range, isBoard ? .board : .comment)
        }
        for (i, line) in lines.enumerated() where spans[i] == nil {
            kinds[i] = Self.kind(of: text.substring(with: line))
        }

        // Sections.
        var sections: [Section] = []
        let headings = kinds.enumerated().compactMap { i, k -> (Int, Int)? in
            if case .heading(let level) = k { return (i, level) } else { return nil }
        }
        for (n, (i, level)) in headings.enumerated() {
            let next = headings[(n + 1)...].first { $0.1 <= level }
            let end = next.map { lines[$0.0].location } ?? text.length
            let heading = lines[i]
            let range = NSRange(location: heading.location, length: end - heading.location)
            var bodyEnd = end
            var j = (next?.0 ?? lines.count) - 1
            while j > i, kinds[j] == .blank { bodyEnd = lines[j].location; j -= 1 }
            sections.append(Section(heading: heading, level: level, range: range,
                                    body: NSRange(location: NSMaxRange(heading), length: max(0, bodyEnd - NSMaxRange(heading)))))
        }
        self.sections = sections

        // List items: an item owns the lines below it that are indented deeper, blank lines between them included.
        func indent(_ line: NSRange) -> Int {
            var columns = 0
            for c in text.substring(with: line) {
                if c == " " { columns += 1 } else if c == "\t" { columns += 4 } else { break }
            }
            return columns
        }
        var items: [Item] = []
        var listID = -1
        var previousEnd = -1   // line index after the last item's range
        var open: [Int] = []   // stack of item indices whose ranges may still grow
        var i = 0
        while i < lines.count {
            guard case .list = kinds[i] else { i += 1; continue }
            let itemIndent = indent(lines[i])
            // Same list when only blank lines lie between this item and the previous one's lines.
            let joined = previousEnd >= 0 && (previousEnd > i || (previousEnd..<i).allSatisfy { kinds[$0] == .blank })
            if !joined { listID += 1; open = [] }
            while let top = open.last, items[top].indent >= itemIndent { open.removeLast() }
            var end = i + 1, lastContent = i
            while end < lines.count {
                if kinds[end] == .blank { end += 1; continue }
                guard indent(lines[end]) > itemIndent else { break }
                if case .heading = kinds[end] { break }
                lastContent = end
                end += 1
            }
            let range = NSRange(location: lines[i].location, length: NSMaxRange(lines[lastContent]) - lines[i].location)
            items.append(Item(line: lines[i], range: range, indent: itemIndent, parent: open.last, list: listID))
            open.append(items.count - 1)
            previousEnd = max(previousEnd, lastContent + 1)
            i += 1
        }
        self.items = items
        var itemAtLine: [Int: Int] = [:]
        for (index, item) in items.enumerated() { itemAtLine[item.line.location] = index }
        self.itemAtLine = itemAtLine

        // Blocks.
        var blocks: [Block] = []
        func add(_ first: Int, _ last: Int, _ kind: Kind) {
            blocks.append(Block(range: NSRange(location: lines[first].location, length: NSMaxRange(lines[last]) - lines[first].location), kind: kind))
        }
        func startsBlock(_ k: LineKind) -> Bool {
            switch k {
            case .text: false
            default: true
            }
        }
        i = 0
        while i < lines.count {
            let kind = kinds[i]
            switch kind {
            case .blank:
                i += 1
            case .code, .table, .comment:
                let span = spans[i] ?? i..<(i + 1)
                add(span.lowerBound, span.upperBound - 1, kind == .code ? .code : kind == .table ? .table : .comment)
                i = span.upperBound
            case .board:
                // The board's list is the one directly under its marker line.
                if i + 1 < lines.count, case .list = kinds[i + 1], let first = itemAtLine[lines[i + 1].location] {
                    let list = items[first].list
                    let end = items.filter { $0.list == list }.map { NSMaxRange($0.range) }.max() ?? NSMaxRange(lines[i])
                    blocks.append(Block(range: NSRange(location: lines[i].location, length: end - lines[i].location), kind: .board))
                    i = lineIndex(end - 1) + 1
                } else {
                    add(i, i, .comment)
                    i += 1
                }
            case .heading(let level):
                add(i, i, .heading(level))
                i += 1
            case .list:
                let item = itemAtLine[lines[i].location].map { items[$0] }
                let end = item.map { NSMaxRange($0.range) } ?? NSMaxRange(lines[i])
                blocks.append(Block(range: NSRange(location: lines[i].location, length: end - lines[i].location), kind: .listItem))
                i = lineIndex(end - 1) + 1
            case .quote:
                var last = i
                while last + 1 < lines.count, kinds[last + 1] == .quote { last += 1 }
                add(i, last, .quote)
                i = last + 1
            case .divider:
                add(i, i, .divider); i += 1
            case .image:
                add(i, i, .image); i += 1
            case .text:
                var last = i
                while last + 1 < lines.count, !startsBlock(kinds[last + 1]) { last += 1 }
                add(i, last, .paragraph)
                i = last + 1
            }
        }
        self.blocks = blocks
    }

    /// Reuse the structure only when the line still has the same role and nesting.
    func updating(to new: NSString, range: NSRange, delta: Int) -> BlockMap? {
        guard let edit = BlockRanges.LocalEdit(from: text, to: new, range: range, delta: delta),
              Self.kind(of: edit.before) == Self.kind(of: edit.after),
              edit.before.prefix(while: { $0 == " " || $0 == "\t" }) ==
                edit.after.prefix(while: { $0 == " " || $0 == "\t" }) else { return nil }
        return BlockMap(self, text: new, edit: edit)
    }

    private init(_ old: BlockMap, text: NSString, edit: BlockRanges.LocalEdit) {
        self.text = text
        lines = old.lines.map(edit.shift)
        sections = old.sections.map {
            Section(heading: edit.shift($0.heading), level: $0.level, range: edit.shift($0.range), body: edit.shift($0.body))
        }
        items = old.items.map {
            Item(line: edit.shift($0.line), range: edit.shift($0.range), indent: $0.indent, parent: $0.parent, list: $0.list)
        }
        itemAtLine = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.line.location, $0) })
        blocks = old.blocks.map { Block(range: edit.shift($0.range), kind: $0.kind) }
    }

    private static func kind(of line: String) -> LineKind {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .blank }
        if let m = MDPattern.heading.firstMatch(in: line, range: all) { return .heading(m.range(at: 1).length) }
        // A line of only `#`s is a heading still being written.
        let trimmed = line.trimmingCharacters(in: .newlines)
        if (1...6).contains(trimmed.count), trimmed.allSatisfy({ $0 == "#" }) { return .heading(trimmed.count) }
        let content = line.hasSuffix("\n") ? String(line.dropLast()) : line
        let contentRange = NSRange(location: 0, length: (content as NSString).length)
        if MDPattern.rule.firstMatch(in: content, range: contentRange) != nil { return .divider }
        if MDPattern.list.firstMatch(in: line, range: all) != nil { return .list(0) }
        if MDPattern.quote.firstMatch(in: line, range: all) != nil { return .quote }
        if MDPattern.blockImage.firstMatch(in: content, range: contentRange) != nil { return .image }
        return .text
    }

    // MARK: Lookups

    /// The innermost section holding `location`.
    func section(containing location: Int) -> Section? {
        sections.last { NSLocationInRange(location, $0.range) || (location == text.length && NSMaxRange($0.range) == location) }
    }

    /// The section whose heading line starts at `location`.
    func section(at location: Int) -> Section? {
        sections.first { $0.heading.location == location }
    }

    /// The sections that hold `section` (outermost first), not counting itself.
    func ancestors(of section: Section) -> [Section] {
        sections.filter { $0.level < section.level && $0.range.location < section.range.location && NSMaxRange($0.range) >= NSMaxRange(section.range) }
    }

    /// The innermost list item holding `location` (its own line or its children).
    func itemIndex(containing location: Int) -> Int? {
        items.indices.last { NSLocationInRange(location, items[$0].range) || (location == NSMaxRange(items[$0].range) && location == text.length) }
    }

    /// The list item whose line starts at `location`.
    func itemIndex(at location: Int) -> Int? {
        itemAtLine[location]
    }

    /// The items of the same list at the same level as `index`, in order.
    func siblings(of index: Int) -> [Int] {
        let item = items[index]
        return items.indices.filter { items[$0].list == item.list && items[$0].parent == item.parent }
    }

    /// The range folding the heading or item at `anchor` hides, or nil when nothing there folds.
    func foldRange(at anchor: Int) -> NSRange? {
        if let s = section(at: anchor) { return s.body.length > 0 ? s.body : nil }
        if let i = itemIndex(at: anchor) {
            let children = items[i].children
            return children.length > 0 ? children : nil
        }
        return nil
    }

    /// The page's blocks with each folded section taken as one block (heading, body and all).
    func blocks(folded anchors: Set<Int>) -> [Block] {
        // Outermost folded sections first: a folded section inside one is already part of it.
        var merged: [NSRange] = []
        for s in sections where anchors.contains(s.heading.location) && s.body.length > 0 {
            if merged.contains(where: { NSLocationInRange(s.range.location, $0) }) { continue }
            merged.append(NSRange(location: s.range.location, length: NSMaxRange(s.body) - s.range.location))
        }
        guard !merged.isEmpty else { return blocks }
        var result: [Block] = []
        for block in blocks {
            if let section = merged.first(where: { NSLocationInRange(block.range.location, $0) }) {
                if block.range.location == section.location { result.append(Block(range: section, kind: .section)) }
            } else {
                result.append(block)
            }
        }
        return result
    }
}
