import AppKit

/// Where the spell checker may mark and correct text. Two places stay unmarked:
///
/// - Text that doesn't show (a folded line, the page outside a zoom, a board's list, a diagram's
///   code). Its words take no room, so a mark would be drawn as a stray dot.
/// - Page links (`[[Page]]`). A link names a page, so a squiggle under it is noise, and an
///   autocorrection would quietly send the link to another page.
extension TypeTextView {
    /// AppKit sets every spelling and grammar mark through here.
    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        guard value != 0, let s = textStorage, NSMaxRange(charRange) <= s.length else {
            return super.setSpellingState(value, range: charRange)
        }
        for part in checkableParts(of: charRange) { super.setSpellingState(value, range: part) }
    }

    /// Spelling, grammar and autocorrection results that touch a page link are dropped before AppKit
    /// marks or applies them. Smart quotes and dashes still apply, as everywhere else.
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange,
                                            types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:],
                                            orthography: NSOrthography, wordCount: Int) {
        super.handleTextCheckingResults(resultsOutsidePageLinks(results), forRange: range, types: checkingTypes,
                                        options: options, orthography: orthography, wordCount: wordCount)
    }

    /// `results` without the spelling, grammar and correction results that reach into a page link.
    func resultsOutsidePageLinks(_ results: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        guard let s = textStorage else { return results }
        let spelling: NSTextCheckingResult.CheckingType = [.spelling, .grammar, .correction]
        return results.filter { result in
            guard spelling.contains(result.resultType) else { return true }
            let r = NSIntersectionRange(result.range, NSRange(location: 0, length: s.length))
            guard r.length > 0 else { return true }
            var touches = false
            s.enumerateAttribute(.typePageLink, in: r) { value, _, stop in
                if value != nil { touches = true; stop.pointee = true }
            }
            return !touches
        }
    }

    /// Takes the spelling marks off the text in `range` that may not carry them; with `recheckShown`,
    /// checks the spelling of what may (it lost its marks while it was hidden).
    func refreshSpellingMarks(in range: NSRange, recheckShown: Bool) {
        guard let lm = layoutManager, let s = textStorage else { return }
        let r = NSIntersectionRange(range, NSRange(location: 0, length: s.length))
        guard r.length > 0 else { return }
        let checkable = checkableParts(of: r)
        var cursor = r.location
        for part in checkable + [NSRange(location: NSMaxRange(r), length: 0)] {
            if part.location > cursor {
                lm.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: cursor, length: part.location - cursor))
            }
            cursor = NSMaxRange(part)
        }
        guard recheckShown, isContinuousSpellCheckingEnabled else { return }
        // Spelling only: this marks words and never changes the text.
        for part in checkable { checkText(in: part, types: NSTextCheckingResult.CheckingType.spelling.rawValue, options: [:]) }
    }

    /// The parts of `range` the spell checker may mark: on lines that show, outside page links.
    func checkableParts(of range: NSRange) -> [NSRange] {
        guard let s = textStorage else { return [] }
        var parts: [NSRange] = []
        for shown in shownParts(of: range) {
            s.enumerateAttribute(.typePageLink, in: shown) { value, r, _ in
                guard value == nil else { return }
                if let last = parts.last, NSMaxRange(last) == r.location {
                    parts[parts.count - 1].length += r.length
                } else {
                    parts.append(r)
                }
            }
        }
        return parts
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
}
