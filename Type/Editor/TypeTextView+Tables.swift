import AppKit

/// Table editing: Tab / ⇧Tab move between cells, Return adds a row (or ends
/// the table from an empty last row), and the context menu adds or removes
/// rows and columns. The Markdown stays a plain pipe table.
extension TypeTextView {
    struct TableContext {
        /// The table's lines, without the final newline.
        var block: NSRange
        /// Every line (no newlines); index 1 is the `---` divider.
        var rows: [NSRange]
        static let divider = 1
    }

    enum TableEdit {
        case rowAbove, rowBelow, columnLeft, columnRight, deleteRow, deleteColumn, deleteTable
    }

    /// The table whose line holds the character at `index`: the run of its `TableMarker`, without
    /// the final newline. It moves with the text around it, so it is right even when text above
    /// the table changed and the table itself wasn't restyled.
    func tableBlock(at index: Int) -> NSRange? {
        guard let s = textStorage, index >= 0, index < s.length else { return nil }
        var run = NSRange(location: NSNotFound, length: 0)
        guard s.attribute(.typeTable, at: index, longestEffectiveRange: &run, in: NSRange(location: 0, length: s.length)) is TableMarker,
              run.length > 0 else { return nil }
        if (s.string as NSString).character(at: NSMaxRange(run) - 1) == 10 { run.length -= 1 }
        return run
    }

