import AppKit

/// Deleting what the writer sees. Every deletion that covers more than one
/// character (a selection, a word, a line) goes through `deleteVisible`, which
/// keeps the Markdown underneath whole:
/// - formatting markers, link syntax, comments and escapes go with their text,
///   or stay when some of their text stays;
/// - a line keeps its prefix (`# `, `- `, `> `, `1. `, `- [ ] `) unless the line
///   goes entirely; a line joined onto the one above drops its own prefix;
/// - images, dividers, code fences and table rows are never cut in half.
extension TypeTextView {
    /// Where the text of `line` starts, after its heading / quote / list / checklist prefix.
    func blockPrefixEnd(of line: NSRange) -> Int {
        guard let s = textStorage, line.length > 0, line.location < s.length else { return line.location }
        for key in [NSAttributedString.Key.typeAtomic, .typeTable]
        where s.attribute(key, at: line.location, effectiveRange: nil) != nil { return line.location }
        let ns = string as NSString
        // Code has no prefix: its text starts at the line's start, or after the indentation that
        // nests its block under a list item (hidden, as below).
        var start = s.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil
            ? line.location : line.location + InlineFormatter.contentStart(of: ns.substring(with: line))
        // The hidden indentation of a line nested under a list item (see MarkdownStyler+Outline).
        while start < NSMaxRange(line), ns.character(at: start) == 32 || ns.character(at: start) == 9,
              s.attribute(.typeHiddenPrefix, at: start, effectiveRange: nil) != nil { start += 1 }
        return start
    }

    /// Images, dividers, code fences and table rows: drawn as a unit, never cut.
    private func isUnitLine(_ line: NSRange) -> Bool {
        guard let s = textStorage, line.length > 0, line.location < s.length else { return false }
        return s.attribute(.typeAtomic, at: line.location, effectiveRange: nil) != nil
            || s.attribute(.typeTable, at: line.location, effectiveRange: nil) != nil
    }

    /// The characters to remove so that what is drawn in `range` goes and everything else reads as before.
    func visibleDeletion(of range: NSRange) -> IndexSet {
        let ns = string as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length else { return [] }
        var del = IndexSet(integersIn: range.location..<NSMaxRange(range))
        let end = NSMaxRange(range)

        // Line prefixes.
        let first = contentLineRange(at: range.location)
        let last = contentLineRange(at: end)
        let firstText = blockPrefixEnd(of: first)
        if last.location > first.location {
            if range.location <= firstText, end == last.location || end >= NSMaxRange(last) {
                // Whole lines go, prefixes and all (the line after them is untouched).
                del.insert(integersIn: first.location..<max(first.location, range.location))
            } else {
                if range.location < firstText { del.remove(integersIn: range.location..<firstText) }
                // The last line joins the first and takes its kind: its own prefix goes.
                let lastText = blockPrefixEnd(of: last)
                if end < lastText { del.insert(integersIn: end..<lastText) }
            }
        } else if range.location < firstText {
            del.remove(integersIn: range.location..<firstText)
        }

        // Code blocks go whole or keep both fences.
        let blocks = MarkdownStyler.scanBlocks(ns)
        for block in blocks.code where NSIntersectionRange(block, NSRange(location: range.location, length: max(1, range.length))).length > 0 {
            guard !del.contains(integersIn: block.location..<NSMaxRange(block)) else { continue }
            let open = contentLineRange(at: block.location)
            keepLine(open, in: &del, length: ns.length)
            let close = contentLineRange(at: max(block.location, NSMaxRange(block) - 1))
            if close.location > open.location { keepLine(close, in: &del, length: ns.length) }
        }

        // Images, dividers and table rows go whole or stay, with the line breaks around them
        // (including the line a deleted line break would pull up).
        if let lo = del.first, let hi = del.last {
            var loc = contentLineRange(at: lo).location
            while loc <= hi + 1, loc < ns.length {
                let line = contentLineRange(at: loc)
                // Inside one table row, cells guard themselves (deleteKeepingTables); the row is only whole across lines.
                let insideRow = range.location >= line.location && NSMaxRange(range) <= NSMaxRange(line)
                    && textStorage?.attribute(.typeTable, at: line.location, effectiveRange: nil) != nil
                if isUnitLine(line), !insideRow, !del.contains(integersIn: line.location..<NSMaxRange(line)) {
                    keepLine(line, in: &del, length: ns.length)
                }
                loc = NSMaxRange(line) + 1
            }
        }

        // Inline syntax goes with its text, or stays when some of the text stays.
        if let lo = del.first, let hi = del.last {
            var loc = contentLineRange(at: lo).location
            while loc <= hi, loc <= ns.length {
                let line = contentLineRange(at: loc)
                if isFormattableLine(line) { keepSpansWhole(in: line, &del) }
                loc = NSMaxRange(line) + 1
            }
        }
        for comment in blocks.comments where NSIntersectionRange(comment, NSRange(location: range.location, length: max(1, range.length))).length > 0 {
            let text = ns.substring(with: comment)
            let close = text.hasSuffix("-->") && comment.length >= 7 ? NSRange(location: NSMaxRange(comment) - 3, length: 3) : NSRange(location: NSMaxRange(comment), length: 0)
            settle(open: NSRange(location: comment.location, length: min(4, comment.length)), close: close,
                   content: NSRange(location: comment.location + 4, length: max(0, close.location - comment.location - 4)), in: &del)
        }

        // An escape's backslash goes with its character.
        if let lo = del.first, let hi = del.last {
            for i in max(0, lo - 1)...hi where ns.character(at: i) == 92 && isEscapeBackslash(i) {
                if del.contains(i + 1) { del.insert(i) } else { del.remove(i) }
            }
        }
        // The heading or list item zoomed into keeps its prefix: the zoom shows it, as the title.
        if let zoom = outlining.zoom, zoom.location < ns.length {
            let title = contentLineRange(at: zoom.location)
            del.remove(integersIn: title.location..<max(title.location, blockPrefixEnd(of: title)))
        }
        return del
    }

