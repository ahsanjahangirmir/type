import AppKit

/// List items as an outline: the lines nested under an item (its continuation lines and the items
/// under it) sit under its text, and a list item zoomed into is drawn as the page's title with what
/// is under it as the page's top level. The text never changes for this: the indentation that nests
/// the lines in the Markdown is hidden, and paragraph indents place them.
extension MarkdownStyler {
    /// The list item a page is zoomed into (see TypeTextView+Outline): its own line is drawn like
    /// the page's top heading, and the lines under it as the page's top level.
    struct ListZoom: Equatable {
        /// The item's own line.
        var title: NSRange
        /// Its line through its last line: what the zoom shows.
        var range: NSRange
        /// The indentation every line under it carries, in columns (a tab counts four). Hidden while
        /// zoomed: a line carrying just that much shows at the page's left edge.
        var columns: Int

        /// Whether `location` is on a line under the title, inside the zoom.
        func holds(_ location: Int) -> Bool {
            location >= NSMaxRange(title) && location < NSMaxRange(range)
        }
    }

    /// How much larger than the body a zoomed item's title is drawn: the page's top heading.
    static let zoomTitleScale: CGFloat = 1.85

    /// The side of a checklist box drawn with text of `font` on a page whose body is `bodySize`: the
    /// body's box, or for a zoomed item's title a box grown with its letters (a little less than they are).
    static func taskBoxSide(bodySize: CGFloat, font: NSFont) -> CGFloat {
        let body = (bodySize * 0.95).rounded()
        let scale = font.pointSize / max(1, bodySize)
        guard scale > 1.2 else { return body }
        return (body * (1 + (scale - 1) * 0.55)).rounded()
    }

    /// The leading blanks of `line`: how many characters, and how many columns (a tab counts four).
    static func leadingBlanks(_ ns: NSString, _ line: NSRange) -> (chars: Int, columns: Int, blank: Bool) {
        var chars = 0, columns = 0
        let end = NSMaxRange(line)
        var i = line.location
        while i < end {
            let c = ns.character(at: i)
            if c == 32 { columns += 1 } else if c == 9 { columns += 4 } else { break }
            chars += 1
            i += 1
        }
        let blank = i >= end || ns.character(at: i) == 10 || ns.character(at: i) == 13
        return (chars, columns, blank)
    }

    /// How many leading characters of `line` the zoom hides (none outside a zoomed item): the
    /// indentation every line under the item carries.
    func zoomHiddenIndent(_ ns: NSString, line: NSRange) -> Int {
        guard let zoom = activeListZoom, zoom.holds(line.location) else { return 0 }
        return Self.leadingBlankChars(ns, line, columns: zoom.columns)
    }

    /// How many of `line`'s leading blanks fit in `columns` (a tab counts four).
    static func leadingBlankChars(_ ns: NSString, _ line: NSRange, columns limit: Int) -> Int {
        var chars = 0, columns = 0
        var i = line.location
        while i < NSMaxRange(line) {
            let c = ns.character(at: i)
            let width = c == 32 ? 1 : c == 9 ? 4 : 0
            guard width > 0, columns + width <= limit else { break }
            columns += width
            chars += 1
            i += 1
        }
        return chars
    }

    // MARK: The zoomed item's title