    /// The table containing `location`, if any.
    func tableContext(at location: Int) -> TableContext? {
        guard let s = textStorage, s.length > 0 else { return nil }
        let ns = string as NSString
        var found: NSRange?
        for i in [location, location - 1] where i >= 0 && i < s.length {
            if let block = tableBlock(at: i) { found = block; break }
        }
        guard let block = found, NSMaxRange(block) <= ns.length,
              location >= block.location, location <= NSMaxRange(block) else { return nil }
        var rows: [NSRange] = []
        var loc = block.location
        while loc <= NSMaxRange(block) {
            let line = contentLineRange(at: loc)
            rows.append(line)
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0)))
            if NSMaxRange(line) >= NSMaxRange(block) || next <= loc { break }
            loc = next
        }
        guard rows.count >= 2 else { return nil }
        return TableContext(block: block, rows: rows)
    }

    /// Each cell of a row (see `TableCell`): its segment between two borders, and
    /// its trimmed text (in an empty cell, the one position the caret takes).
    func tableCells(in row: NSRange) -> [TableCell] {
        let ns = string as NSString
        guard NSMaxRange(row) <= ns.length else { return [] }
        return MarkdownStyler.tableCells(inRow: ns.substring(with: row) as NSString).map { $0.offset(by: row.location) }
    }

    // MARK: Caret and selection

    /// The cell containing `location` (positions before a row's first border
    /// belong to its first cell, after its last border to its last cell).
    func tableCell(at location: Int) -> (table: TableContext, row: Int, cells: [TableCell], index: Int)? {
        guard let table = tableContext(at: location),
              let row = table.rows.firstIndex(where: { location >= $0.location && location <= NSMaxRange($0) }),
              row != TableContext.divider else { return nil }
        let cells = tableCells(in: table.rows[row])
        guard !cells.isEmpty else { return nil }
        return (table, row, cells, cells.lastIndex { $0.segment.location <= location } ?? 0)
    }

    /// Where a caret belongs in a table: inside a cell's text (an empty cell has one
    /// position), never in the padding around it. Moving out of a cell's text with
    /// the arrow keys goes on to the neighbouring cell. Nil outside tables.
    func tableCaret(for location: Int, from old: Int) -> Int? {
        guard let at = tableCell(at: location) else { return nil }
        let cell = at.cells[at.index]
        let a = cell.content.location, b = NSMaxRange(cell.content)
        if location >= a && location <= b { return location }
        let row = at.table.rows[at.row]
        // Only a step with the arrow keys moves on; a click in the padding stays in its cell.
        let fromHere = steppingByCharacter && old >= row.location && old <= NSMaxRange(row) && (at.cells.lastIndex { $0.segment.location <= old } ?? 0) == at.index
        if location < a {
            return fromHere && old <= a ? neighbouringCellPosition(of: at, forward: false) ?? a : a
        }
        return fromHere && old >= b ? neighbouringCellPosition(of: at, forward: true) ?? b : b
    }

    /// The end of the previous cell's text or the start of the next one's, crossing rows;
    /// past the table's first or last cell, the line before or after the table.
    private func neighbouringCellPosition(of at: (table: TableContext, row: Int, cells: [TableCell], index: Int), forward: Bool) -> Int? {
        let ns = string as NSString
        if forward, at.index + 1 < at.cells.count { return at.cells[at.index + 1].content.location }
        if !forward, at.index > 0 { return NSMaxRange(at.cells[at.index - 1].content) }
        var row = at.row + (forward ? 1 : -1)
        if row == TableContext.divider { row += forward ? 1 : -1 }
        if row >= 0, row < at.table.rows.count {
            let cells = tableCells(in: at.table.rows[row])
            if let cell = forward ? cells.first : cells.last { return forward ? cell.content.location : NSMaxRange(cell.content) }
        }
        if forward {
            let end = NSMaxRange(at.table.block)
            return end < ns.length ? snapOutOfAtomicLines(end + 1, forward: true) : nil
        }
        return at.table.block.location > 0 ? snapOutOfAtomicLines(at.table.block.location - 1, forward: false) : nil
    }

    /// Moves a caret that is in a table row but outside all its cells (before its first border or
    /// after its last) into the nearest cell. Undo can leave it there, and typing from there would
    /// add a stray cell. A caret in a cell's padding stays: a space just typed after a word is
    /// padding until the next word follows it.
    func snapCaretIntoTableCell() {
        let sel = selectedRange()
        guard sel.length == 0, let at = tableCell(at: sel.location), let first = at.cells.first, let last = at.cells.last else { return }
        let outside = sel.location <= first.pipe || (last.closed && sel.location > NSMaxRange(last.segment))
        guard outside, let loc = tableCaret(for: sel.location, from: sel.location), loc != sel.location else { return }
        setSelectedRange(NSRange(location: loc, length: 0))
    }

    /// A selection inside one cell keeps to its text; extending it past the text
    /// reaches into the neighbouring cell. Nil when nothing changes.
    func tableSelection(for range: NSRange, from old: NSRange) -> NSRange? {
        guard range.length > 0, let start = tableCell(at: range.location), let end = tableCell(at: NSMaxRange(range)),
              start.table.block == end.table.block, start.row == end.row, start.index == end.index else { return nil }
        let content = start.cells[start.index].content
        var a = min(max(range.location, content.location), NSMaxRange(content))
        var b = min(max(NSMaxRange(range), content.location), NSMaxRange(content))
        if steppingByCharacter, NSRange(location: a, length: b - a) == old, range != old {
            if NSMaxRange(range) > NSMaxRange(old) { b = neighbouringCellPosition(of: end, forward: true) ?? b }
            if range.location < old.location { a = neighbouringCellPosition(of: start, forward: false) ?? a }
        }
        let fixed = NSRange(location: a, length: b - a)
        return fixed == range ? nil : fixed
    }

    /// The extra advance drawn after the character before `location` to fill a table cell,
    /// which a caret at `location` must not include (see `MarkdownStyler.alignTable`).
    func tableFill(before location: Int) -> CGFloat {
        guard let s = textStorage, location > 0, location <= s.length else { return 0 }
        var i = location - 1
        var steps = 0
        while i > 0, isHidden(i), steps < 64 { i -= 1; steps += 1 }
        return s.attribute(.typeTableFill, at: i, effectiveRange: nil) as? CGFloat ?? 0
    }

    /// Delete at the end of a cell's text does nothing (it would otherwise eat padding or a
    /// border); for Backspace at a cell's start see `backspaceAtTableCellStart`.
    func isAtTableCellEdge(_ location: Int, backward: Bool) -> Bool {
        guard let at = tableCell(at: location) else { return false }
        let content = at.cells[at.index].content
        return backward ? location <= content.location : location >= NSMaxRange(content)
    }

    /// Backspace at the start of a cell's text. In the first cell of an empty body row it deletes
    /// the row (the caret goes to the end of the row above); anywhere else it steps back to the end
    /// of the previous cell's text, across rows. It never eats a border or padding.
    func backspaceAtTableCellStart(_ location: Int) -> Bool {
        guard let at = tableCell(at: location), location <= at.cells[at.index].content.location else { return false }
        if at.index == 0, at.row > TableContext.divider, at.cells.allSatisfy({ $0.content.length == 0 }) {
            let above = at.row - 1 == TableContext.divider ? at.row - 2 : at.row - 1
            let caret = tableCells(in: at.table.rows[above]).last.map { NSMaxRange($0.content) } ?? NSMaxRange(at.table.rows[above])
            let row = at.table.rows[at.row]
            // The row's line and the line break before it, so the rows around it stay whole.
            replace(NSRange(location: row.location - 1, length: row.length + 1), with: "", caret: caret)
            return true
        }
        if let previous = neighbouringCellPosition(of: at, forward: false), previous < location {
            setSelectedRange(NSRange(location: previous, length: 0))
        }
        return true
    }

    /// Backspace at the start of a table's first cell: an empty table goes, leaving an empty line in
    /// its place; otherwise the whole table is selected, so a second Backspace deletes it.
    func backspaceAtTableStart(_ location: Int) -> Bool {
        guard let at = tableCell(at: location), at.row == 0, at.index == 0, location <= at.cells[0].content.location else { return false }
        let empty = at.table.rows.enumerated().allSatisfy { i, row in
            i == TableContext.divider || tableCells(in: row).allSatisfy { $0.content.length == 0 }
        }
        if empty {
            replace(at.table.block, with: "", caret: at.table.block.location)
        } else {
            setSelectedRange(at.table.block)
        }
        return true
    }

    /// Backspace at the start of the line after a table: an empty line goes away,
    /// otherwise the caret steps into the last cell (lines never merge into a row).
    func backspaceAfterTable(at location: Int) -> Bool {
        let ns = string as NSString
        guard location > 0, ns.character(at: location - 1) == 10, let at = tableCell(at: location - 1),
              at.row == at.table.rows.count - 1, NSMaxRange(at.table.block) == location - 1,
              let last = at.cells.last else { return false }
        let line = contentLineRange(at: location)
        if line.length == 0 {
            replace(NSRange(location: location - 1, length: 1), with: "", caret: NSMaxRange(last.content))
        } else {
            setSelectedRange(NSRange(location: NSMaxRange(last.content), length: 0))
        }
        return true
    }

    // MARK: Deleting across cells

    /// The edit that deletes `range` without breaking a table it partly covers: in
    /// the table only cell text goes (borders and rows stay), and the line breaks
    /// around it stay too. Nil when `range` leaves every table whole or untouched.
    func tableSafeDeletion(of range: NSRange) -> (span: NSRange, text: String, caret: Int)? {
        guard let s = textStorage, range.length > 0, NSMaxRange(range) <= s.length else { return nil }
        var tables: [TableContext] = []
        var seen = Set<Int>()
        s.enumerateAttribute(.typeTable, in: range) { value, run, _ in
            guard value != nil, let block = tableBlock(at: run.location), seen.insert(block.location).inserted,
                  let t = tableContext(at: block.location) else { return }
            tables.append(t)
        }
        // A table taken whole goes like any text.
        tables = tables.filter { NSIntersectionRange($0.block, range) != $0.block }
        guard !tables.isEmpty else { return nil }
        if tables.count == 1, let one = tableCell(at: range.location), let other = tableCell(at: NSMaxRange(range)),
           one.row == other.row, one.index == other.index, one.table.block == tables[0].block,
           NSIntersectionRange(range, one.cells[one.index].segment) == range { return nil }

        // Characters to delete: the range, minus each partly covered table (and its edge line breaks),
        // plus the cell text of that table inside the range.
        var delete = IndexSet(integersIn: range.location..<NSMaxRange(range))
        for t in tables {
            let keepStart = range.location < t.block.location ? max(0, t.block.location - 1) : t.block.location
            let keepEnd = NSMaxRange(range) > NSMaxRange(t.block) ? min(s.length, NSMaxRange(t.block) + 1) : NSMaxRange(t.block)
            delete.remove(integersIn: keepStart..<keepEnd)
            for (i, row) in t.rows.enumerated() where i != TableContext.divider {
                for cell in tableCells(in: row) {
                    let r = NSIntersectionRange(cell.content, range)
                    if r.length > 0 { delete.insert(integersIn: r.location..<NSMaxRange(r)) }
                }
            }
        }
        guard let first = delete.first, let last = delete.last else {
            return (NSRange(location: range.location, length: 0), "", range.location)
        }
        let span = NSRange(location: first, length: last + 1 - first)
        let ns = string as NSString
        var units: [unichar] = []
        for i in span.location..<NSMaxRange(span) where !delete.contains(i) { units.append(ns.character(at: i)) }
        return (span, String(utf16CodeUnits: units, count: units.count), first)
    }

    /// Deletes `range` keeping partly covered tables intact; false when it has no table to keep.
    func deleteKeepingTables(_ range: NSRange) -> Bool {
        guard let edit = tableSafeDeletion(of: range) else { return false }
        if edit.span.length > 0 { replace(edit.span, with: edit.text, caret: edit.caret) } else { setSelectedRange(NSRange(location: edit.caret, length: 0)) }
        return true
    }

    private func rowIndex(in table: TableContext, at location: Int) -> Int? {
        table.rows.firstIndex { location >= $0.location && location <= NSMaxRange($0) }
    }

    /// Tab / ⇧Tab: select the next or previous cell; Tab past the last cell adds a row.
    func moveToTableCell(forward: Bool) -> Bool {
        let sel = selectedRange()
        guard let table = tableContext(at: sel.location) else { return false }
        var cells: [NSRange] = []
        var current: Int?
        for (i, row) in table.rows.enumerated() where i != TableContext.divider {
            for cell in tableCells(in: row) {
                if current == nil, sel.location >= cell.segment.location, sel.location <= NSMaxRange(cell.segment) { current = cells.count }
                cells.append(cell.content)
            }
        }
        guard let current else { return false }
        let next = current + (forward ? 1 : -1)
        if next < 0 { return true }
        if next >= cells.count {
            appendTableRow(after: table.rows.count - 1, in: table)
            return true
        }
        let target = cells[next]
        setSelectedRange(target.length > 0 ? target : NSRange(location: target.location, length: 0))
        return true
    }

    /// Return in a table adds an empty row below; Return in an empty last row ends the table.
    func insertTableRowOnNewline() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, let table = tableContext(at: sel.location), let index = rowIndex(in: table, at: sel.location) else { return false }
        let row = table.rows[index]
        let empty = tableCells(in: row).allSatisfy { $0.content.length == 0 }
        if empty, index == table.rows.count - 1, index > TableContext.divider {
            replace(row, with: "", caret: row.location)
            return true
        }
        appendTableRow(after: max(index, TableContext.divider), in: table)
        return true
    }

    private func appendTableRow(after index: Int, in table: TableContext) {
        let columns = max(1, table.rows.map { tableCells(in: $0).count }.max() ?? 1)
        let row = "|" + String(repeating: "   |", count: columns)
        let at = NSMaxRange(table.rows[index])
        replace(NSRange(location: at, length: 0), with: "\n" + row, caret: at + 3)
    }

    /// Backspace / Delete next to a cell border moves over it instead of
    /// deleting it (which would merge two cells and break the columns).
    func stepOverTablePipe(backward: Bool, at location: Int) -> Bool {
        let ns = string as NSString
        let i = backward ? location - 1 : location
        guard i >= 0, i < ns.length, ns.character(at: i) == 124, !isEscapeBackslash(i - 1), let table = tableContext(at: location) else { return false }
        guard table.rows.contains(where: { NSLocationInRange(i, $0) }) else { return false }
        setSelectedRange(NSRange(location: backward ? i : i + 1, length: 0))
        return true
    }

    // MARK: Structure

    /// Adds or removes rows and columns, rewriting the table with tidy, aligned source.
    func editTable(_ edit: TableEdit, at location: Int) {
        guard let table = tableContext(at: location), let index = rowIndex(in: table, at: location) else { return }
        let ns = string as NSString
        var matrix = table.rows.enumerated().filter { $0.offset != TableContext.divider }.map { _, row in
            tableCells(in: row).map { ns.substring(with: $0.content) }
        }
        let alignments = tableCells(in: table.rows[TableContext.divider]).map { cell -> String in
            let t = ns.substring(with: cell.content)
            return t.hasPrefix(":") && t.hasSuffix(":") ? "c" : t.hasSuffix(":") ? "r" : t.hasPrefix(":") ? "l" : ""
        }
        var aligns = alignments
        let columns = max(matrix.map(\.count).max() ?? 1, 1)
        matrix = matrix.map { $0 + Array(repeating: "", count: columns - $0.count) }
        aligns += Array(repeating: "", count: max(0, columns - aligns.count))
        var r = index == 0 ? 0 : max(0, index - 1)
        var c = tableCells(in: table.rows[index]).firstIndex { location >= $0.segment.location && location <= NSMaxRange($0.segment) } ?? 0
        c = min(c, columns - 1)

        switch edit {
        case .rowAbove:
            r = max(1, r)
            matrix.insert(Array(repeating: "", count: columns), at: r)
        case .rowBelow:
            r += 1
            matrix.insert(Array(repeating: "", count: columns), at: r)
        case .columnLeft, .columnRight:
            if edit == .columnRight { c += 1 }
            for i in matrix.indices { matrix[i].insert("", at: c) }
            aligns.insert("", at: c)
        case .deleteRow:
            guard r > 0 else { NSSound.beep(); return }
            matrix.remove(at: r)
            r = min(r, matrix.count - 1)
        case .deleteColumn:
            guard columns > 1 else { return editTable(.deleteTable, at: location) }
            for i in matrix.indices { matrix[i].remove(at: c) }
            aligns.remove(at: c)
            c = min(c, columns - 2)
        case .deleteTable:
            deleteLine(containing: table.block)
            return
        }
        let (text, cellStarts) = Self.serializeTable(matrix, aligns: aligns)
        replace(table.block, with: text, caret: table.block.location + cellStarts[r][c])
    }

    /// Pipe-table source with columns padded to equal width, and the offset
    /// of each cell's text (row-major, divider excluded).
    static func serializeTable(_ matrix: [[String]], aligns: [String]) -> (String, [[Int]]) {
        let columns = matrix.map(\.count).max() ?? 0
        var widths = [Int](repeating: 3, count: columns)
        for row in matrix { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], cell.count) } }
        var lines: [String] = []
        var starts: [[Int]] = []
        var offset = 0
        func line(_ cells: [String]) -> (String, [Int]) {
            var text = "|"
            var cellStarts: [Int] = []
            for (i, cell) in cells.enumerated() {
                text += " "
                cellStarts.append(offset + (text as NSString).length)
                text += cell + String(repeating: " ", count: max(0, widths[i] - cell.count)) + " |"
            }
            return (text, cellStarts)
        }
        for (n, row) in matrix.enumerated() {
            let (text, s) = line(row)
            lines.append(text); starts.append(s)
            offset += (text as NSString).length + 1
            if n == 0 {
                let divider = "|" + widths.enumerated().map { i, w in
                    let a = i < aligns.count ? aligns[i] : ""
                    let dashes = String(repeating: "-", count: max(3, w) - (a == "c" ? 2 : a.isEmpty ? 0 : 1))
                    return " " + (a == "c" || a == "l" ? ":" : "") + dashes + (a == "c" || a == "r" ? ":" : "") + " |"
                }.joined()
                lines.append(divider)
                offset += (divider as NSString).length + 1
            }
        }
        return (lines.joined(separator: "\n"), starts)
    }

    // MARK: Drawing

    /// Each row of `table` (not the divider): its line's used rect in view coordinates.
    func tableRowRects(_ table: NSRange) -> [(range: NSRange, rect: NSRect)] {
        guard let lm = layoutManager, let s = textStorage, NSMaxRange(table) <= s.length else { return [] }
        var rows: [(NSRange, NSRect)] = []
        let glyphs = lm.glyphRange(forCharacterRange: table, actualCharacterRange: nil)
        lm.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, range, _ in
            let chars = lm.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            guard chars.length > 0, s.attribute(.typeAtomic, at: chars.location, effectiveRange: nil) == nil else { return }
            rows.append((chars, used.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)))
        }
        return rows
    }

    /// The x of each column border of `table`, in view coordinates (only those inside the text column).
    func tableBorders(_ table: NSRange) -> [CGFloat] {
        guard let s = textStorage, let tc = textContainer, table.location < s.length,
              let layout = s.attribute(.typeTableLayout, at: table.location, effectiveRange: nil) as? TableLayout else { return [] }
        let limit = (textContainerOrigin.x + tc.size.width).rounded()
        return layout.borders.map { ($0 + textContainerOrigin.x).rounded() }.filter { $0 <= limit }
    }

    /// Draws a hidden-syntax table as a grid: rounded outline, a tinted header
    /// and hairlines between rows and columns (where the invisible pipes are).
    /// The grid spans the widest row (shorter rows end in empty cells) and stops
    /// at the text column when the table is wider than it.
    func drawTableGrid(_ table: NSRange) {
        let columns = tableBorders(table)
        let rows = tableRowRects(table).map(\.rect)
        guard let rect = tableGridRect(columns: columns, rows: rows) else { return }
        // Hairlines sit halfway between the text of neighbouring rows.
        let lines = zip(rows, rows.dropFirst()).map { (($0.maxY + $1.minY) / 2).rounded() }
        let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        palette.tableHeader.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: (lines.first ?? rect.maxY) - rect.minY).fill()
        palette.rule.setFill()
        for y in lines { NSRect(x: rect.minX, y: y - 0.5, width: rect.width, height: 1).fill() }
        for x in columns.dropFirst().dropLast() { NSRect(x: x - 0.5, y: rect.minY, width: 1, height: rect.height).fill() }
        NSGraphicsContext.restoreGraphicsState()
        palette.rule.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }

    /// The rect a table's grid is drawn in (on whole points, so it can reach a little past its rows' lines).
    func tableGridRect(_ table: NSRange) -> NSRect? {
        tableGridRect(columns: tableBorders(table), rows: tableRowRects(table).map(\.rect))
    }

    private func tableGridRect(columns: [CGFloat], rows: [NSRect]) -> NSRect? {
        guard let config, let firstRow = rows.first, let lastRow = rows.last, columns.count >= 2 else { return nil }
        let pad = MarkdownStyler.tableRowPadding(fontSize: config.fontSize)
        let top = (firstRow.minY - pad).rounded()
        let bottom = (lastRow.maxY + pad).rounded()
        return NSRect(x: columns.first!, y: top, width: columns.last! - columns.first!, height: bottom - top)
    }
}