    /// Takes `line` (and the line breaks on either side of it) out of `del`.
    private func keepLine(_ line: NSRange, in del: inout IndexSet, length: Int) {
        del.remove(integersIn: line.location..<NSMaxRange(line))
        if line.location > 0 { del.remove(line.location - 1) }
        if NSMaxRange(line) < length { del.remove(NSMaxRange(line)) }
    }

    /// Formatting markers and link syntax on `line`: removed when all their text is, else kept whole.
    private func keepSpansWhole(in line: NSRange, _ del: inout IndexSet) {
        let text = (string as NSString).substring(with: line)
        var spans: [(open: NSRange, close: NSRange, content: NSRange)] = InlineFormatter.spans(in: text).map { ($0.open, $0.close, $0.content) }
        let masked = MarkdownEscapes.masked(text)
        for m in MDPattern.link.matches(in: masked, range: NSRange(location: 0, length: (masked as NSString).length)) {
            let label = m.range(at: 2)
            spans.append((NSRange(location: m.range.location, length: label.location - m.range.location),
                          NSRange(location: NSMaxRange(label), length: NSMaxRange(m.range) - NSMaxRange(label)), label))
        }
        // Inner spans first, so an outer span sees what became of the markers inside it.
        for span in spans.sorted(by: { NSMaxRange($0.close) - $0.open.location < NSMaxRange($1.close) - $1.open.location }) {
            settle(open: span.open.offset(by: line.location), close: span.close.offset(by: line.location),
                   content: span.content.offset(by: line.location), in: &del)
        }
    }

    /// One span's markers: deleted with all of its content (or when it has none), else kept.
    private func settle(open: NSRange, close: NSRange, content: NSRange, in del: inout IndexSet) {
        func touches(_ r: NSRange) -> Bool { r.length > 0 && del.intersects(integersIn: r.location..<NSMaxRange(r)) }
        guard touches(open) || touches(close) || touches(content) else { return }
        let gone = content.length == 0 || del.contains(integersIn: content.location..<NSMaxRange(content))
        for marker in [open, close] where marker.length > 0 {
            if gone { del.insert(integersIn: marker.location..<NSMaxRange(marker)) } else { del.remove(integersIn: marker.location..<NSMaxRange(marker)) }
        }
    }

    /// Whether deleting `range` needs more care than removing exactly those characters.
    func needsVisibleDeletion(_ range: NSRange) -> Bool {
        visibleDeletion(of: range) != IndexSet(integersIn: range.location..<NSMaxRange(range))
    }

