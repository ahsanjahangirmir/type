import Foundation

/// A board is a plain nested Markdown list with a `<!-- board -->` line directly above it:
/// top-level items are columns, their children are cards, and anything deeper is a card's details.
///
/// The board keeps the block's lines exactly as written. Every edit works on those lines and
/// changes only the ones it must, so indentation, list markers, checkboxes, inline Markdown and
/// trailing spaces all survive untouched.
struct Board: Equatable {
    /// The block's lines without their newlines. Line 0 is the marker.
    private(set) var lines: [String]
    /// Every list item, in order.
    private(set) var items: [BoardItem]
    private(set) var columns: [BoardColumn]
    /// One step of indentation, as this list writes it (two spaces, four, a tab…).
    private(set) var unit: String

    /// The marker line that turns the list below it into a board.
    static let marker = "<!-- board -->"
    /// What `/board` inserts.
    static let template = "\(marker)\n- To do\n  - \n- Doing\n- Done"
    /// The template's empty first card, by its line in the block.
    static let templateFirstCard = 2

    init?(source: String) {
        self.init(lines: source.components(separatedBy: "\n"))
    }

    init?(lines: [String]) {
        guard lines.count >= 2, BoardScanner.isMarker(lines[0]) else { return nil }
        self.lines = lines
        items = Self.parse(lines)
        guard let first = items.first, first.line == 1 else { return nil }
        unit = Self.detectUnit(items)
        columns = Self.group(items)
    }

    /// The block's text, exactly as it was read (plus any edits).
    var source: String { lines.joined(separator: "\n") }

    /// The board with each item's `uid` taken from `ids` (one per line of the block).
    func identified(by ids: [Int]) -> Board {
        var board = self
        for i in board.items.indices where ids.indices.contains(board.items[i].line) {
            board.items[i].uid = ids[board.items[i].line]
        }
        board.columns = Self.group(board.items)
        return board
    }

    // MARK: Lookup

    func item(atLine line: Int) -> BoardItem? { items.first { $0.line == line } }

    func item(withID uid: Int) -> BoardItem? { items.first { $0.uid == uid } }

    /// The column holding the item on `line`, and its index.
    func column(holding line: Int) -> (index: Int, column: BoardColumn)? {
        for (i, c) in columns.enumerated() where line >= c.title.line && line < c.title.end { return (i, c) }
        return nil
    }

    /// The card holding the item on `line` (the card itself, or one of its details).
    func card(holding line: Int) -> (column: Int, index: Int, card: BoardCard)? {
        guard let (ci, column) = column(holding: line) else { return nil }
        for (i, card) in column.cards.enumerated() where line >= card.item.line && line < card.item.end { return (ci, i, card) }
        return nil
    }

    /// The item `line` is nested under.
    func parent(of line: Int) -> BoardItem? {
        guard let item = item(atLine: line) else { return nil }
        return items.last { $0.line < line && $0.depth == item.depth - 1 && $0.end >= item.end }
    }

    /// The items sharing `line`'s parent, in order.
    func siblings(of line: Int) -> [BoardItem] {
        guard let item = item(atLine: line) else { return [] }
        let parent = parent(of: line)
        return items.filter { other in
            other.depth == item.depth && (parent.map { other.line > $0.line && other.end <= $0.end } ?? true)
        }
    }

    // MARK: Parsing

