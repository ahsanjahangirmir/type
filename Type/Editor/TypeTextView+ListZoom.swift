import AppKit

/// Zooming into a list item (see TypeTextView+Outline). The item's line becomes the page's title and
/// the lines under it the page's top level (MarkdownStyler+Outline draws them so), and whatever is
/// written there stays inside the item: indented under it in the Markdown, that indentation hidden.
extension TypeTextView {
    // MARK: Where the zoom is

    /// Whether `section` is the page itself: a title heading with the page's name, with nothing but
    /// blank lines outside it. The page's breadcrumb already stands for it, so it is never a zoom or
    /// a breadcrumb of its own (zooming into it shows the page).
    func isWholePage(_ section: BlockMap.Section, in ns: NSString) -> Bool {
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let after = NSMaxRange(section.range)
        guard after <= ns.length, let page = outlining.pageTitle?() else { return false }
        // Named as its breadcrumb would be (see EditorController.zoomTrail).
        let name = DocumentAnalysis.stripInline(String(ns.substring(with: section.heading).drop { $0 == "#" }))
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(page) == .orderedSame else { return false }
        return ns.rangeOfCharacter(from: content, options: [], range: NSRange(location: 0, length: section.range.location)).location == NSNotFound
            && ns.rangeOfCharacter(from: content, options: [], range: NSRange(location: after, length: ns.length - after)).location == NSNotFound
    }

    /// Where the page is zoomed and what that sits in, outermost first: the sections around it, then
    /// the list items it is nested in, down to the zoom itself (each where its line starts). These
    /// are the breadcrumbs, and Esc steps back along them one at a time.
    func zoomChain() -> [Int] {
        guard let zoom = outlining.zoom else { return [] }
        let map = blockMap
        var sections: [BlockMap.Section] = []
        var items: [Int] = []
        if let section = map.section(at: zoom.location) {
            sections = map.ancestors(of: section) + [section]
        } else if let item = map.itemIndex(at: zoom.location) {
            if let s = map.section(containing: zoom.location) { sections = map.ancestors(of: s) + [s] }
            var next: Int? = item
            while let i = next {
                items.insert(map.items[i].line.location, at: 0)
                next = map.items[i].parent
            }
        } else {
            return []
        }
        return sections.filter { !isWholePage($0, in: map.text) }.map(\.heading.location) + items
    }

    // MARK: How the zoomed item is drawn

    /// The list item zoomed into, as the styler draws it; nil while zoomed into a section or not at all.
    func listZoomStyle() -> MarkdownStyler.ListZoom? {
        let o = outlining
        guard let zoom = o.zoom else { return nil }
        if o.observer != nil, let cached = o.listZoomCache, cached.version == o.version, cached.zoom == zoom { return cached.value }
        let ns = string as NSString
        var value: MarkdownStyler.ListZoom?
        if NSMaxRange(zoom) <= ns.length, blockMap.itemIndex(at: zoom.location) != nil {
            let title = ns.lineRange(for: NSRange(location: zoom.location, length: 0))
            // The depth of the lines under the item holds while the zoom lasts: a line an edit leaves
            // shallower is put back (`keepWritingInZoomedItem`) rather than moving the others.
            let held = o.styledZoom.flatMap { $0.anchor == title.location ? $0.columns : nil }
            value = .init(title: title, range: zoom, columns: held ?? Self.columns(of: zoomChildIndent(title: title, zoom: zoom, in: ns)))
        }
        o.listZoomCache = (o.version, zoom, value)
        return value
    }

    /// The indentation the lines under the zoomed item carry: as its children are indented (the
    /// least, when they differ, of at least two columns more than the item: one more is a slip, not
    /// a nesting), or with none yet, one level deeper than the item (four spaces, the nesting
    /// `indentListItem` makes).
    func zoomChildIndent(title: NSRange, zoom: NSRange, in ns: NSString) -> String {
        let own = MarkdownStyler.leadingBlanks(ns, title)
        var least: (columns: Int, indent: String)?
        var location = NSMaxRange(title)
        let end = min(NSMaxRange(zoom), ns.length)
        while location < end {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let lead = MarkdownStyler.leadingBlanks(ns, line)
            guard !lead.blank, lead.columns >= own.columns + 2, lead.columns < (least?.columns ?? .max) else { continue }
            least = (lead.columns, ns.substring(with: NSRange(location: line.location, length: lead.chars)))
        }
        return least?.indent ?? ns.substring(with: NSRange(location: title.location, length: own.chars)) + "    "
    }

