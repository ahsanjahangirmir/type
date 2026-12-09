import AppKit

/// Moving and selecting by words reads the drawn text, so hidden markers,
/// link targets and escapes never split a word or swallow an arrow press.
extension TypeTextView {
    /// The drawn characters of the source `lower..<upper`, and the source index of each.
    func drawnCharacters(_ lower: Int, _ upper: Int) -> (text: NSString, map: [Int]) {
        let ns = string as NSString
        var map: [Int] = []
        var chars: [unichar] = []
        for i in lower..<max(lower, upper) where !isHidden(i) {
            map.append(i)
            chars.append(ns.character(at: i))
        }
        return (NSString(characters: chars, length: chars.count), map)
    }

    /// The source range from drawn character `first` through drawn character `last`.
    private func sourceRange(_ map: [Int], _ first: Int, _ last: Int) -> NSRange {
        NSRange(location: map[first], length: map[last] + 1 - map[first])
    }

    private func drawnWords(in text: NSString) -> [NSRange] {
        var words: [NSRange] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byWords, .substringNotRequired]) { _, r, _, _ in
            words.append(r)
        }
        return words
    }

    /// Where the word before (or after) `location` starts (ends), reading the drawn text,
    /// so hidden markers and escapes never split a word. Nil at the edge of the line or cell.
    func visibleWordBoundary(from location: Int, forward: Bool) -> Int? {
        let (lower, upper) = deletionBounds(at: location)
        guard forward ? location < upper : location > lower, location >= lower, location <= upper else { return nil }
        let (text, map) = drawnCharacters(lower, upper)
        let caret = map.firstIndex { $0 >= location } ?? map.count
        let words = drawnWords(in: text)
        if forward {
            guard let word = words.first(where: { NSMaxRange($0) > caret }) else { return upper }
            let end = NSMaxRange(word)
            return end < map.count ? map[end] : upper
        }
        guard let word = words.last(where: { $0.location < caret }) else { return lower }
        return map[word.location]
    }

    /// The source range of the drawn word holding the character at `location`, if it's in one.
    func visibleWord(containing location: Int) -> NSRange? {
        let (lower, upper) = deletionBounds(at: location)
        guard location >= lower, location < upper else { return nil }
        let (text, map) = drawnCharacters(lower, upper)
        guard let i = map.firstIndex(where: { $0 >= location }),
              let word = drawnWords(in: text).first(where: { NSLocationInRange(i, $0) }) else { return nil }
        return sourceRange(map, word.location, NSMaxRange(word) - 1)
    }

    /// The word around the caret for Bold, Italic, Link and the like (letters, digits,
    /// apostrophes, hyphens and underscores, as drawn), or an empty range at `location`.
    func wordRange(at location: Int) -> NSRange {
        let none = NSRange(location: location, length: 0)
        let (lower, upper) = deletionBounds(at: location)
        guard location >= lower, location <= upper else { return none }
        let (text, map) = drawnCharacters(lower, upper)
        let letters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_'’-"))
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < text.length, let u = UnicodeScalar(text.character(at: i)) else { return false }
            return letters.contains(u)
        }
        let caret = map.firstIndex { $0 >= location } ?? map.count
        var a = caret, b = caret
        while isWord(a - 1) { a -= 1 }
        while isWord(b) { b += 1 }
        return b > a ? sourceRange(map, a, b - 1) : none
    }

    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        guard granularity == .selectByWord, let s = textStorage, NSMaxRange(proposed) <= s.length,
              let first = visibleWord(containing: proposed.location) else {
            return super.selectionRange(forProposedRange: proposed, granularity: granularity)
        }
        guard proposed.length > 0 else { return first }
        guard let last = visibleWord(containing: NSMaxRange(proposed) - 1) else {
            return super.selectionRange(forProposedRange: proposed, granularity: granularity)
        }
        return NSUnionRange(first, last)
    }

    // MARK: Option-arrows

    /// Whether the paragraph holding `location` is laid out right to left: as it is set (a list's line
    /// as its list runs), or under Automatic as its first strong letter makes it. ⌥← and ⌥→ go the way
    /// that paragraph reads, as macOS does in right-to-left text, not the way the page as a whole does
    /// (the view's own `baseWritingDirection` says nothing about one paragraph of an Automatic page).
    func paragraphRunsRightToLeft(at location: Int) -> Bool {
        let ns = string as NSString
        guard ns.length > 0 else { return config?.direction == .rightToLeft }
        // After the final newline: the empty last line, set as the page is.
        if location >= ns.length, ns.character(at: ns.length - 1) == 10 { return config?.direction == .rightToLeft }
        return lineRunsRightToLeft(min(location, ns.length - 1))
    }

    /// Whether a step right goes on in the text from `location` (a step left back).
    private func rightIsForward(at location: Int) -> Bool { !paragraphRunsRightToLeft(at: location) }

    /// The paragraph a word move is decided in: the caret's, or the selection's start's.
    private var wordMoveHead: Int { selectedRange().location }

    /// Where a word extension moves the selection from: its moving end, however the selection was made
    /// (by these keys, AppKit's extension past a line's edge, a Shift-click or a drag).
    private var wordExtensionHead: Int {
        let sel = selectedRange()
        guard sel.length > 0 else { return sel.location }
        if let made = wordSelection, made.range == sel { return made.anchor == sel.location ? NSMaxRange(sel) : sel.location }
        return selectionAnchor == sel.location ? NSMaxRange(sel) : sel.location
    }

    override func moveWordForward(_ sender: Any?) { steppingAWord { if !moveByVisibleWord(forward: true) { super.moveWordForward(sender) } } }
    override func moveWordBackward(_ sender: Any?) { steppingAWord { if !moveByVisibleWord(forward: false) { super.moveWordBackward(sender) } } }
    override func moveWordRight(_ sender: Any?) { moveWord(forward: rightIsForward(at: wordMoveHead), sender) }
    override func moveWordLeft(_ sender: Any?) { moveWord(forward: !rightIsForward(at: wordMoveHead), sender) }

    /// ⌥← / ⌥→ as a step on in the text or back, which AppKit takes over at a line's edge.
    private func moveWord(forward: Bool, _ sender: Any?) {
        steppingAWord {
            guard !moveByVisibleWord(forward: forward) else { return }
            if forward { super.moveWordForward(sender) } else { super.moveWordBackward(sender) }
        }
    }

    /// A word step back from the start of an item's text goes on to the line above, as a character's does.
    private func steppingAWord(_ move: () -> Void) {
        wordStepDepth += 1
        defer { wordStepDepth -= 1 }
        move()
    }

    override func moveWordForwardAndModifySelection(_ sender: Any?) {
        if !extendByVisibleWord(forward: true) { super.moveWordForwardAndModifySelection(sender) }
    }
    override func moveWordBackwardAndModifySelection(_ sender: Any?) {
        if !extendByVisibleWord(forward: false) { super.moveWordBackwardAndModifySelection(sender) }
    }
    override func moveWordRightAndModifySelection(_ sender: Any?) {
        extendWord(forward: rightIsForward(at: wordExtensionHead), sender)
    }
    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        extendWord(forward: !rightIsForward(at: wordExtensionHead), sender)
    }

    /// ⌥⇧← / ⌥⇧→ as an extension on in the text or back (AppKit's from a selection made otherwise).
    private func extendWord(forward: Bool, _ sender: Any?) {
        guard !extendByVisibleWord(forward: forward) else { return }
        if forward { super.moveWordForwardAndModifySelection(sender) } else { super.moveWordBackwardAndModifySelection(sender) }
    }

    /// Moves the caret to the next drawn word boundary. False at a line's or cell's edge (AppKit moves on from there).
    private func moveByVisibleWord(forward: Bool) -> Bool {
        let sel = selectedRange()
        let from = sel.length == 0 ? sel.location : (forward ? NSMaxRange(sel) : sel.location)
        guard let to = visibleWordBoundary(from: from, forward: forward), to != from else { return false }
        setSelectedRange(NSRange(location: to, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    /// Extends the selection to the next drawn word boundary. Only from a caret or a selection made
    /// this way (whose anchor is known); otherwise AppKit extends it.
    private func extendByVisibleWord(forward: Bool) -> Bool {
        let sel = selectedRange()
        var anchor = sel.location, head = sel.location
        if sel.length > 0 {
            guard let made = wordSelection, made.range == sel else { return false }
            anchor = made.anchor
            head = anchor == sel.location ? NSMaxRange(sel) : sel.location
        }
        guard let to = visibleWordBoundary(from: head, forward: forward), to != head else { return false }
        setSelectedRange(NSRange(location: min(anchor, to), length: abs(to - anchor)))
        wordSelection = (anchor, selectedRange())
        scrollRangeToVisible(NSRange(location: to, length: 0))
        return true
    }

    // MARK: Arrows over hidden syntax

    /// Whether going from selection `a` to `b` crossed only hidden characters (so nothing visibly changed).
    func crossedOnlyHidden(from a: NSRange, to b: NSRange) -> Bool {
        guard let s = textStorage, a != b else { return false }
        let changed: IndexSet
        if a.length == 0, b.length == 0 {
            changed = IndexSet(integersIn: min(a.location, b.location)..<max(a.location, b.location))
        } else if a.length > 0, b.length > 0, let ra = Range(a), let rb = Range(b) {
            changed = IndexSet(integersIn: ra).symmetricDifference(IndexSet(integersIn: rb))
        } else {
            return false
        }
        guard let last = changed.last, last < s.length else { return false }
        // Images and dividers are hidden source but drawn (and show when selected); tables step by cell.
        return changed.allSatisfy {
            isHidden($0) && s.attribute(.typeTable, at: $0, effectiveRange: nil) == nil && s.attribute(.typeAtomic, at: $0, effectiveRange: nil) == nil
        }
    }

    // MARK: Transpose

    /// Ctrl-T swaps the two drawn characters around the caret (the last two at a line's end),
    /// so an escaped `*` moves with its backslash and hidden markers stay put.
    override func transpose(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length == 0 else { return super.transpose(sender) }
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let (lower, upper) = deletionBounds(at: sel.location)
        guard sel.location >= lower, sel.location <= upper else { return NSSound.beep() }
        let (text, map) = drawnCharacters(lower, upper)
        let caret = map.firstIndex { $0 >= sel.location } ?? map.count
        guard caret > 0, text.length >= 2 else { return NSSound.beep() }
        let second = text.rangeOfComposedCharacterSequence(at: caret < text.length ? caret : text.length - 1)
        guard second.location > 0 else { return NSSound.beep() }
        let first = text.rangeOfComposedCharacterSequence(at: second.location - 1)
        func source(_ r: NSRange) -> NSRange {
            var start = map[r.location]
            if isEscapeBackslash(start - 1) { start -= 1 }
            return NSRange(location: start, length: map[NSMaxRange(r) - 1] + 1 - start)
        }
        let a = source(first), b = source(second)
        let ns = string as NSString
        let middle = ns.substring(with: NSRange(location: NSMaxRange(a), length: b.location - NSMaxRange(a)))
        let swapped = literalText(text.substring(with: second), replacing: a) + middle + literalText(text.substring(with: first), replacing: b)
        let whole = NSUnionRange(a, b)
        replace(whole, with: swapped, caret: whole.location + (swapped as NSString).length)
    }
}