    private static func parse(_ lines: [String]) -> [BoardItem] {
        var items: [BoardItem] = []
        var stack: [(width: Int, index: Int)] = []
        for (i, line) in lines.enumerated() where i > 0 {
            let ns = line as NSString
            guard let m = MDPattern.list.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                // A continuation line belongs to the item above it.
                if !items.isEmpty {
                    items[items.count - 1].textEnd = i + 1
                    let more = line.trimmingCharacters(in: .whitespaces)
                    if !more.isEmpty { items[items.count - 1].text += " " + more }
                }
                continue
            }
            let indent = ns.substring(with: m.range(at: 1))
            let width = indentWidth(indent)
            while let top = stack.last, top.width >= width { stack.removeLast() }
            var checked: Bool?
            if m.range(at: 3).location != NSNotFound {
                checked = ns.substring(with: m.range(at: 3)).lowercased().contains("x")
            }
            items.append(BoardItem(line: i, textEnd: i + 1, end: i + 1, depth: stack.count, indent: indent,
                                   prefix: ns.substring(with: NSRange(location: 0, length: m.range.length)),
                                   marker: ns.substring(with: m.range(at: 2)), checked: checked,
                                   text: ns.substring(from: m.range.length)))
            stack.append((width, items.count - 1))
        }
        // Each item's subtree runs until the next item at its depth or shallower.
        for i in items.indices {
            let next = items[(i + 1)...].first { $0.depth <= items[i].depth }
            items[i].end = next?.line ?? lines.count
        }
        return items
    }

    private static func group(_ items: [BoardItem]) -> [BoardColumn] {
        var columns: [BoardColumn] = []
        for item in items {
            switch item.depth {
            case 0: columns.append(BoardColumn(title: item, cards: []))
            case 1: columns[columns.count - 1].cards.append(BoardCard(item: item, details: []))
            default:
                guard !columns.isEmpty, !columns[columns.count - 1].cards.isEmpty else { continue }
                let c = columns.count - 1
                columns[c].cards[columns[c].cards.count - 1].details.append(item)
            }
        }
        return columns
    }

    /// The first step of indentation the list uses (two spaces when nothing is nested yet).
    private static func detectUnit(_ items: [BoardItem]) -> String {
        for (i, item) in items.enumerated() where item.depth > 0 {
            guard let parent = items[..<i].last(where: { $0.depth == item.depth - 1 }) else { continue }
            if item.indent.hasPrefix(parent.indent), item.indent.count > parent.indent.count {
                return String(item.indent.dropFirst(parent.indent.count))
            }
        }
        return "  "
    }

    static func indentWidth(_ s: String) -> Int {
        var w = 0
        for c in s { if c == "\t" { w = (w / 4 + 1) * 4 } else { w += 1 } }
        return w
    }

    // MARK: Edits
    //
    // Each edit returns the new lines and the line to focus afterwards. Lines it doesn't
    // mean to change are copied over as they are.

    /// `item`'s text replaced. Continuation lines fold into the one line only when the text changed.
    func settingText(_ text: String, ofLine line: Int) -> BoardChange {
        guard let item = item(atLine: line) else { return BoardChange(lines: lines, focus: line) }
        guard text != item.text else { return BoardChange(lines: lines, focus: line) }
        var new = lines
        new[line] = item.prefix + text
        new.removeSubrange((line + 1)..<item.textEnd)
        return BoardChange(lines: new, focus: line)
    }

    /// A new item right after `line`'s subtree, written like it (indent, marker, an empty checkbox if it has one).
    func insertingSibling(after line: Int, text: String = "") -> BoardChange {
        guard let item = item(atLine: line) else { return BoardChange(lines: lines, focus: nil) }
        var new = lines
        new.insert(Self.newLine(like: item, text: text), at: item.end)
        return BoardChange(lines: new, focus: item.end)
    }

    /// A new item right before `line`, written like it (an empty checkbox if it has one).
    func insertingSibling(before line: Int, text: String = "") -> BoardChange {
        guard let item = item(atLine: line) else { return BoardChange(lines: lines, focus: nil) }
        var new = lines
        new.insert(item.indent + item.marker + " " + (item.checked != nil ? "[ ] " : "") + text, at: line)
        return BoardChange(lines: new, focus: line)
    }

    /// `line`'s text joined onto the end of the sibling above it (Backspace at its start), with a
    /// space between when neither side has one. What was nested under it stays, now under the
    /// sibling, after what the sibling already had (a card's details join the card above's). Nil
    /// when it has no sibling above. `caret` is where the joined text starts in the sibling's text.
    func mergingIntoPrevious(line: Int) -> (change: BoardChange, caret: Int)? {
        guard let item = item(atLine: line), item.depth >= 1,
              let prev = siblings(of: line).last(where: { $0.line < line }) else { return nil }
        let sep = prev.text.isEmpty || item.text.isEmpty || prev.text.hasSuffix(" ") || item.text.hasPrefix(" ") ? "" : " "
        var new = lines
        // Only its text goes: the lines nested under it, one level in from it as from the sibling,
        // follow the sibling's own. Its text comes after the sibling's, so removing it first keeps
        // the sibling's in place.
        new.removeSubrange(item.line..<item.textEnd)
        new.replaceSubrange(prev.line..<prev.textEnd, with: [prev.prefix + prev.text + sep + item.text])
        return (BoardChange(lines: new, focus: prev.line), ((prev.text + sep) as NSString).length)
    }

    /// A new card at `index` in `column` (at the end when `index` is past the last card).
    func insertingCard(inColumn column: Int, at index: Int, text: String = "") -> BoardChange {
        guard columns.indices.contains(column) else { return BoardChange(lines: lines, focus: nil) }
        let c = columns[column]
        let newLine: String
        let at: Int
        if c.cards.isEmpty {
            newLine = c.title.indent + unit + Self.plainMarker(c.title.marker) + " " + text
            at = c.title.textEnd
        } else if index < c.cards.count {
            let like = c.cards[index].item
            newLine = like.indent + Self.plainMarker(like.marker) + " " + (like.checked != nil ? "[ ] " : "") + text
            at = like.line
        } else {
            newLine = Self.newLine(like: c.cards[c.cards.count - 1].item, text: text)
            at = c.title.end
        }
        var new = lines
        new.insert(newLine, at: at)
        return BoardChange(lines: new, focus: at)
    }

    /// A new column after the last one.
    func addingColumn(title: String = "") -> BoardChange {
        guard let last = columns.last else { return BoardChange(lines: lines, focus: nil) }
        var new = lines
        new.insert(last.title.indent + Self.nextMarker(last.title.marker) + " " + title, at: last.title.end)
        return BoardChange(lines: new, focus: last.title.end)
    }

    /// `line` and everything nested under it removed.
    func deleting(line: Int) -> BoardChange {
        guard let item = item(atLine: line) else { return BoardChange(lines: lines, focus: nil) }
        var new = lines
        new.removeSubrange(item.line..<item.end)
        // Focus what came before: the sibling above, or the parent (both sit above, so their lines hold).
        let previous = siblings(of: line).last { $0.line < line } ?? parent(of: line)
        return BoardChange(lines: new, focus: previous?.line)
    }

    /// Nests `line` under the sibling above it (Tab). Nil when there is no sibling above, or for a column.
    func indenting(line: Int) -> BoardChange? {
        guard let item = item(atLine: line), item.depth >= 1,
              siblings(of: line).contains(where: { $0.line < line }) else { return nil }
        var new = lines
        for i in item.line..<item.end { new[i] = unit + new[i] }
        return BoardChange(lines: new, focus: line)
    }

    /// Brings a detail back out one level (⇧Tab): it lands right after its parent's subtree, and
    /// the siblings below it stay where they were. Nil for cards and columns.
    func outdenting(line: Int) -> BoardChange? {
        guard let item = item(atLine: line), item.depth >= 2, let parent = parent(of: line) else { return nil }
        let moved = (item.line..<item.end).map { removingUnit(from: lines[$0]) }
        var new = Array(lines[..<item.line])
        new += lines[item.end..<parent.end]
        let focus = new.count
        new += moved
        new += lines[parent.end...]
        return BoardChange(lines: new, focus: focus)
    }

    /// Swaps `line`'s subtree with its neighbouring sibling's (a card within its column, a column
    /// left or right). Nil at either end.
    func movingSibling(line: Int, by step: Int) -> BoardChange? {
        let sibs = siblings(of: line)
        guard let i = sibs.firstIndex(where: { $0.line == line }), sibs.indices.contains(i + step) else { return nil }
        let (a, b) = step < 0 ? (sibs[i + step], sibs[i]) : (sibs[i], sibs[i + step])
        var new = Array(lines[..<a.line])
        new += lines[b.line..<b.end]
        let bLength = b.end - b.line
        new += lines[a.line..<a.end]
        new += lines[b.end...]
        return BoardChange(lines: new, focus: step < 0 ? a.line : a.line + bLength)
    }

    /// Moves the card on `line` (with its details) to `index` among the other cards of `column`.
    /// Its lines are re-indented only when the target column is indented differently.
    func movingCard(line: Int, toColumn column: Int, index: Int) -> BoardChange? {
        guard let source = card(holding: line), source.card.item.line == line, columns.indices.contains(column) else { return nil }
        let card = source.card.item
        let target = columns[column]
        let others = target.cards.filter { $0.item.line != line }
        // Where the card goes, in the current lines.
        let at: Int
        let indent: String
        if index < others.count {
            at = others[index].item.line
            indent = others[index].item.indent
        } else {
            at = others.last?.item.end ?? target.title.textEnd
            indent = others.last?.item.indent ?? target.title.indent + unit
        }
        if column == source.column, at == card.line || at == card.end { return nil }
        let moved = (card.line..<card.end).map { i -> String in
            let l = lines[i]
            guard indent != card.indent, l.hasPrefix(card.indent) else { return l }
            return indent + l.dropFirst(card.indent.count)
        }
        var new = lines
        new.removeSubrange(card.line..<card.end)
        let insertAt = at > card.line ? at - (card.end - card.line) : at
        new.insert(contentsOf: moved, at: insertAt)
        return BoardChange(lines: new, focus: insertAt)
    }

    /// Moves the column at `from` to `to` (an index among the other columns).
    func movingColumn(from: Int, to: Int) -> BoardChange? {
        guard columns.indices.contains(from), to >= 0, to < columns.count, to != from else { return nil }
        let c = columns[from].title
        let others = columns.enumerated().filter { $0.offset != from }.map(\.element)
        let at = to < others.count ? others[to].title.line : others.last!.title.end
        var new = lines
        let block = Array(lines[c.line..<c.end])
        new.removeSubrange(c.line..<c.end)
        let insertAt = at > c.line ? at - block.count : at
        new.insert(contentsOf: block, at: insertAt)
        return BoardChange(lines: new, focus: insertAt)
    }

    /// Ticks or clears the checkbox on `line`, changing only the character inside the brackets.
    func togglingCheckbox(line: Int) -> BoardChange? {
        guard let item = item(atLine: line), let checked = item.checked else { return nil }
        let ns = item.prefix as NSString
        let open = ns.range(of: "[", options: .backwards)
        guard open.location != NSNotFound else { return nil }
        var new = lines
        new[line] = (lines[line] as NSString).replacingCharacters(in: NSRange(location: open.location + 1, length: 1), with: checked ? " " : "x")
        return BoardChange(lines: new, focus: line)
    }

    // MARK: Writing new lines

    private static func newLine(like item: BoardItem, text: String) -> String {
        item.indent + nextMarker(item.marker) + " " + (item.checked != nil ? "[ ] " : "") + text
    }

    /// The marker of the item after one marked `marker`: the same bullet, or the next number.
    static func nextMarker(_ marker: String) -> String {
        guard let n = Int(marker.dropLast()), let delimiter = marker.last else { return marker }
        return "\(n + 1)\(delimiter)"
    }

    /// A first child under an item: its bullet, or `1.` under a numbered item.
    private static func plainMarker(_ marker: String) -> String {
        guard Int(marker.dropLast()) != nil, let delimiter = marker.last else { return marker }
        return "1\(delimiter)"
    }

    private func removingUnit(from line: String) -> String {
        if line.hasPrefix(unit) { return String(line.dropFirst(unit.count)) }
        if line.hasPrefix("\t") { return String(line.dropFirst()) }
        let spaces = line.prefix { $0 == " " }.count
        return String(line.dropFirst(min(spaces, Self.indentWidth(unit))))
    }
}