    static func columns(of indent: String) -> Int {
        indent.utf16.reduce(0) { $0 + ($1 == 9 ? 4 : 1) }
    }

    /// Restyles what the zoom changed the look of: the item zoomed into (or out of) is drawn as the
    /// title or as an item again, and the lines under it lose or get back their indentation.
    func restyleForListZoom() {
        let o = outlining
        let now = listZoomStyle()
        let old = o.styledZoom
        if let now, let old, now.title.location == old.anchor, now.columns == old.columns {
            o.styledZoom = (old.anchor, old.columns, now.range)
            return
        }
        guard now != nil || old != nil else { return }
        o.styledZoom = now.map { ($0.title.location, $0.columns, $0.range) }
        let length = (string as NSString).length
        var range = now?.range ?? old!.range
        if let old, now != nil { range = NSUnionRange(range, old.range) }
        let start = min(range.location, length)
        // What Find reads changes with it (the indentation and markers the zoom hides).
        noteFindClientWillChange()
        o.restyle?(NSRange(location: start, length: min(NSMaxRange(range), length) - start))
    }

    /// Keeps the styled zoom's range over the same text through an edit (it is restyled from there
    /// when the zoom changes). An edit across its edges widens it.
    func listZoomTextChanged(edited: NSRange, delta: Int) {
        let o = outlining
        let oldEnd = NSMaxRange(edited) - delta
        if o.zoom != nil {
            o.zoomEdit = o.zoomEdit.map { NSUnionRange(edited, $0.location >= oldEnd ? NSRange(location: $0.location + delta, length: $0.length) : $0) } ?? edited
        }
        guard let styled = o.styledZoom else { return }
        let r = styled.range
        var anchor = styled.anchor
        var range: NSRange
        if edited.location >= r.location && oldEnd <= NSMaxRange(r) {
            range = NSRange(location: r.location, length: max(0, r.length + delta))
        } else if oldEnd <= r.location {
            range = NSRange(location: r.location + delta, length: r.length)
            anchor += delta
        } else if edited.location >= NSMaxRange(r) {
            range = r
        } else {
            let start = min(r.location, edited.location)
            range = NSRange(location: start, length: max(NSMaxRange(edited), NSMaxRange(r) + delta) - start)
            anchor = -1
        }
        o.styledZoom = (anchor, styled.columns, range)
    }

    // MARK: Writing in a zoomed item

    /// The zoomed item's title line (without its newline), where its text starts, and the
    /// indentation of the lines under it.
    private func zoomedItemTitle(_ z: MarkdownStyler.ListZoom) -> (line: NSRange, textStart: Int, indent: String) {
        let ns = string as NSString
        let line = contentLineRange(at: z.title.location)
        return (line, blockPrefixEnd(of: line), zoomIndent(z, in: ns))
    }

    /// The indentation of a line at the zoomed item's top level: as such a line has it, or the
    /// item's own followed by spaces.
    func zoomIndent(_ z: MarkdownStyler.ListZoom, in ns: NSString) -> String {
        var location = NSMaxRange(z.title)
        let end = min(NSMaxRange(z.range), ns.length)
        while location < end {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let lead = MarkdownStyler.leadingBlanks(ns, line)
            if !lead.blank, lead.columns == z.columns { return ns.substring(with: NSRange(location: line.location, length: lead.chars)) }
        }
        let own = MarkdownStyler.leadingBlanks(ns, z.title)
        return ns.substring(with: NSRange(location: z.title.location, length: own.chars)) + String(repeating: " ", count: max(0, z.columns - own.columns))
    }

    /// Whether `location` is on a line under the zoomed item's title (the very end of the page too).
    private func isUnderTitle(_ location: Int, _ z: MarkdownStyler.ListZoom) -> Bool {
        z.holds(location) || (location == NSMaxRange(z.range) && location == (string as NSString).length && location > NSMaxRange(contentLineRange(at: z.title.location)))
    }

