import AppKit

/// Collapsed lines: text that stays in the document (saving, undo, Find, export and word counts
/// all see it) but takes no room on screen. Two sources feed it:
///
/// - `collapsedSpans`, view state owned by the page: folded sections, the page outside a zoomed section.
/// - `.typeCollapsed`, set by the styler on the lines of a block that a view of its own draws
///   (after the block's first line, which keeps the room the view needs).
///
/// A collapsed line's glyphs are hidden and its line fragment has no height, so the text after it
/// moves up. The caret never rests inside one, and nothing is drawn for it.
extension TypeTextView {
    /// Whether the character at `i` is on a collapsed line.
    func isCollapsed(_ i: Int) -> Bool {
        guard let s = textStorage, i >= 0, i < s.length else { return false }
        return collapsedSpan(containing: i) != nil || s.attribute(.typeCollapsed, at: i, effectiveRange: nil) != nil
    }

    /// The collapsed span (view state) holding `i`, if any.
    func collapsedSpan(containing i: Int) -> NSRange? {
        var lo = 0, hi = collapsedSpans.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let span = collapsedSpans[mid]
            if i < span.location { hi = mid - 1 } else if i >= NSMaxRange(span) { lo = mid + 1 } else { return span }
        }
        return nil
    }

    /// The whole run of collapsed text around `i` (spans and styler runs together), if `i` is collapsed.
    func collapsedRun(containing i: Int) -> NSRange? {
        guard let s = textStorage, isCollapsed(i) else { return nil }
        var start = i, end = i + 1
        for _ in 0..<64 {
            let before = start, after = end
            if let span = collapsedSpan(containing: start) { start = min(start, span.location) }
            if let span = collapsedSpan(containing: end - 1) { end = max(end, NSMaxRange(span)) }
            var run = NSRange()
            if s.attribute(.typeCollapsed, at: start, longestEffectiveRange: &run, in: NSRange(location: 0, length: s.length)) != nil {
                start = min(start, run.location)
            }
            if s.attribute(.typeCollapsed, at: end - 1, longestEffectiveRange: &run, in: NSRange(location: 0, length: s.length)) != nil {
                end = max(end, NSMaxRange(run))
            }
            if start > 0, isCollapsed(start - 1) { start -= 1 }
            if end < s.length, isCollapsed(end) { end += 1 }
            if start == before && end == after { break }
        }
        return NSRange(location: start, length: end - start)
    }

    /// Replaces the view-state spans. Each is widened to whole lines; overlapping ones merge.
    /// Only the lines whose state changed are laid out again.
    func setCollapsedSpans(_ spans: [NSRange]) {
        let normalized = Self.normalizedSpans(spans, in: string as NSString)
        guard normalized != collapsedSpans else { return }
        let old = collapsedSpans
        collapsedSpans = normalized
        startTrackingCollapsedSpans()
        invalidateCollapse(old + normalized)
    }

    /// Lays out `ranges` again after their collapsed state changed.
    func invalidateCollapse(_ ranges: [NSRange]) {
        guard let lm = layoutManager, let s = textStorage else { return }
        let length = s.length
        for r in ranges {
            let clamped = NSIntersectionRange(r, NSRange(location: 0, length: length))
            guard clamped.length > 0 else { continue }
            lm.invalidateGlyphs(forCharacterRange: clamped, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: clamped, actualCharacterRange: nil)
            refreshSpellingMarks(in: clamped, recheckShown: true)
        }
        if let container = textContainer { lm.ensureLayout(for: container) }
        scheduleImageLayout(textChanged: false)
        scheduleCaretUpdate(animated: false)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Sorted whole-line ranges, merged where they touch, clamped to the text.
    static func normalizedSpans(_ spans: [NSRange], in ns: NSString) -> [NSRange] {
        let length = ns.length
        let lines = spans.compactMap { span -> NSRange? in
            guard span.length > 0, span.location < length else { return nil }
            let clamped = NSRange(location: span.location, length: min(span.length, length - span.location))
            return ns.lineRange(for: clamped)
        }.sorted { $0.location < $1.location }
        var merged: [NSRange] = []
        for r in lines {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, r)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Moves a caret position off collapsed lines: past them when moving forward, to the end of
    /// the line above them when moving back (or past them when nothing is above).
    func snapOutOfCollapsedLines(_ location: Int, forward: Bool) -> Int {
        let length = (string as NSString).length
        guard location < length || location > 0, let run = collapsedRun(containing: min(location, length - 1)) else { return location }
        // The end of a run is the start of the next shown line, which is fine; so is a caret
        // after the last character when that character is a shown newline.
        if location == NSMaxRange(run) { return location }
        if location < run.location { return location }
        let after = NSMaxRange(run)
        let canGoForward = after < length || (after == length && length > 0 && (string as NSString).character(at: length - 1) == 10 && !isCollapsed(length - 1))
        if forward && canGoForward { return after }
        if run.location > 0 { return run.location - 1 }
        return after
    }

    // MARK: Spelling marks

    /// A misspelled word on a collapsed line takes no room, but its mark would still be drawn, as a
    /// stray dot. AppKit sets every mark through here, so collapsed text is never marked.
    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        guard value != 0, let s = textStorage, NSMaxRange(charRange) <= s.length else {
            return super.setSpellingState(value, range: charRange)
        }
        for part in shownParts(of: charRange) { super.setSpellingState(value, range: part) }
    }

    /// Takes the spelling marks off the collapsed text in `range`; with `recheckShown`, checks the
    /// spelling of the text in it that shows again (it lost its marks while it was collapsed).
    func refreshSpellingMarks(in range: NSRange, recheckShown: Bool) {
        guard let lm = layoutManager, let s = textStorage else { return }
        let r = NSIntersectionRange(range, NSRange(location: 0, length: s.length))
        guard r.length > 0 else { return }
        let shown = shownParts(of: r)
        var cursor = r.location
        for part in shown + [NSRange(location: NSMaxRange(r), length: 0)] {
            if part.location > cursor {
                lm.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: cursor, length: part.location - cursor))
            }
            cursor = NSMaxRange(part)
        }
        guard recheckShown, isContinuousSpellCheckingEnabled else { return }
        // Spelling only: this marks words and never changes the text.
        for part in shown { checkText(in: part, types: NSTextCheckingResult.CheckingType.spelling.rawValue, options: [:]) }
    }

    /// The parts of `range` on lines that show (lines collapse whole).
    func shownParts(of range: NSRange) -> [NSRange] {
        let ns = string as NSString
        let end = min(NSMaxRange(range), ns.length)
        var parts: [NSRange] = []
        var i = range.location
        while i < end {
            let line = ns.lineRange(for: NSRange(location: i, length: 0))
            let piece = NSIntersectionRange(line, NSRange(location: i, length: end - i))
            if !isCollapsed(line.location), piece.length > 0 {
                if let last = parts.last, NSMaxRange(last) == piece.location {
                    parts[parts.count - 1].length += piece.length
                } else {
                    parts.append(piece)
                }
            }
            i = max(NSMaxRange(line), i + 1)
        }
        return parts
    }

    /// Keeps the view-state spans in step with edits: spans after an edit move with it, and a
    /// span the edit touches is dropped (its text shows again; the page may collapse it anew).
    private func startTrackingCollapsedSpans() {
        guard collapseObserver == nil, let storage = textStorage else { return }
        collapseObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                  object: storage, queue: nil) { [weak self] note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let edited = storage.editedRange, delta = storage.changeInLength
            MainActor.assumeIsolated { self?.shiftCollapsedSpans(edited: edited, delta: delta) }
        }
    }

    /// `edited` is in the new text; it covered `edited.length - delta` characters before the edit.
    func shiftCollapsedSpans(edited: NSRange, delta: Int) {
        guard !collapsedSpans.isEmpty else { return }
        let oldEnd = NSMaxRange(edited) - delta
        var kept: [NSRange] = []
        var dropped: [NSRange] = []
        for span in collapsedSpans {
            if NSMaxRange(span) <= edited.location {
                kept.append(span)
            } else if span.location >= oldEnd, !(edited.location == span.location && edited.length > 0) {
                kept.append(NSRange(location: span.location + delta, length: span.length))
            } else {
                dropped.append(span)
            }
        }
        guard !dropped.isEmpty || delta != 0 else { return }
        collapsedSpans = kept
        if !dropped.isEmpty {
            // Lay the revealed lines out again once the edit has been processed.
            let length = (string as NSString).length
            let revealed = dropped.map { NSRange(location: min($0.location, length), length: max(0, min($0.length + max(delta, 0), length - min($0.location, length)))) }
            DispatchQueue.main.async { [weak self] in self?.invalidateCollapse(revealed) }
        }
    }
}