/// One list item of a board.
struct BoardItem: Equatable {
    /// Its line in the block (line 0 is the marker).
    var line: Int
    /// The line after its own text (continuation lines included).
    var textEnd: Int
    /// The line after everything nested under it.
    var end: Int
    /// 0 for a column, 1 for a card, 2 and deeper for a card's details.
    var depth: Int
    var indent: String
    /// Everything before the text: indent, marker, spaces and any checkbox.
    var prefix: String
    var marker: String
    /// Whether its checkbox is ticked; nil when it has none.
    var checked: Bool?
    /// The text after the prefix, exactly as written (continuation lines joined by a space).
    var text: String
    /// Who it is across edits, set by the board's controller (see `BoardLineMap`); never written
    /// to the file. Views are keyed by it, so each parsed board carries its own identities and a
    /// view never pairs one board's item with another board's line.
    var uid = 0
}

struct BoardColumn: Equatable {
    var title: BoardItem
    var cards: [BoardCard]
}

struct BoardCard: Equatable {
    var item: BoardItem
    /// Everything nested under the card, in order (each knows its depth).
    var details: [BoardItem]
}

/// The lines after an edit, and the line to focus.
struct BoardChange: Equatable {
    var lines: [String]
    var focus: Int?
    var source: String { lines.joined(separator: "\n") }
}

