import AppKit

/// Folds through edits: how a fold follows the text (and comes back on undo), Return and Tab on a
/// folded line, and selections that meet the lines a fold hides. Showing and hiding the folds is
/// TypeTextView+Outline; the caret's rules around hidden lines are TypeTextView+Collapse.
extension TypeTextView {

    // MARK: Following edits

    /// What a fold hides once the text is worked out again: the lines it hid before (`kept`), never
    /// more than the heading's section or the item's children now (`structural`). Lines written
    /// below a folded block join it in the text but stay in sight until it is folded again.
    static func foldExtent(_ structural: NSRange, keeping kept: NSRange?, in text: NSString) -> NSRange {
        guard let kept, kept.location == structural.location, kept.length > 0, NSMaxRange(kept) <= text.length else { return structural }
        // Whole lines: a newline added after the last hidden line (Return on a folded last line) is its own.
        let end = NSMaxRange(text.lineRange(for: NSRange(location: NSMaxRange(kept) - 1, length: 0)))
        return NSRange(location: structural.location, length: min(NSMaxRange(structural), end) - structural.location)
    }

    /// The folds after `range` (in the text before the edit) is replaced with `replacement`.
    ///
    /// A fold stays with the line just above the lines it hides, wherever that line now starts (the
    /// line's start rewritten, an empty line put above it, a list item split by Return). It is
    /// dropped when the edit takes away that line's newline or changes the hidden lines (but for a
    /// number renumbered within one of them, with `keepingLineEdits`). Whether the line still folds
    /// is up to the block map, when the outline is worked out again. `text` holds at least the text
    /// before `range.location`, which the edit leaves as it was.
    static func foldsFollowing(_ range: NSRange, replacement: NSString, folds: Set<Int>, hidden: [Int: NSRange],
                               text: NSString, oldLength: Int, removed: NSString?, keepingLineEdits: Bool = false)
        -> (folds: Set<Int>, hidden: [Int: NSRange], dropped: Set<Int>) {
        let s = range.location, e = NSMaxRange(range)
        let delta = replacement.length - range.length
        let lastNewline = replacement.range(of: "\n", options: .backwards)
        let addsNewline = lastNewline.location != NSNotFound
        func lineStart(_ i: Int) -> Int {
            var j = min(i, text.length)
            while j > 0, text.character(at: j - 1) != 10 { j -= 1 }
            return j
        }
        var kept = Set<Int>(), keptHidden: [Int: NSRange] = [:], dropped = Set<Int>()
        for anchor in folds {
            var newHidden: NSRange?
            if let h = hidden[anchor] {
                let lineEnd = h.location - 1   // the folded line's newline
                if e <= lineEnd || (range.length == 0 && s == lineEnd) {
                    newHidden = NSRange(location: h.location + delta, length: h.length)
                } else if s >= NSMaxRange(h) {
                    newHidden = h
                } else if keepingLineEdits, s >= h.location, e <= NSMaxRange(h), !addsNewline, !(removed?.contains("\n") ?? true) {
                    // Within one hidden line: the fold keeps it.
                    newHidden = NSRange(location: h.location, length: h.length + delta)
                } else if s == NSMaxRange(h) - 1, e == oldLength, !addsNewline, removed?.hasPrefix("\n") == true {
                    // The page's end taken back to the last hidden line's end (Return after a folded
                    // last line, undone): the fold keeps its lines, without the newline.
                    newHidden = NSRange(location: h.location, length: h.length - 1 + replacement.length)
                } else {
                    dropped.insert(anchor)
                    continue
                }
            }
            let moved: Int
            if e <= anchor - 1 || (range.length == 0 && s == anchor - 1 && anchor > 0) {
                moved = anchor + delta
            } else if let h = hidden[anchor], s >= h.location {
                moved = anchor
            } else if hidden[anchor] == nil, s >= anchor {
                moved = anchor
            } else {
                moved = addsNewline ? s + NSMaxRange(lastNewline) : lineStart(s)
            }
            guard !kept.contains(moved) else { dropped.insert(anchor); continue }
            kept.insert(moved)
            if let newHidden { keptHidden[moved] = newHidden }
        }
        return (kept, keptHidden, dropped)
    }

