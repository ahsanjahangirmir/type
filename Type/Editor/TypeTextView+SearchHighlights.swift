import AppKit

/// Library search on the page: every place the search's words appear is tinted, as the text reads
/// (a word matches across bold, links and escapes, never inside hidden syntax). The tint is a
/// temporary layout attribute, so the page's text and its undo history are never touched.
extension TypeTextView {
    /// Re-finds the search words in the current text and repaints their highlights.
    func refreshSearchHighlights() {
        guard let lm = layoutManager else { return }
        let full = NSRange(location: 0, length: (string as NSString).length)
        if !searchMatches.isEmpty || !searchTerms.isEmpty {
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        }
        var matches: [NSRange] = []
        if !searchTerms.isEmpty {
            matches = sourceRanges(matchingAny: searchTerms)
            let tint = (config?.theme.palette.accent ?? .controlAccentColor).dynamicAlpha(0.24)
            for range in matches where NSMaxRange(range) <= full.length {
                lm.addTemporaryAttribute(.backgroundColor, value: tint, forCharacterRange: range)
            }
        }
        if matches != searchMatches {
            searchMatches = matches
            onSearchMatchesChange?(matches)
        }
    }

    /// Where any of `terms` appear in the text as drawn, as source ranges in order.
    func sourceRanges(matchingAny terms: [String]) -> [NSRange] {
        if drawnFinderClient == nil { _ = drawnFinder }
        guard let client = drawnFinderClient else { return [] }
        return terms.flatMap { client.sourceRanges(matching: $0) }
            .filter { $0.length > 0 }
            .sorted { $0.location < $1.location }
    }
}

extension DrawnTextFinderClient {
    /// Every place `term` appears in the drawn text (ignoring case and accents), as source ranges.
    func sourceRanges(matching term: String) -> [NSRange] {
        LibrarySearch.ranges(of: term, in: string as NSString).map { sourceRange(for: $0) }
    }
}