    /// Return in a list item zoomed into. On the title: a new line under it, the item's first child,
    /// taking the text after the caret along (the title stays whole when the caret is at its start).
    /// On a line under it: an empty list item ends its list on an empty line, and at the end of a
    /// plain line a new line starts at the same depth, both inside the item. The rest is left to the
    /// usual handling (`keepWritingInZoomedItem` keeps it inside). `openers` reopen the inline spans
    /// the break cuts through (see `breakLineOutsideSpans`, which closes them first).
    func newlineInZoomedItem(openers: String = "") -> Bool {
        guard let z = listZoomStyle(), !hasMarkedText() else { return false }
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let title = zoomedItemTitle(z)
        if sel.location >= title.line.location, sel.location <= NSMaxRange(title.line) {
            let end = NSMaxRange(title.line)
            let at = max(sel.location, title.textStart)
            var tail = at < end ? ns.substring(with: NSRange(location: at, length: end - at)) : ""
            if at == title.textStart { tail = "" }
            let cut = tail.isEmpty ? end : at
            tail = String(tail.drop { $0 == " " || $0 == "\t" })
            let inserted = "\n" + title.indent + (tail.isEmpty ? "" : openers)
            replace(NSRange(location: cut, length: end - cut), with: inserted + tail, caret: cut + (inserted as NSString).length)
            return true
        }
        guard isUnderTitle(sel.location, z), !isInsideCode(at: sel.location) else { return false }
        let line = contentLineRange(at: sel.location)
        let text = ns.substring(with: line)
        let all = NSRange(location: 0, length: line.length)
        if let m = MDPattern.list.firstMatch(in: text, range: all) {
            // An empty item ends the list, as on the page: an empty line, at the item's top level.
            guard sel.location >= line.location + m.range.length,
                  (text as NSString).substring(from: m.range.length).trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            replace(line, with: title.indent, caret: line.location + (title.indent as NSString).length)
            return true
        }
        guard MDPattern.quote.firstMatch(in: text, range: all) == nil, sel.location == NSMaxRange(line), isFormattableLine(line) else { return false }
        let lead = MarkdownStyler.leadingBlanks(ns, line)
        let indent = lead.columns >= z.columns ? (text as NSString).substring(to: lead.chars) : title.indent
        if lead.blank {
            // A line left empty keeps no indentation.
            replace(line, with: "\n" + indent, caret: line.location + 1 + (indent as NSString).length)
        } else {
            replace(NSRange(location: sel.location, length: 0), with: "\n" + indent, caret: sel.location + 1 + (indent as NSString).length)
        }
        return true
    }

    /// Backspace at the start of a line's text while zoomed. The title's prefix stays (the zoom shows
    /// that heading or item). Under a zoomed item's title, a line keeps inside the item: an item's
    /// bullet, number or box goes, a line indented deeper moves out to the top level, and a line at
    /// the top level joins the line above.
    func backspaceInZoom(at location: Int) -> Bool {
        guard let zoom = outlining.zoom, !hasMarkedText() else { return false }
        let titleLine = contentLineRange(at: zoom.location)
        let titleStart = blockPrefixEnd(of: titleLine)
        if location == titleStart, titleStart > titleLine.location {
            NSSound.beep()
            return true
        }
        guard let z = listZoomStyle(), isUnderTitle(location, z) else { return false }
        let ns = string as NSString
        let line = contentLineRange(at: location)
        guard line.location > NSMaxRange(titleLine) else { return false }
        let text = ns.substring(with: line)
        let all = NSRange(location: 0, length: line.length)
        let lead = MarkdownStyler.leadingBlanks(ns, line)
        let indent = zoomedItemTitle(z).indent
        let length = (indent as NSString).length
        if line.length > 0, textStorage?.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil {
            // In code, only from just after the hidden indentation: joins the line above.
            let hidden = NSRange(location: line.location, length: min(lead.chars, length))
            guard location == NSMaxRange(hidden), hidden.length > 0 else { return false }
            replace(NSRange(location: line.location - 1, length: hidden.length + 1), with: "", caret: line.location - 1)
            return true
        }
        let textStart = blockPrefixEnd(of: line)
        guard location == textStart, isFormattableLine(line) else { return false }
        if MDPattern.list.firstMatch(in: text, range: all) != nil || lead.columns > z.columns {
            replace(NSRange(location: line.location, length: textStart - line.location), with: indent, caret: line.location + length)
            return true
        }
        guard MDPattern.quote.firstMatch(in: text, range: all) == nil else { return false }
        replace(NSRange(location: line.location - 1, length: textStart - line.location + 1), with: "", caret: line.location - 1)
        return true
    }