    // MARK: Undo

    /// Before an edit (from `shouldChangeText`): notes what it takes away, so the folds can follow
    /// it, and makes sure undoing it brings back any fold it drops.
    func foldsWillChange(in ranges: [NSRange], replacements: [String]?) {
        let o = outlining
        guard !o.folds.isEmpty, o.suspended == 0, let first = ranges.first else { o.pendingEdit = nil; return }
        let ns = string as NSString
        let union = ranges.dropFirst().reduce(first) { NSUnionRange($0, $1) }
        guard NSMaxRange(union) <= ns.length else { o.pendingEdit = nil; return }
        let removed = ns.substring(with: union) as NSString
        // AppKit asks about one range through the many-range method as well: once is enough.
        if let pending = o.pendingEdit, pending.range == union, pending.removed == removed { return }
        o.pendingEdit = (union, removed)
        guard let replacements, replacements.count == ranges.count else { return }
        // The union's text after the edit.
        var after = removed as String
        for (range, text) in zip(ranges, replacements).sorted(by: { $0.0.location > $1.0.location }) {
            after = (after as NSString).replacingCharacters(in: NSRange(location: range.location - union.location, length: range.length), with: text)
        }
        registerFoldRestore(forEditing: union, replacement: after)
    }

    /// Before an edit that drops folds (see `foldsFollowing`, or a line that no longer folds once
    /// it's made): undoing it puts them back as they were, the lines they hid and all. Registered
    /// before the text's own undo, so it runs after the text is back; redoing the edit drops them again.
    func registerFoldRestore(forEditing range: NSRange, replacement: String?) {
        let o = outlining
        guard !o.folds.isEmpty, o.suspended == 0, isEditable, let replacement, let um = undoManager, um.isUndoRegistrationEnabled else { return }
        let ns = string as NSString
        guard NSMaxRange(range) <= ns.length else { return }
        let new = replacement as NSString
        let removed = ns.substring(with: range) as NSString
        let followed = Self.foldsFollowing(range, replacement: new, folds: o.folds, hidden: o.hidden, text: ns,
                                           oldLength: ns.length, removed: removed, keepingLineEdits: o.keepsHiddenLineEdits > 0)
        var drops = !followed.dropped.isEmpty
        if !drops, editMayChangeWhatFolds(range, removed: removed, replacement: new, in: ns) {
            // A line that no longer folds, or folds less (a heading made a level deeper).
            let after = ns.replacingCharacters(in: range, with: replacement) as NSString
            let map = BlockMap(after)
            drops = followed.folds.contains { anchor in
                guard let r = map.foldRange(at: anchor) else { return true }
                guard let h = followed.hidden[anchor] else { return false }
                return Self.foldExtent(r, keeping: h, in: after) != h
            }
        }
        guard drops else { return }
        let saved = (folds: o.folds, hidden: o.hidden, length: ns.length)
        // Its own undo step with the text's (typing just before it would otherwise take the text along).
        breakUndoCoalescing()
        um.registerUndo(withTarget: self) { [weak um] tv in
            guard tv.undoManager === um, (tv.string as NSString).length == saved.length else { return }
            tv.restoreFolds(saved.folds, hidden: saved.hidden)
        }
    }

    /// Whether an edit could change which lines fold: one at the start of a folded line (its
    /// marker or indent), or one that adds or takes away a line break or a code fence's, comment's
    /// or list's marks (which can turn a heading into code, or an item into a paragraph).
    private func editMayChangeWhatFolds(_ range: NSRange, removed: NSString, replacement: NSString, in ns: NSString) -> Bool {
        let marks = CharacterSet(charactersIn: "\n`~<>-")
        if removed.rangeOfCharacter(from: marks).location != NSNotFound || replacement.rangeOfCharacter(from: marks).location != NSNotFound { return true }
        let s = range.location, e = NSMaxRange(range)
        for anchor in outlining.folds where anchor < ns.length && e >= anchor - 1 {
            let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
            if s <= anchor + Self.markerLength(ns.substring(with: line) as NSString) { return true }
        }
        return false
    }