    /// Deletes what is drawn in `range` (see the type comment) as one edit, putting `literal`
    /// (already escaped) where it was; false when nothing could go.
    @discardableResult
    func deleteVisible(_ range: NSRange, inserting literal: String = "") -> Bool {
        let del = visibleDeletion(of: range)
        guard let lo = del.first, let hi = del.last else { return false }
        let ns = string as NSString
        var kept = ""
        for run in IndexSet(integersIn: lo...hi).subtracting(del).rangeView {
            kept += ns.substring(with: NSRange(location: run.lowerBound, length: run.count))
        }
        let ghost = range.length == 1 && literal.isEmpty ? captureGhost(of: range) : nil
        replace(NSRange(location: lo, length: hi - lo + 1), with: literal + kept, caret: lo + (literal as NSString).length)
        if !kept.isEmpty { repairSpans(near: lo) }
        if let ghost { caretOverlay.fadeOutGhost(ghost.image, frame: ghost.frame) }
        return true
    }

    // MARK: Word and line deletion

    /// The bounds a word or line deletion at `location` stays within: the line's text after
    /// its prefix, or the table cell's text.
    func deletionBounds(at location: Int) -> (lower: Int, upper: Int) {
        if let cell = tableCell(at: location) {
            let content = cell.cells[cell.index].content
            return (content.location, NSMaxRange(content))
        }
        let line = contentLineRange(at: location)
        return (min(blockPrefixEnd(of: line), NSMaxRange(line)), NSMaxRange(line))
    }

    override func deleteWordBackward(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        guard sel.length == 0, let start = visibleWordBoundary(from: sel.location, forward: false), start < sel.location else {
            return deleteBackward(sender)
        }
        deleteVisible(NSRange(location: start, length: sel.location - start))
    }

    override func deleteWordForward(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        guard sel.length == 0, let end = visibleWordBoundary(from: sel.location, forward: true), end > sel.location else {
            return deleteForward(sender)
        }
        deleteVisible(NSRange(location: sel.location, length: end - sel.location))
    }

    override func deleteToBeginningOfLine(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        guard sel.length == 0 else { return deleteBackward(sender) }
        let start = max(visualLineStart(at: sel.location), deletionBounds(at: sel.location).lower)
        guard start < sel.location else { return deleteBackward(sender) }
        deleteVisible(NSRange(location: start, length: sel.location - start))
    }

    override func deleteToBeginningOfParagraph(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        let start = deletionBounds(at: sel.location).lower
        guard sel.length == 0, start < sel.location else { return deleteBackward(sender) }
        deleteVisible(NSRange(location: start, length: sel.location - start))
    }

    override func deleteToEndOfLine(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        guard sel.length == 0 else { return deleteForward(sender) }
        let end = min(visualLineEnd(at: sel.location), deletionBounds(at: sel.location).upper)
        guard end > sel.location else { return deleteForward(sender) }
        deleteVisible(NSRange(location: sel.location, length: end - sel.location))
    }

    override func deleteToEndOfParagraph(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        let end = deletionBounds(at: sel.location).upper
        guard sel.length == 0, end > sel.location else { return deleteForward(sender) }
        deleteVisible(NSRange(location: sel.location, length: end - sel.location))
    }

    /// The first character of the visual (soft-wrapped) line the caret is on.
    private func visualLineStart(at location: Int) -> Int {
        guard let lm = layoutManager else { return location }
        let line = contentLineRange(at: location)
        guard line.length > 0 else { return line.location }
        let probe = location < NSMaxRange(line) ? location : location - 1
        var glyphs = NSRange()
        lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: probe), effectiveRange: &glyphs)
        return max(line.location, lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location)
    }

    /// The end of the visual (soft-wrapped) line the caret is on (before its line break or wrap).
    private func visualLineEnd(at location: Int) -> Int {
        guard let lm = layoutManager else { return location }
        let line = contentLineRange(at: location)
        guard location < NSMaxRange(line) else { return NSMaxRange(line) }
        var glyphs = NSRange()
        lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: location), effectiveRange: &glyphs)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return min(NSMaxRange(line), NSMaxRange(chars))
    }
}

extension NSRange {
    func offset(by delta: Int) -> NSRange { NSRange(location: location + delta, length: length) }
}

// MARK: Return beside headings and links