    /// The line of the list item zoomed into, drawn as the page's title: the top heading's size, face
    /// and spacing, without its bullet or number. A checklist item keeps its box, sized to the title.
    func styleZoomTitle(_ s: NSTextStorage, ns: NSString, line: NSRange, enclosing: NSRange, match m: NSTextCheckingResult) {
        let scale = Self.zoomTitleScale
        let titleFont = font(scale: scale, bold: true, heading: true)
        s.addAttributes([.font: titleFont, .typeHeading: 1], range: line)
        let p = paragraphStyle(spacingBefore: config.fontSize * 0.9, scale: scale).mutableCopy() as! NSMutableParagraphStyle
        let prefix = NSRange(location: line.location, length: m.range.length)
        let rest = NSRange(location: NSMaxRange(prefix), length: NSMaxRange(line) - NSMaxRange(prefix))
        if m.range(at: 3).location != NSNotFound {
            let box = NSRange(location: line.location + m.range(at: 3).location, length: m.range(at: 3).length)
            let done = ns.substring(with: box).lowercased().contains("x")
            s.addAttribute(.foregroundColor, value: accentColor, range: box)
            if done { s.addAttributes([.foregroundColor: mutedColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest) }
            // As in the body: the indent, bullet and brackets hidden, the box drawn over the middle character.
            hideRange(s, NSRange(location: line.location, length: box.location - line.location), prefix: true)
            hideRange(s, NSRange(location: box.location, length: 1), prefix: true)
            hideRange(s, NSRange(location: box.location + 2, length: 1), prefix: true)
            let mid = NSRange(location: box.location + 1, length: 1)
            let side = Self.taskBoxSide(bodySize: config.fontSize, font: titleFont)
            let advance = (side * 1.25 / 0.95).rounded()
            let charWidth = (ns.substring(with: mid) as NSString).size(withAttributes: [.font: titleFont]).width
            s.addAttributes([.foregroundColor: NSColor.clear, .typeTaskBox: done, .kern: advance - charWidth, .typeHiddenPrefix: true], range: mid)
            let trailing = NSRange(location: box.location + 3, length: max(0, box.length - 3))
            s.addAttribute(.typeHiddenPrefix, value: true, range: trailing)
            // Wrapped lines of the title align with its text, after the box.
            p.headIndent = advance + (ns.substring(with: trailing) as NSString).size(withAttributes: [.font: titleFont]).width
        } else {
            marker(s, prefix, prefix: true)
        }
        p.firstLineHeadIndent = 0
        s.addAttribute(.paragraphStyle, value: p, range: enclosing)
        styleInline(s, ns: ns, range: rest)
    }

    // MARK: Continuation lines

    /// A plain line indented under a list item (part of the item, like WorkFlowy's notes): its
    /// indentation is hidden and it sits under the item's text, its wrapped lines too. Under a
    /// zoomed item's title it is the page's top level. Returns where its text starts, or nil when
    /// the line isn't one.
    func styleContinuationLine(_ s: NSTextStorage, ns: NSString, line: NSRange, enclosing: NSRange) -> Int? {
        let lead = Self.leadingBlanks(ns, line)
        guard lead.chars > 0 else { return nil }
        // A line of nothing but blanks is the item's only right under its lines (as when its text
        // was just deleted, so the caret stays put); further down it is the page's.
        if lead.blank, activeListZoom?.holds(line.location) != true {
            guard line.location > 0, !Self.leadingBlanks(ns, ns.lineRange(for: NSRange(location: line.location - 1, length: 0))).blank else { return nil }
        }
        guard let owner = continuationOwner(of: line, columns: lead.columns, in: ns) else { return nil }
        let indent = owner.title ? 0 : (s.attribute(.paragraphStyle, at: owner.line.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
        let blanks = NSRange(location: line.location, length: lead.chars)
        hideRange(s, blanks, prefix: true)
        s.removeAttribute(.kern, range: blanks)
        let p = paragraphStyle(headIndent: indent, firstLineIndent: indent).mutableCopy() as! NSMutableParagraphStyle
        // Inside a list the lines sit close together; the page's top level keeps a paragraph's gap.
        if !owner.title, continuesList(after: enclosing, in: ns) { p.paragraphSpacing = (config.fontSize * 0.2).rounded() }
        s.addAttribute(.paragraphStyle, value: p, range: enclosing)
        return NSMaxRange(blanks)
    }

    /// A fenced code block nested under a list item (its fence indented under the item): the columns
    /// of indentation that nest it, which its lines hide as a note's do, and the item's text indent,
    /// where the block (its background too) then starts. Nil for a block that isn't nested.
    func nestedCodeIndent(_ s: NSTextStorage, ns: NSString, block: NSRange) -> (columns: Int, indent: CGFloat)? {
        let fence = ns.lineRange(for: NSRange(location: block.location, length: 0))
        let lead = Self.leadingBlanks(ns, fence)
        guard lead.columns > 0, !lead.blank, let owner = continuationOwner(of: fence, columns: lead.columns, in: ns) else { return nil }
        let indent = owner.title ? 0 : (s.attribute(.paragraphStyle, at: owner.line.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
        return (lead.columns, indent)
    }

    /// The list item an indented plain line belongs to: the nearest list item above with less
    /// indentation, across blank lines and the item's other lines (as BlockMap nests them).
    /// `title` when it is the zoomed item, whose lines show as the page's top level.
    private func continuationOwner(of line: NSRange, columns: Int, in ns: NSString) -> (line: NSRange, title: Bool)? {
        var location = line.location
        for _ in 0..<600 {
            guard location > 0 else { return nil }
            let previous = ns.lineRange(for: NSRange(location: location - 1, length: 0))
            location = previous.location
            let lead = Self.leadingBlanks(ns, previous)
            if lead.blank { continue }
            if let zoom = activeListZoom, previous.location == zoom.title.location { return (previous, true) }
            if lead.columns < columns, MDPattern.list.firstMatch(in: ns.substring(with: previous), range: NSRange(location: 0, length: previous.length)) != nil {
                return (previous, false)
            }
            // A line at the left edge ends the item (a heading, a paragraph, a fence).
            if lead.columns == 0 { return nil }
        }
        return nil
    }

    /// Whether the line after `enclosing` goes on with the list: a list item, or a plain line
    /// indented under one (at the page's top level of a zoom, a plain line starts a paragraph). A
    /// quote, fence, table or image keeps the gap before it.
    func continuesList(after enclosing: NSRange, in ns: NSString) -> Bool {
        let next = NSMaxRange(enclosing)
        guard next < ns.length else { return false }
        let line = ns.lineRange(for: NSRange(location: next, length: 0))
        let text = ns.substring(with: line)
        let all = NSRange(location: 0, length: line.length)
        if MDPattern.list.firstMatch(in: text, range: all) != nil { return true }
        let lead = Self.leadingBlanks(ns, line)
        guard !lead.blank, lead.columns > 0 else { return false }
        let body = text.dropFirst(lead.chars)
        if body.hasPrefix("```") || body.hasPrefix("~~~") || body.hasPrefix("|") { return false }
        if [MDPattern.quote, MDPattern.rule, MDPattern.blockImage].contains(where: { $0.firstMatch(in: text, range: all) != nil }) { return false }
        if let zoom = activeListZoom, zoom.holds(line.location) { return lead.columns > zoom.columns }
        return true
    }

    /// `range` grown over the lines a restyle must take with it: a list item's continuation lines
    /// sit under its text, so they follow the item. Those right below it always (cheap: typing in
    /// the item restyles them); after an edit to an item's bullet, number, box or indentation (which
    /// moves its text) or across lines, the whole indented run below.
    func extendedOverContinuations(_ range: NSRange, edited: NSRange?, in ns: NSString) -> NSRange {
        guard NSMaxRange(range) < ns.length else { return range }
        var structural = edited == nil
        if let edited {
            let first = ns.lineRange(for: NSRange(location: min(edited.location, ns.length), length: 0))
            if NSMaxRange(edited) > NSMaxRange(first) {
                structural = true
            } else if let m = MDPattern.list.firstMatch(in: ns.substring(with: first), range: NSRange(location: 0, length: first.length)),
                      edited.location <= first.location + m.range.length {
                structural = true
            }
        }
        var end = NSMaxRange(range)
        var count = 0
        while end < ns.length, count < (structural ? 400 : 48) {
            let line = ns.lineRange(for: NSRange(location: end, length: 0))
            let lead = Self.leadingBlanks(ns, line)
            if !lead.blank {
                guard lead.columns > 0 else { break }
                if !structural, MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) != nil { break }
            }
            end = NSMaxRange(line)
            count += 1
        }
        return NSRange(location: range.location, length: end - range.location)
    }
}