    /// The indent and marker a heading or list line starts with (`## `, `  - `, `1. `), or the
    /// whole line when it's only marks so far.
    static func markerLength(_ line: NSString) -> Int {
        var i = 0
        while i < line.length, line.character(at: i) == 32 || line.character(at: i) == 9 { i += 1 }
        while i < line.length, line.character(at: i) != 32, line.character(at: i) != 9, line.character(at: i) != 10 { i += 1 }
        while i < line.length, line.character(at: i) == 32 || line.character(at: i) == 9 { i += 1 }
        return i
    }

    /// Puts back folds an edit dropped or narrowed, once undo has put the text back.
    func restoreFolds(_ folds: Set<Int>, hidden: [Int: NSRange]) {
        let ns = string as NSString
        let back = folds.filter { $0 < ns.length && (!outlining.folds.contains($0) || outlining.hidden[$0] != hidden[$0]) }
        guard !back.isEmpty else { return }
        outlining.folds.formUnion(back)
        for anchor in back {
            if let h = hidden[anchor], NSMaxRange(h) <= ns.length { outlining.hidden[anchor] = h }
        }
        startOutlineTracking()
        refreshOutline()
        keepSelectionOutOfFolds()
        hideFoldChevronIfStale()
    }

    // MARK: Return and Tab