extension TypeTextView {
    /// Return at the start of a heading's text opens a plain line above it; the heading stays a heading.
    func newlineBeforeHeading() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let line = contentLineRange(at: sel.location)
        let text = ns.substring(with: line)
        guard sel.location < NSMaxRange(line), sel.location == blockPrefixEnd(of: line), sel.location > line.location,
              MDPattern.heading.firstMatch(in: text, range: NSRange(location: 0, length: line.length)) != nil else { return false }
        replace(NSRange(location: line.location, length: 0), with: "\n", caret: nil)
        placeCaretExactly(sel.location + 1)
        return true
    }

    /// Return inside a link's label never exposes its syntax: at the label's edges the line
    /// breaks outside the link; in the middle, both halves stay links to the same address.
    func newlineInLinkLabel() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, !isInsideCode(at: sel.location) else { return false }
        let ns = string as NSString
        let line = contentLineRange(at: sel.location)
        guard isFormattableLine(line) else { return false }
        let text = ns.substring(with: line)
        let masked = MarkdownEscapes.masked(text)
        let local = sel.location - line.location
        for m in MDPattern.link.matches(in: masked, range: NSRange(location: 0, length: (masked as NSString).length)) {
            let label = m.range(at: 2)
            guard m.range(at: 1).length == 0, local >= label.location, local <= NSMaxRange(label) else { continue }
            let link = m.range.offset(by: line.location)
            if local == label.location {
                replace(NSRange(location: link.location, length: 0), with: "\n", caret: nil)
                placeCaretExactly(sel.location + 1)
            } else if local == NSMaxRange(label) {
                replace(NSRange(location: NSMaxRange(link), length: 0), with: "\n", caret: NSMaxRange(link) + 1)
            } else {
                let tail = (text as NSString).substring(with: NSRange(location: NSMaxRange(label), length: NSMaxRange(m.range) - NSMaxRange(label)))
                let split = tail + "\n["
                replace(NSRange(location: sel.location, length: 0), with: split, caret: nil)
                placeCaretExactly(sel.location + (split as NSString).length)
            }
            return true
        }
        return false
    }
}

// MARK: Fences typed inside code

extension TypeTextView {
    private static let fenceLine = try! NSRegularExpression(pattern: #"^ {0,3}(`{3,}|~{3,})[ \t]*$"#)

    /// Typing a line of backticks (or tildes) inside a fenced block would close it early and turn
    /// the rest of the page into code. The block's own fences grow longer first, so the typed
    /// line stays code. True when the fences changed (the caret moved with the text).
    func lengthenFencesBeforeTyping(_ typed: String) -> Bool {
        guard typed.contains("`") || typed.contains("~") else { return false }
        let sel = selectedRange()
        let ns = string as NSString
        guard let s = textStorage, sel.location < s.length || sel.location > 0,
              let block = MarkdownStyler.scanBlocks(ns).code.first(where: { NSLocationInRange(sel.location, $0) || NSMaxRange($0) == sel.location }) else { return false }
        let open = contentLineRange(at: block.location)
        let close = contentLineRange(at: max(block.location, NSMaxRange(block) - 1))
        let line = contentLineRange(at: sel.location)
        guard line.location != open.location, line.location != close.location || close.location == open.location else { return false }
        func run(_ r: NSRange) -> NSRange? {
            let text = ns.substring(with: r)
            guard let m = Self.fenceLine.firstMatch(in: text, range: NSRange(location: 0, length: r.length))
                ?? (r == open ? try! NSRegularExpression(pattern: #"^ {0,3}(`{3,}|~{3,})"#).firstMatch(in: text, range: NSRange(location: 0, length: r.length)) : nil)
            else { return nil }
            return m.range(at: 1).offset(by: r.location)
        }
        guard let opener = run(open) else { return false }
        let fenceChar = ns.substring(with: NSRange(location: opener.location, length: 1))
        let local = NSRange(location: sel.location - line.location, length: sel.length)
        let typedLine = (ns.substring(with: line) as NSString).replacingCharacters(in: local, with: typed)
        guard let m = Self.fenceLine.firstMatch(in: typedLine, range: NSRange(location: 0, length: (typedLine as NSString).length)) else { return false }
        let typedRun = (typedLine as NSString).substring(with: m.range(at: 1))
        guard typedRun.hasPrefix(fenceChar), typedRun.count >= opener.length else { return false }
        let longer = String(repeating: fenceChar, count: typedRun.count + 1)
        if close.location != open.location, let closer = run(close), ns.substring(with: closer).hasPrefix(fenceChar) {
            replace(closer, with: longer, caret: nil)
        }
        replace(opener, with: longer, caret: nil)
        placeCaretExactly(sel.location + (longer as NSString).length - opener.length)
        return true
    }
}