    /// Tab and Shift-Tab in a zoomed item: its title is the page's title, so it is never indented or
    /// outdented here; and nothing under it is outdented out of it.
    func indentInZoomedItem(outdent: Bool) -> Bool {
        guard let z = listZoomStyle() else { return false }
        let ns = string as NSString
        let sel = selectedRange()
        let lines = ns.lineRange(for: sel)
        if lines.location <= z.title.location {
            NSSound.beep()
            return true
        }
        guard outdent else { return false }
        // In code, Shift-Tab does what it does on the page (nothing moves out of the block).
        if let s = textStorage, lines.location < s.length, s.attribute(.typeCodeBlock, at: lines.location, effectiveRange: nil) != nil { return false }
        var location = lines.location
        while location < NSMaxRange(lines) {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let lead = MarkdownStyler.leadingBlanks(ns, line)
            if !lead.blank, lead.columns > z.columns { return false }
        }
        NSSound.beep()
        return true
    }

    /// Text pasted or dropped into a zoomed item stays inside it: the lines after the first lose the
    /// indentation they share and take the indentation of the line pasted into (at least the item's).
    func pastedIntoZoomedItem(_ text: String, at location: Int) -> String {
        guard text.contains("\n"), let z = listZoomStyle() else { return text }
        let ns = string as NSString
        let line = contentLineRange(at: location)
        let lead = MarkdownStyler.leadingBlanks(ns, line)
        let indent = line.location > z.title.location && lead.columns >= z.columns
            ? ns.substring(with: NSRange(location: line.location, length: lead.chars))
            : zoomedItemTitle(z).indent
        var lines = text.components(separatedBy: "\n")
        let rest = lines.dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let shared = rest.map { Self.columns(of: String($0.prefix { $0 == " " || $0 == "\t" })) }.min() ?? 0
        for i in lines.indices.dropFirst() {
            let blank = lines[i].trimmingCharacters(in: .whitespaces).isEmpty
            lines[i] = blank ? "" : indent + Self.dropColumns(shared, from: lines[i])
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Blocks put in where indentation is hidden

    /// The indentation lines put in at `location` must carry to stay where it is, when that
    /// indentation is hidden: on a line under a zoomed item's title, the line's own (at least the
    /// item's); on a line written under a list item, that line's. Nil anywhere else, and before the
    /// line's text starts.
    func hiddenIndent(forInsertionAt location: Int) -> String? {
        let ns = string as NSString
        guard location <= ns.length else { return nil }
        let line = contentLineRange(at: location)
        let lead = MarkdownStyler.leadingBlanks(ns, line)
        guard location >= line.location + lead.chars else { return nil }
        let own = ns.substring(with: NSRange(location: line.location, length: lead.chars))
        if let z = listZoomStyle(), line.location > z.title.location, isUnderTitle(line.location, z) {
            return lead.columns >= z.columns ? own : zoomedItemTitle(z).indent
        }
        return isNoteLine(line) ? own : nil
    }

    /// Whether `line` is a plain line written under a list item, its indentation hidden (see
    /// `MarkdownStyler.styleContinuationLine`): not an item, quote, code, table or drawn block.
    func isNoteLine(_ line: NSRange) -> Bool {
        let ns = string as NSString
        guard let s = textStorage, line.location < s.length, MarkdownStyler.leadingBlanks(ns, line).chars > 0,
              s.attribute(.typeHiddenPrefix, at: line.location, effectiveRange: nil) != nil else { return false }
        let text = ns.substring(with: line)
        let all = NSRange(location: 0, length: line.length)
        return MDPattern.list.firstMatch(in: text, range: all) == nil && MDPattern.quote.firstMatch(in: text, range: all) == nil
            && ![NSAttributedString.Key.typeCodeBlock, .typeQuoteBar, .typeTable, .typeAtomic, .typeBoard]
                .contains(where: { s.attribute($0, at: line.location, effectiveRange: nil) != nil })
    }

    /// A block template (a table, a code block, a board…) to put in at `location`, and `caret` (an
    /// offset in it) moved with it: where the line's indentation is hidden (`hiddenIndent`), every
    /// line after the first carries it too, so the whole block stays there with its own nesting
    /// (left at the margin, its lines would leave the item; lifted one by one, flattened).
    func indentedTemplate(_ text: String, at location: Int, caret: Int) -> (text: String, caret: Int) {
        guard text.contains("\n"), let indent = hiddenIndent(forInsertionAt: location) else { return (text, caret) }
        let length = (indent as NSString).length
        var out = "", mapped = caret
        var offset = 0   // where the line starts in `text`
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 {
                out += "\n" + indent
                if caret >= offset { mapped += length }
            }
            out += line
            offset += (line as NSString).length + 1
        }
        return (out, mapped)
    }

    // MARK: Blocks asked for on an item's line

    /// Where a block (a table, a code block, a diagram, images…) asked for at `range` goes when that
    /// is in a list item's text, on the item's own line: under the item, right below its line, nested
    /// as the item's other lines are (four columns in from the item when nothing is nested under it
    /// yet). So it starts at the item's text, and folds, moves, zooms and indents with the item, as
    /// a code block written under it does. Nil anywhere else, and for a range reaching off the line.
    func blockPlaceUnderItem(for range: NSRange) -> (line: NSRange, text: Int, indent: String)? {
        let ns = string as NSString
        guard let s = textStorage, range.location < ns.length || range.location == ns.length && ns.length > 0 else { return nil }
        let line = contentLineRange(at: range.location)
        guard NSMaxRange(range) <= NSMaxRange(line), line.length > 0,
              let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)),
              range.location >= line.location + m.range.length else { return nil }
        // A list in code, a comment or a board's card is no item to nest under.
        let at = min(line.location, s.length - 1)
        guard ![NSAttributedString.Key.typeCodeBlock, .typeCode, .typeComment, .typeBoard, .typeTable, .typeAtomic]
            .contains(where: { s.attribute($0, at: at, effectiveRange: nil) != nil }) else { return nil }
        let own = MarkdownStyler.leadingBlanks(ns, line)
        var indent = ns.substring(with: NSRange(location: line.location, length: own.chars)) + "    "
        var next = NSMaxRange(ns.lineRange(for: NSRange(location: line.location, length: 0)))
        while next < ns.length {
            let below = ns.lineRange(for: NSRange(location: next, length: 0))
            let lead = MarkdownStyler.leadingBlanks(ns, below)
            if lead.blank { next = NSMaxRange(below); continue }
            if lead.columns > own.columns { indent = ns.substring(with: NSRange(location: below.location, length: lead.chars)) }
            break
        }
        return (line, line.location + m.range.length, indent)
    }

    /// Puts block `snippet` (`caret` an offset in it; nil leaves the caret where `range` was) under
    /// the list item whose text `range` is in (see `blockPlaceUnderItem`), in place of `range` (a
    /// slash command, a selection): the item's line keeps the rest of its text, and an item left
    /// with none keeps its bullet, the block under it. `trailingBlank` leaves a blank line under the
    /// block (a board, which would otherwise take the lines below it as more cards). One undo step.
    /// False when `range` isn't in an item's text.
    @discardableResult
    func insertBlockUnderItem(_ snippet: String, caret: Int?, replacing range: NSRange, trailingBlank: Bool = false) -> Bool {
        guard let place = blockPlaceUnderItem(for: range) else { return false }
        let ns = string as NSString
        var body = snippet as NSString
        var offset = caret
        while body.hasPrefix("\n") { body = body.substring(from: 1) as NSString; offset = offset.map { $0 - 1 } }
        while body.hasSuffix("\n") { body = body.substring(to: body.length - 1) as NSString }
        // What stays on the item's line: its text without `range` (nor blanks it leaves at the end).
        let rest = ns.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(place.line) - NSMaxRange(range)))
        var start = range.location
        let restIsBlank = rest.trimmingCharacters(in: .whitespaces).isEmpty
        if restIsBlank { while start > place.text, [32, 9].contains(ns.character(at: start - 1)) { start -= 1 } }
        var text = restIsBlank ? "" : rest
        var mapped: Int?
        var consumed = 0
        for line in (body as String).components(separatedBy: "\n") {
            let length = (line as NSString).length
            text += "\n" + place.indent
            if let o = offset, mapped == nil, o >= consumed, o <= consumed + length { mapped = (text as NSString).length + o - consumed }
            text += line
            consumed += length + 1
        }
        let span = NSRange(location: start, length: NSMaxRange(place.line) - start)
        // (The item line's newline ends the block's last line; a line after that is what follows.) A
        // table has a blank line under it before more text: a table (or a note) right below would run
        // into it, its rows read as the new table's. A line starting a block of its own (an item, a
        // quote, a fence, a heading, a divider, a comment) ends the table by itself, and a blank line
        // there would loosen the list.
        let endsInTable = (body as String).components(separatedBy: "\n").last?.trimmingCharacters(in: .whitespaces).hasPrefix("|") == true
        if trailingBlank || endsInTable, NSMaxRange(span) + 1 < ns.length, ns.character(at: NSMaxRange(span) + 1) != 10 {
            let after = ns.lineRange(for: NSRange(location: NSMaxRange(span) + 1, length: 0))
            let next = ns.substring(with: after).trimmingCharacters(in: .whitespacesAndNewlines)
            if !next.isEmpty, trailingBlank || !Self.startsOwnBlock(next) { text += "\n" }
        }
        // A folded item opens: what is put under it shows (nothing new goes in under a fold unseen).
        // Undo folds it again (after the text is back); redo opens it before the block goes back in.
        let anchor = place.line.location
        if isFolded(anchor) {
            if outlining.suspended == 0 {
                breakUndoCoalescing()
                registerRefold(anchor, hidden: outlining.hidden[anchor], length: ns.length)
            }
            unfold(anchor, animated: false)
        }
        replace(span, with: text, caret: start + (mapped ?? 0))
        return true
    }

    /// Before an edit that opens folded item `anchor` (the page `length` long): undoing it folds that
    /// item again as it was, once the text is back, unless a zoom now shows it; redoing it opens the
    /// item before the text goes back in, and registers this again for the next undo.
    private func registerRefold(_ anchor: Int, hidden: NSRange?, length: Int) {
        guard let um = undoManager, um.isUndoRegistrationEnabled else { return }
        um.registerUndo(withTarget: self) { [weak um] tv in
            guard tv.undoManager === um, (tv.string as NSString).length == length else { return }
            if !tv.foldHidesZoom(anchor) { tv.restoreFolds([anchor], hidden: hidden.map { [anchor: $0] } ?? [:]) }
            // Redo opens it only if it's folded then (and refolds on the next undo only what it opened).
            um?.registerUndo(withTarget: tv) { [weak um] tv in
                guard tv.undoManager === um, (tv.string as NSString).length == length, tv.isFolded(anchor) else { return }
                tv.registerRefold(anchor, hidden: tv.outlining.hidden[anchor], length: length)
                tv.unfold(anchor, animated: false)
            }
        }
    }

    /// Whether `line` (trimmed) starts a block of its own, which ends a table above it: a list item
    /// (an empty one too), a quote, a code fence, a heading, a divider or a comment.
    static func startsOwnBlock(_ line: String) -> Bool {
        [#"^([-*+]|\d{1,9}[.)])([ \t]|$)"#, #"^>"#, #"^(```|~~~)"#, #"^#{1,6}([ \t]|$)"#, #"^<!--"#, #"^([-*_])([ \t]*\1){2,}[ \t]*$"#]
            .contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    /// Whether `location` starts a line as it is drawn: nothing before it on the line but indentation
    /// that is hidden (see `hiddenIndent`).
    func startsDrawnLine(_ location: Int) -> Bool {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        return location == line.location || hiddenIndent(forInsertionAt: location) != nil
            && MarkdownStyler.leadingBlanks(ns, NSRange(location: line.location, length: location - line.location)).chars == location - line.location
    }

    /// `line` without `columns` columns of its leading blanks (a tab counts four).
    private static func dropColumns(_ columns: Int, from line: String) -> String {
        var left = columns
        var rest = Substring(line)
        while left > 0, let c = rest.first, c == " " || c == "\t" {
            left -= c == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        return String(rest)
    }

    /// After an edit while zoomed into a list item: a line under its title that lost the indentation
    /// nesting it in the item (a joined or ended line, a removed prefix, pasted or dropped text) gets
    /// it back, so the text stays inside, and the caret stays after it. Never while undoing or
    /// redoing: that puts the text back as it was. Nor in the outline's own edits (`applyOutlineEdit`,
    /// which `suspended` marks): those keep their lines inside themselves, and an edit made here then
    /// would be one their undo doesn't know of.
    func keepWritingInZoomedItem() {
        let o = outlining
        guard let edit = o.zoomEdit else { return }
        o.zoomEdit = nil
        guard o.suspended == 0, !o.keepingZoomWhole, let z = listZoomStyle(), undoManager?.isUndoing != true, undoManager?.isRedoing != true,
              !hasMarkedText() else { return }
        let ns = string as NSString
        let start = max(NSMaxRange(z.title), ns.lineRange(for: NSRange(location: min(edit.location, ns.length), length: 0)).location)
        let end = min(NSMaxRange(z.range), NSMaxRange(ns.lineRange(for: NSRange(location: min(NSMaxRange(edit), ns.length), length: 0))))
        guard start < end else { return }
        let indent = zoomedItemTitle(z).indent
        // The lines to put back, and the blanks each has now. They move in together, keeping their
        // nesting among themselves (several lines put in at once, as a block's): the least indented
        // takes the item's indentation, the others as much more as they had.
        var fixes: [(range: NSRange, columns: Int)] = []
        var location = start
        while location < end {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let lead = MarkdownStyler.leadingBlanks(ns, line)
            if !lead.blank, lead.columns < z.columns { fixes.append((NSRange(location: line.location, length: lead.chars), lead.columns)) }
        }
        guard let first = fixes.first?.range, let last = fixes.last?.range, let least = fixes.map(\.columns).min() else { return }
        let span = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let text = NSMutableString(string: ns.substring(with: span))
        let blanks = fixes.map { indent + Self.dropColumns(least, from: ns.substring(with: $0.range)) }
        for (fix, new) in zip(fixes, blanks).reversed() {
            text.replaceCharacters(in: NSRange(location: fix.range.location - span.location, length: fix.range.length), with: new)
        }
        // A position after a fixed line's start moves with the text; in its blanks, to its text.
        func moved(_ p: Int) -> Int {
            var shift = 0
            for (fix, new) in zip(fixes.map(\.range), blanks) where fix.location <= p {
                let length = (new as NSString).length
                if p <= NSMaxRange(fix) { return fix.location + shift + length }
                shift += length - fix.length
            }
            return p + shift
        }
        let sel = selectedRange()
        let selection = NSRange(location: moved(sel.location), length: max(0, moved(NSMaxRange(sel)) - moved(sel.location)))
        o.keepingZoomWhole = true
        defer { o.keepingZoomWhole = false }
        replace(span, with: text as String, caret: nil, select: selection)
    }

    // MARK: Lines written under an item

    /// Return on a line written under a list item, its indentation hidden (see
    /// `MarkdownStyler.styleContinuationLine`): the new line is indented as this one is, so it stays
    /// under the item's text instead of jumping out to the margin (the text after the caret goes
    /// along, without the blanks it started with). On a line left empty the indentation goes and the
    /// note ends, as Return on an empty item ends its list. `openers` reopen the inline spans the
    /// break cuts through (see `breakLineOutsideSpans`).
    func continueNoteOnNewline(openers: String = "") -> Bool {
        guard let s = textStorage, !hasMarkedText() else { return false }
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let line = contentLineRange(at: sel.location)
        let lead = MarkdownStyler.leadingBlanks(ns, line)
        guard lead.chars > 0, sel.location >= line.location + lead.chars || lead.blank,
              s.attribute(.typeHiddenPrefix, at: line.location, effectiveRange: nil) != nil,
              ![NSAttributedString.Key.typeCodeBlock, .typeQuoteBar, .typeTable, .typeAtomic].contains(where: { s.attribute($0, at: line.location, effectiveRange: nil) != nil })
        else { return false }
        let text = ns.substring(with: line)
        let all = NSRange(location: 0, length: line.length)
        guard MDPattern.list.firstMatch(in: text, range: all) == nil, MDPattern.quote.firstMatch(in: text, range: all) == nil else { return false }
        if lead.blank {
            replace(line, with: "", caret: line.location)
            return true
        }
        let indent = ns.substring(with: NSRange(location: line.location, length: lead.chars))
        var tail = sel.location
        while tail < NSMaxRange(line), ns.character(at: tail) == 32 || ns.character(at: tail) == 9 { tail += 1 }
        // (At the start of the text, the line left above keeps the indentation: typed on, it stays in the note.)
        replace(NSRange(location: sel.location, length: tail - sel.location), with: "\n" + indent + openers,
                caret: sel.location + 1 + (indent as NSString).length + (openers as NSString).length)
        return true
    }
}
