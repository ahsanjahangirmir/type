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

    /// The whole run of collapsed text around `i` (spans and styler runs together), if `i` is collapsed,
    /// as far as `limit` reaches (all of the text by default). Only a styler run is looked up beyond the
    /// character it starts at, so a page with nothing collapsed by the styler costs no scan of its runs.
    func collapsedRun(containing i: Int, within limit: NSRange? = nil) -> NSRange? {
        guard let s = textStorage, isCollapsed(i) else { return nil }
        let bounds = limit.map { NSIntersectionRange($0, NSRange(location: 0, length: s.length)) } ?? NSRange(location: 0, length: s.length)
        guard NSLocationInRange(i, bounds) else { return nil }
        /// The styler's run of collapsed text holding `j`, if it is in one.
        func stylerRun(at j: Int) -> NSRange? {
            guard s.attribute(.typeCollapsed, at: j, effectiveRange: nil) != nil else { return nil }
            var run = NSRange()
            return s.attribute(.typeCollapsed, at: j, longestEffectiveRange: &run, in: bounds) != nil ? run : nil
        }
        var start = i, end = i + 1
        for _ in 0..<64 {
            let before = start, after = end
            if let span = collapsedSpan(containing: start) { start = max(bounds.location, min(start, span.location)) }
            if let span = collapsedSpan(containing: end - 1) { end = min(NSMaxRange(bounds), max(end, NSMaxRange(span))) }
            if let run = stylerRun(at: start) { start = min(start, run.location) }
            if let run = stylerRun(at: end - 1) { end = max(end, NSMaxRange(run)) }
            if start > bounds.location, isCollapsed(start - 1) { start -= 1 }
            if end < NSMaxRange(bounds), isCollapsed(end) { end += 1 }
            if start == before && end == after { break }
        }
        return NSRange(location: start, length: end - start)
    }

    /// The parts of `chars` that aren't on collapsed lines, in order. Each lookup keeps to `chars`.
    func uncollapsedRanges(in chars: NSRange) -> [NSRange] {
        guard let s = textStorage else { return [chars] }
        var parts: [NSRange] = [], i = chars.location
        let end = min(NSMaxRange(chars), s.length)
        let drawn = NSRange(location: i, length: max(0, end - i))
        while i < end {
            if let run = collapsedRun(containing: i, within: drawn) { i = NSMaxRange(run); continue }
            var next = min(end, firstCollapsedSpan(after: i)?.location ?? end)
            var plain = NSRange()
            if s.attribute(.typeCollapsed, at: i, longestEffectiveRange: &plain, in: NSRange(location: i, length: next - i)) == nil {
                next = NSMaxRange(plain)
            }
            parts.append(NSRange(location: i, length: next - i))
            i = next
        }
        return parts
    }

    /// The first collapsed span (view state) that starts after `i`.
    func firstCollapsedSpan(after i: Int) -> NSRange? {
        var lo = 0, hi = collapsedSpans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if collapsedSpans[mid].location > i { hi = mid } else { lo = mid + 1 }
        }
        return lo < collapsedSpans.count ? collapsedSpans[lo] : nil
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
        // The end of a run is the start of the next shown line, which is fine. At the end of the
        // page it usually isn't: there the caret would sit after the hidden text, and typing would
        // add to it (a folded last section). The empty line under a drawn block is its own line.
        if location == NSMaxRange(run) && (location < length || emptyLineFollowsDrawnBlock(run) || emptyLineFollowsFold(run)) { return location }
        if location < run.location { return location }
        let after = NSMaxRange(run)
        let canGoForward = after < length || (after == length && (emptyLineFollowsDrawnBlock(run) || emptyLineFollowsFold(run)))
        if forward && canGoForward { return after }
        if run.location > 0 { return run.location - 1 }
        return after
    }

    /// Whether a caret at `location` would rest on a collapsed line (or after collapsed text that
    /// ends the page), where typing would change text that doesn't show.
    func caretRestsOnCollapsedLine(_ location: Int) -> Bool {
        let length = (string as NSString).length
        guard length > 0, location <= length, let run = collapsedRun(containing: min(location, length - 1)) else { return false }
        if location == length && (emptyLineFollowsDrawnBlock(run) || emptyLineFollowsFold(run)) { return false }
        return location >= run.location && (location < NSMaxRange(run) || location == length)
    }

    /// Whether folded lines end the page with a newline, so the page's empty last line sits under
    /// the folded line and the caret can rest there: a fold keeps to the lines it hid, so what's
    /// typed there shows. Outside a zoom it can't (that line is the zoomed-away page's).
    func emptyLineFollowsFold(_ run: NSRange) -> Bool {
        let ns = string as NSString
        let length = ns.length
        guard NSMaxRange(run) == length, length > 0, ns.character(at: length - 1) == 10,
              collapsedSpan(containing: length - 1) != nil else { return false }
        if let zoom = outlining.zoom, NSMaxRange(zoom) < length { return false }
        return outlining.hidden.values.contains { NSLocationInRange(length - 1, $0) }
    }

    /// Whether collapsed text that ends the page is a drawn block (a diagram's or board's source)
    /// whose last line ends in a newline, so the page's empty last line sits under it and the caret
    /// can rest there: what's typed there isn't part of the block. Under a fold or outside a zoom
    /// it would be, so there it can't.
    func emptyLineFollowsDrawnBlock(_ run: NSRange) -> Bool {
        let ns = string as NSString
        let length = ns.length
        return NSMaxRange(run) == length && length > 0 && ns.character(at: length - 1) == 10
            && collapsedSpan(containing: length - 1) == nil
    }

    // MARK: Edits keep collapsed text whole

    /// Whether deleting or typing over `range` (by a key, paste, cut, Delete, a drop or an input
    /// method) leaves every hidden range whole: a fold's lines, the page outside the zoom, a drawn
    /// block's source. It may remove one whole (a selection over a folded section), but not change
    /// part of one or join its first line onto a shown line (a Delete at the end of a folded heading).
    /// When it would, the fold opens instead, so the next press acts on text that shows; outside the
    /// zoom, or in a drawn block's source, it beeps. (Typing into one can't happen: the caret never
    /// rests there.)
    func userEditKeepsCollapsedTextWhole(_ range: NSRange, replacement: String?) -> Bool {
        guard range.length > 0, userEditDepth > 0 || hiddenTextGuardDepth > 0,
              undoManager?.isUndoing != true, undoManager?.isRedoing != true else { return true }
        let ns = string as NSString
        let length = ns.length
        let end = NSMaxRange(range)
        guard end <= length else { return true }
        var positions = [range.location, end - 1]
        // Taking away the newline just before hidden lines joins their first line onto a shown one,
        // unless whole lines go (from a line's start) and nothing takes their place.
        let wholeLines = (replacement ?? "").isEmpty && (range.location == 0 || ns.character(at: range.location - 1) == 10)
        if end < length, ns.character(at: end - 1) == 10, !wholeLines { positions.append(end) }
        var cut: [NSRange] = []
        for i in positions {
            for hidden in hiddenRanges(containing: i) where !(range.location <= hidden.location && NSMaxRange(hidden) <= end) {
                cut.append(hidden)
            }
        }
        guard !cut.isEmpty else { return true }
        let folds = outlining.hidden.filter { _, hidden in cut.contains { NSIntersectionRange($0, hidden).length > 0 } }.map(\.key)
        if folds.isEmpty {
            NSSound.beep()
        } else {
            // After this command: opening a fold re-lays the page out.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                setFolds(outlining.folds.subtracting(folds), focus: folds.min(), animated: true)
            }
        }
        return false
    }

    /// The hidden ranges holding `i`, each whole on its own: a fold's lines, the page before or after
    /// the zoom, a drawn block's source.
    private func hiddenRanges(containing i: Int) -> [NSRange] {
        guard let s = textStorage, i >= 0, i < s.length else { return [] }
        var out: [NSRange] = []
        let o = outlining
        if o.folds.isEmpty && o.zoom == nil {
            if let span = collapsedSpan(containing: i) { out.append(span) }
        } else {
            out += o.hidden.values.filter { NSLocationInRange(i, $0) }
            if let zoom = o.zoom, NSMaxRange(zoom) <= s.length {
                let before = NSRange(location: 0, length: zoom.location)
                let after = NSRange(location: NSMaxRange(zoom), length: s.length - NSMaxRange(zoom))
                out += [before, after].filter { NSLocationInRange(i, $0) }
            }
        }
        var run = NSRange()
        if s.attribute(.typeCollapsed, at: i, longestEffectiveRange: &run, in: NSRange(location: 0, length: s.length)) != nil {
            out.append(run)
        }
        return out
    }

    /// Backspace on an empty line just below hidden lines (the blank line under a folded section):
    /// the empty line goes, rather than the hidden lines' last newline. The text comes out the same,
    /// and nothing hidden changes.
    func backspaceOnBlankLineBelowHiddenLines(at location: Int) -> Bool {
        let ns = string as NSString
        guard location > 0, location < ns.length, ns.character(at: location) == 10, ns.character(at: location - 1) == 10,
              isCollapsed(location - 1), !isCollapsed(location) else { return false }
        replace(NSRange(location: location, length: 1), with: "", caret: snapOutOfCollapsedLines(location - 1, forward: false))
        return true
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