/// Finds boards in a page: a line holding only `<!-- board -->`, then the list right below it.
enum BoardScanner {
    private static let markerRegex = try! NSRegularExpression(pattern: #"^[ \t]*<!--[ \t]*board[ \t]*-->[ \t]*$"#, options: [.caseInsensitive])

    static func isMarker(_ line: String) -> Bool {
        markerRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    /// Each board's block: from the marker line's start to the end of the list's last line (its newline left out).
    static func blocks(in ns: NSString, comments: [NSRange]) -> [NSRange] {
        var blocks: [NSRange] = []
        for comment in comments {
            var line = ns.lineRange(for: NSRange(location: comment.location, length: 0))
            let content = contentLength(ns, line)
            guard NSMaxRange(comment) <= line.location + content,
                  isMarker(ns.substring(with: NSRange(location: line.location, length: content))) else { continue }
            let start = line.location
            var end = start + content
            var first = true
            while NSMaxRange(line) < ns.length {
                line = ns.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
                let length = contentLength(ns, line)
                let text = ns.substring(with: NSRange(location: line.location, length: length))
                let isItem = MDPattern.list.firstMatch(in: text, range: NSRange(location: 0, length: length)) != nil
                let continues = !first && !text.trimmingCharacters(in: .whitespaces).isEmpty && (text.hasPrefix(" ") || text.hasPrefix("\t"))
                guard isItem || continues else { break }
                first = false
                end = line.location + length
            }
            if !first { blocks.append(NSRange(location: start, length: end - start)) }
        }
        return blocks
    }

    static func blocks(in text: String) -> [NSRange] {
        let ns = text as NSString
        return blocks(in: ns, comments: MarkdownStyler.scanBlocks(ns).comments)
    }

    private static func contentLength(_ ns: NSString, _ line: NSRange) -> Int {
        line.length > 0 && ns.character(at: NSMaxRange(line) - 1) == 10 ? line.length - 1 : line.length
    }
}

/// Which old line each new line came from, so cards keep who they are (and animate as
/// themselves) across edits: unchanged lines match in order, moved lines follow their text,
/// and a line edited in place keeps its place.
enum BoardLineMap {
    static func origins(old: [String], new: [String]) -> [Int?] {
        let diff = new.difference(from: old).inferringMoves()
        var removed = Set<Int>(), inserted = [Int: Int?]()
        for change in diff {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, associatedWith): inserted[offset] = associatedWith
            }
        }
        var origins = [Int?](repeating: nil, count: new.count)
        var kept = (0..<old.count).filter { !removed.contains($0) }.makeIterator()
        for j in new.indices {
            if let moved = inserted[j] { origins[j] = moved } else { origins[j] = kept.next() }
        }
        // A line edited in place: pair it with an old line removed between the same neighbours.
        var used = Set(origins.compactMap { $0 })
        for j in new.indices where origins[j] == nil {
            let before = origins[..<j].compactMap { $0 }.last ?? -1
            let after = origins[(j + 1)...].compactMap { $0 }.first ?? old.count
            if let i = (before + 1..<max(before + 1, after)).first(where: { !used.contains($0) }) {
                origins[j] = i
                used.insert(i)
            }
        }
        return origins
    }
}
