import AppKit

/// What the editor tells the page-link machinery (see EditorNavigation).
@MainActor
protocol PageLinkHandling: AnyObject {
    /// `[[` was typed: suggestions open for the link starting at `anchor`.
    func pageLinkStarted(at anchor: Int)
    /// A key command while suggestions are open; true swallows it.
    func handlePageLinkKey(_ selector: Selector) -> Bool
    /// ⌘-click on a link (`newWindow` with ⌥ held too).
    func followPageLink(_ link: PageLink, newWindow: Bool)
    /// The pointer rests on a link (nil when it left one).
    func hoverPageLink(_ link: PageLink?)
}

/// Page links in the text view: typing `[[`, finding the link under the pointer, and following it.
extension TypeTextView {
    /// Typing that page links handle themselves: `[[` starts a link, and `]` just before a link's
    /// own `]]` steps over it. True when the typed character was handled.
    func handlePageLinkTyping(_ typed: String) -> Bool {
        guard pageLinks != nil, selectedRange().length == 0 else { return false }
        if typed == "[" { return startPageLink() }
        if typed == "]" { return stepOverPageLinkClose() }
        return false
    }

    /// `[` typed with `[` just before (stored escaped, `\[`, as typed brackets are): both become a
    /// real `[[`, its closing `]]` is added after the caret, and suggestions open. False when not a link start.
    private func startPageLink() -> Bool {
        let ns = string as NSString
        let caret = selectedRange().location
        guard !isInsideCode(at: caret) else { return false }
        let start: Int
        if caret >= 2, ns.substring(with: NSRange(location: caret - 2, length: 2)) == "\\[", isEscapeBackslash(caret - 2) {
            start = caret - 2
        } else if caret >= 1, ns.character(at: caret - 1) == 91, caret < 2 || ns.character(at: caret - 2) != 92 {
            start = caret - 1
        } else {
            return false
        }
        // `[[[` is not a link start.
        if start > 0, ns.character(at: start - 1) == 91 { return false }
        replace(NSRange(location: start, length: caret - start), with: "[[]]", caret: start + 2)
        pageLinks?.pageLinkStarted(at: start)
        return true
    }

    /// `]` typed just before the `]]` of a link opened on this line: the caret steps over it.
    private func stepOverPageLinkClose() -> Bool {
        let ns = string as NSString
        let caret = selectedRange().location
        guard caret + 2 <= ns.length, ns.substring(with: NSRange(location: caret, length: 2)) == "]]" else { return false }
        let line = contentLineRange(at: caret)
        let before = ns.substring(with: NSRange(location: line.location, length: caret - line.location)) as NSString
        let open = before.range(of: "[[", options: .backwards)
        guard open.location != NSNotFound, before.range(of: "]]", options: [], range: NSRange(location: open.location, length: before.length - open.location)).location == NSNotFound else { return false }
        setSelectedRange(NSRange(location: caret + 2, length: 0))
        return true
    }

    /// The page link at character `index`, with its ranges in the whole text.
    func pageLink(at index: Int) -> PageLink? {
        guard let s = textStorage, index >= 0, index < s.length, s.attribute(.typePageLink, at: index, effectiveRange: nil) != nil else { return nil }
        let line = contentLineRange(at: index)
        return PageLinks.links(inLine: (string as NSString).substring(with: line))
            .map { $0.offset(by: line.location) }
            .first { NSLocationInRange(index, $0.range) }
    }

    /// The page link drawn under `point` (view coordinates), if any.
    func pageLink(atPoint point: NSPoint) -> PageLink? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p) else { return nil }
        return pageLink(at: lm.characterIndexForGlyph(at: glyph))
    }

    /// ⌘-click on a page link follows it (⌥⌘-click opens it in a new window). True when handled.
    func followPageLinkOnClick(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let handler = pageLinks,
              let link = pageLink(atPoint: convert(event.locationInWindow, from: nil)) else { return false }
        handler.followPageLink(link, newWindow: event.modifierFlags.contains(.option))
        return true
    }

    /// Pointer moved: the hand cursor over a link while ⌘ is held, and the hover preview.
    func pageLinkMouseMoved(_ event: NSEvent) {
        guard let handler = pageLinks else { return }
        let link = pageLink(atPoint: convert(event.locationInWindow, from: nil))
        if link != nil, event.modifierFlags.contains(.command) { NSCursor.pointingHand.set() }
        handler.hoverPageLink(link)
    }

    /// Where `range` is drawn (its first line), in view coordinates.
    func pageLinkRect(_ range: NSRange) -> NSRect {
        var shown = range
        // The drawn part: hidden brackets have no width.
        while shown.length > 0, isHidden(shown.location) { shown.location += 1; shown.length -= 1 }
        while shown.length > 0, isHidden(NSMaxRange(shown) - 1) { shown.length -= 1 }
        return firstLineRect(for: shown.length > 0 ? shown : range)
    }
}