    /// Return at the end of a folded line starts the next line after the lines it hides (the next
    /// item, for a list item), so the fold stays and nothing new goes in under it. A selection on
    /// the folded line that runs to its end goes first.
    func newlineAfterFold() -> Bool {
        let sel = selectedRange()
        guard !outlining.hidden.isEmpty, !hasMarkedText(),
              let (anchor, h) = outlining.hidden.first(where: { NSMaxRange(sel) == $0.value.location - 1 && sel.location >= $0.key }),
              !isCollapsed(anchor) else { return false }
        var ns = string as NSString
        let line = ns.substring(with: NSRange(location: anchor, length: h.location - 1 - anchor)) as NSString
        var prefix = ""
        if blockMap.itemIndex(at: anchor) != nil, let m = MDPattern.list.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) {
            var marker = line.substring(with: m.range(at: 2))
            if let n = Int(marker.dropLast()) { marker = "\(n + 1)\(marker.last!)" }
            prefix = line.substring(with: m.range(at: 1)) + marker + " " + (m.range(at: 3).location != NSNotFound ? "[ ] " : "")
        }
        // Undo puts the caret back on the folded line (the edit itself is past the hidden lines).
        undoManager?.registerUndo(withTarget: self) { tv in
            if NSMaxRange(sel) <= (tv.string as NSString).length { tv.setSelectedRange(sel) }
        }
        if sel.length > 0 {
            replace(sel, with: "", caret: sel.location)
            ns = string as NSString
        }
        guard let fold = outlining.hidden.first(where: { $0.value.location - 1 == sel.location }) else { return true }
        let at = NSMaxRange(fold.value)
        let length = (prefix as NSString).length
        if at == ns.length, at > 0, ns.character(at: at - 1) != 10 {
            replace(NSRange(location: at, length: 0), with: "\n" + prefix, caret: at + 1 + length)
        } else {
            replace(NSRange(location: at, length: 0), with: prefix + "\n", caret: at + length)
        }
        let start = selectedRange().location - length
        if prefix.first(where: { !$0.isWhitespace })?.isNumber == true {
            outlining.keepsHiddenLineEdits += 1
            renumberListLevels(around: start, moved: NSRange(location: start, length: 0))
            outlining.keepsHiddenLineEdits -= 1
        }
        refreshOutline()
        return true
    }

    /// Tab / Shift-Tab on list items where a fold is involved: each item takes the lines it hides or
    /// has under it along (as `indentListItem` does) and every fold stays folded, as one undo step.
    /// False when no selected item is folded or has a folded item under it.
    func indentFoldedItems(outdent: Bool) -> Bool {
        let ns = string as NSString
        let sel = selectedRange()
        let selected = ns.lineRange(for: sel)
        let outline = blockMap
        /// Where the lines an item on the line at `start` takes along end, if it has any.
        func carried(_ start: Int) -> Int? {
            let own = outline.itemIndex(at: start).flatMap { outline.items[$0].children.length > 0 ? NSMaxRange(outline.items[$0].range) : nil }
            let hidden = outlining.hidden[start].map(NSMaxRange)
            return [own, hidden].compactMap { $0 }.max()
        }
        var reach = NSMaxRange(selected)
        var probe = selected.location
        while probe < reach {
            let line = ns.lineRange(for: NSRange(location: probe, length: 0))
            if let end = carried(line.location) { reach = max(reach, end) }
            probe = NSMaxRange(line)
        }
        let folded = outlining.hidden.filter { $0.key >= selected.location && $0.key < reach && !isCollapsed($0.key) }
        guard !folded.isEmpty else { return false }
        let end = max(reach, folded.values.map(NSMaxRange).max() ?? 0)
        let range = NSRange(location: selected.location, length: end - selected.location)
        // Line by line: the lines shown must all be list items, and a folded one's hidden lines follow it.
        var lines: [(old: NSRange, text: String)] = []
        var loc = range.location
        while loc < NSMaxRange(range) {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            lines.append((line, ns.substring(with: line)))
            loc = NSMaxRange(line)
        }
        var out = ""
        var shifts: [(old: NSRange, new: Int, change: Int)] = []   // each line's new start and how its start changed
        var following: (end: Int, added: String, removed: String)?
        var newLoc = range.location
        for (old, raw) in lines {
            var text = raw
            var change = 0
            if let f = following, old.location < f.end {
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !f.added.isEmpty { text = f.added + raw; change = (f.added as NSString).length }
                    if !f.removed.isEmpty {
                        let cut = raw.hasPrefix(f.removed) ? f.removed : String(raw.prefix(while: { $0 == " " || $0 == "\t" }).prefix(f.removed.count))
                        text = String(raw.dropFirst(cut.count))
                        change = -(cut as NSString).length
                    }
                }
            } else {
                following = nil
                let body = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
                // An empty line in the selection stays as it is.
                if body.isEmpty { shifts.append((old, newLoc, 0)); out += raw; newLoc += (raw as NSString).length; continue }
                guard MDPattern.list.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) != nil || isNoteLine(old) else { return false }
                var added = "", removed = ""
                if outdent {
                    if raw.hasPrefix("    ") { removed = "    " } else if raw.hasPrefix("\t") { removed = "\t" } else if raw.hasPrefix("  ") { removed = "  " }
                    text = String(raw.dropFirst(removed.count))
                    change = -(removed as NSString).length
                } else {
                    added = "    "
                    text = added + raw
                    change = 4
                }
                if let end = carried(old.location) { following = (end, added, removed) }
            }
            shifts.append((old, newLoc, change))
            out += text
            newLoc += (text as NSString).length
        }
        let delta = (out as NSString).length - range.length
        guard delta != 0 else { return true }
        /// Where `p` goes: a line's start stays its start, a place in its text moves with the text.
        func map(_ p: Int, lineStart: Bool = false) -> Int {
            if p < range.location { return p }
            if p >= NSMaxRange(range) { return p + delta }
            guard let line = shifts.last(where: { $0.old.location <= p }) else { return p }
            if lineStart, p == line.old.location { return line.new }
            return line.new + max(0, p - line.old.location + line.change)
        }
        var folds = Set<Int>(), hidden: [Int: NSRange] = [:]
        for anchor in outlining.folds {
            let moved = map(anchor, lineStart: true)
            folds.insert(moved)
            if let h = outlining.hidden[anchor] {
                let start = map(h.location, lineStart: true), stop = map(NSMaxRange(h), lineStart: true)
                hidden[moved] = NSRange(location: start, length: stop - start)
            }
        }
        let selection = sel.length == 0
            ? NSRange(location: map(sel.location), length: 0)
            : NSRange(location: map(selected.location, lineStart: true), length: map(NSMaxRange(selected), lineStart: true) - map(selected.location, lineStart: true))
        applyOutlineEdit(range, with: out, selection: selection, folds: folds, hidden: hidden, actionName: outdent ? "Outdent" : "Indent")
        outlining.keepsHiddenLineEdits += 1
        renumberListLevels(around: range.location, moved: NSRange(location: range.location, length: map(NSMaxRange(selected), lineStart: true) - range.location))
        outlining.keepsHiddenLineEdits -= 1
        return true
    }

    /// Tab that puts the selected items under a folded item (as its last children) opens that fold,
    /// so they're seen going in.
    func openFoldsTakingInSelectedLines() {
        let ns = string as NSString
        let lines = ns.lineRange(for: selectedRange())
        let map = blockMap
        let opening = outlining.hidden.filter { anchor, h in
            guard map.itemIndex(at: anchor) != nil, let r = map.foldRange(at: anchor), lines.location >= NSMaxRange(h) else { return false }
            return lines.location < NSMaxRange(r)
        }.map(\.key)
        guard !opening.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            setFolds(outlining.folds.subtracting(opening), focus: opening.max(), animated: true)
        }
    }

    // MARK: Selections

    /// A selection a key or click extends into lines a fold hides takes them whole: past them going
    /// forward, back to the end of the folded line going back (so Shift-→ at the end of a folded
    /// line takes in its hidden lines, as → steps over them).
    /// Nil when the selection doesn't meet a folded line's hidden lines. AppKit may hand over a
    /// selection crossing hidden lines in pieces: it's taken as one, leaving out a piece that is
    /// only hidden syntax (a heading's `## `) outside the folds.
    func selectionOverFolds(_ ranges: [NSRange], from old: NSRange) -> NSRange? {
        let folded = Array(outlining.hidden.values)
        let pieces = ranges.count < 2 ? ranges : ranges.filter { r in
            r.length == 0 || folded.contains { NSIntersectionRange($0, r).length > 0 } || !(r.location..<NSMaxRange(r)).allSatisfy(isHidden)
        }
        guard let first = pieces.map(\.location).min(), let last = pieces.map(NSMaxRange).max(), last > first else { return nil }
        let r = NSRange(location: first, length: last - first)
        guard folded.contains(where: { NSIntersectionRange($0, r).length > 0 || $0.location == last }) else { return nil }
        var start = r.location, end = NSMaxRange(r)
        for _ in 0..<8 {
            let was = (start, end)
            for h in folded where h.location > 0 {
                if start >= h.location, start < NSMaxRange(h) { start = start > old.location ? NSMaxRange(h) : h.location - 1 }
                if end >= h.location, end < NSMaxRange(h) { end = end > NSMaxRange(old) ? NSMaxRange(h) : h.location - 1 }
            }
            if was == (start, end) { break }
        }
        return end > start ? NSRange(location: start, length: end - start) : NSRange(location: min(start, end), length: 0)
    }

    /// After folding: a caret in what was just hidden goes to the end of the folded line, and a
    /// selection keeps to the lines still shown (it never ends partway into hidden lines).
    func keepSelectionOutOfFolds() {
        let sel = selectedRange()
        let ns = string as NSString
        func lineEnd(_ anchor: Int) -> Int {
            let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
            return NSMaxRange(line) > line.location && ns.character(at: NSMaxRange(line) - 1) == 10 ? NSMaxRange(line) - 1 : NSMaxRange(line)
        }
        func holder(_ i: Int) -> (key: Int, value: NSRange)? {
            // The outermost fold hiding `i`.
            outlining.hidden.filter { NSLocationInRange(i, $0.value) }.min { $0.value.location < $1.value.location }
        }
        if sel.length == 0 {
            guard let (anchor, _) = holder(sel.location) else { return }
            setSelectedRange(NSRange(location: lineEnd(anchor), length: 0))
            return
        }
        var start = sel.location, end = NSMaxRange(sel)
        if let (_, h) = holder(start) { start = NSMaxRange(h) }
        if end > 0, let (anchor, h) = holder(end - 1), end < NSMaxRange(h) {
            end = lineEnd(anchor)
        } else if let (anchor, h) = holder(end), end == h.location {
            end = lineEnd(anchor)
        }
        let fixed = end > start ? NSRange(location: start, length: end - start)
            : NSRange(location: holder(sel.location).map { lineEnd($0.key) } ?? start, length: 0)
        if fixed != sel { setSelectedRange(fixed) }
    }
}
