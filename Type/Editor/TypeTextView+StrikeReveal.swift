import AppKit

/// A checklist item's strikethrough drawn across its text when it's ticked, line after line, while
/// the text eases to the muted colour; unticked, the line draws back out and the text eases back.
struct StrikeReveal {
    /// The item's text after its box (what the strikethrough covers).
    let range: NSRange
    /// Ticked (the line draws in) or unticked (it draws out).
    let striking: Bool
    let start: CFTimeInterval
    let duration: CFTimeInterval
    /// Whether its text's colour is eased too (not in focus mode, whose dimming uses the same kind
    /// of temporary colour).
    let recolours: Bool

    /// How far along, 0…1, eased in and out.
    func progress(at now: CFTimeInterval) -> CGFloat {
        let t = CGFloat(min(1, max(0, (now - start) / duration)))
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    func isDone(at now: CFTimeInterval) -> Bool { now - start >= duration }

    /// One line takes about a third of a second; a wrapped item a little longer, never dragging.
    static func duration(lines: Int) -> CFTimeInterval { min(0.7, 0.32 + 0.12 * Double(max(0, lines - 1))) }
}

extension TypeTextView {
    /// Starts the strikethrough for the checklist item whose box was just ticked (`striking`) or
    /// unticked. `box` is the box's middle character.
    func revealStrike(forTaskAt box: Int, striking: Bool) {
        finishStrikeReveals()
        guard !Motion.reduced, window != nil, let range = taskText(forBoxAt: box), range.length > 0 else { return }
        let lines = strikeSegments(range).count
        guard lines > 0 else { return }
        strikeReveals.append(StrikeReveal(range: range, striking: striking, start: CACurrentMediaTime(),
                                          duration: StrikeReveal.duration(lines: lines), recolours: config?.focusMode != true))
        tickStrikeReveals()
        if strikeLink == nil {
            let link = displayLink(target: self, selector: #selector(strikeTick(_:)))
            link.add(to: .main, forMode: .common)
            strikeLink = link
        }
    }

    @objc private func strikeTick(_ link: CADisplayLink) { tickStrikeReveals() }

    /// Ends every strikethrough in motion at once (the text changed, so the ranges may be stale).
    func finishStrikeReveals() {
        guard !strikeReveals.isEmpty || strikeLink != nil else { return }
        let ended = strikeReveals
        strikeReveals = []
        strikeLink?.invalidate()
        strikeLink = nil
        guard let lm = layoutManager, let s = textStorage else { return }
        let all = NSRange(location: 0, length: s.length)
        for reveal in ended {
            let r = NSIntersectionRange(reveal.range, all)
            if r.length > 0, reveal.recolours { lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r) }
            if r.length > 0 { setNeedsDisplay(strikeBounds(r)) }
        }
    }

    /// Moves each strikethrough along: recolours its text and redraws its line.
    func tickStrikeReveals() {
        guard let lm = layoutManager, let s = textStorage else { return finishStrikeReveals() }
        let now = CACurrentMediaTime()
        let all = NSRange(location: 0, length: s.length)
        var running: [StrikeReveal] = []
        for reveal in strikeReveals {
            let r = NSIntersectionRange(reveal.range, all)
            guard r.length > 0 else { continue }
            setNeedsDisplay(strikeBounds(r))
            if reveal.isDone(at: now) {
                if reveal.recolours { lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r) }
                continue
            }
            running.append(reveal)
            recolour(reveal, progress: reveal.progress(at: now))
        }
        strikeReveals = running
        if running.isEmpty {
            strikeLink?.invalidate()
            strikeLink = nil
        }
    }

    /// The text's colour part way between ink and muted. Only text the styler colours that way
    /// (a link or code in the item keeps its own colour).
    private func recolour(_ reveal: StrikeReveal, progress: CGFloat) {
        guard reveal.recolours, let lm = layoutManager, let s = textStorage else { return }
        let ink = palette.ink, muted = palette.muted
        let target = reveal.striking ? muted : ink
        let from = reveal.striking ? ink : muted
        var mixed = target
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let a = from.usingColorSpace(.sRGB) ?? from, b = target.usingColorSpace(.sRGB) ?? target
            mixed = a.blended(withFraction: progress, of: b) ?? target
        }
        s.enumerateAttribute(.foregroundColor, in: NSIntersectionRange(reveal.range, NSRange(location: 0, length: s.length))) { value, run, _ in
            guard let color = value as? NSColor, color == target else { return }
            lm.addTemporaryAttribute(.foregroundColor, value: mixed, forCharacterRange: run)
        }
    }

    /// The text of the checklist item whose box's middle character is at `box` (after the box,
    /// without the line's newline).
    func taskText(forBoxAt box: Int) -> NSRange? {
        let ns = string as NSString
        guard box < ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: box, length: 0))
        guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)),
              m.range(at: 3).location != NSNotFound else { return nil }
        var end = NSMaxRange(line)
        if end > line.location, ns.character(at: end - 1) == 10 { end -= 1 }
        let start = line.location + m.range.length
        return start <= end ? NSRange(location: start, length: end - start) : nil
    }

    /// Where `range` is drawn, one rect per line, in container coordinates.
    func strikeSegments(_ range: NSRange) -> [NSRect] {
        guard let lm = layoutManager, let tc = textContainer, range.length > 0 else { return [] }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return [] }
        var rects: [NSRect] = []
        lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { rect, _ in
            if rect.width > 0.5 { rects.append(rect) }
        }
        return rects
    }

    private func strikeBounds(_ range: NSRange) -> NSRect {
        let origin = textContainerOrigin
        return strikeSegments(range).reduce(NSRect.null) { $0.union($1.offsetBy(dx: origin.x, dy: origin.y)) }.insetBy(dx: -2, dy: -2)
    }

    /// How much of each line of a strikethrough shows at `progress`: the lines fill in order,
    /// from the start of the text (its right end in right-to-left text).
    func strikeShown(_ segments: [NSRect], progress: CGFloat, rightToLeft: Bool? = nil) -> [NSRect] {
        let total = segments.reduce(0) { $0 + $1.width }
        var left = total * min(1, max(0, progress))
        let rtl = rightToLeft ?? (config?.direction == .rightToLeft)
        var shown: [NSRect] = []
        for seg in segments {
            let w = min(seg.width, max(0, left))
            left -= seg.width
            var r = seg
            r.size.width = w
            if rtl { r.origin.x = seg.maxX - w }
            shown.append(r)
        }
        return shown
    }

    /// For the layout manager: the part of a strikethrough on the line `lineFragmentRect` drawn so
    /// far (view coordinates; empty before it starts), or nil when none is in motion there.
    func strikeClip(forGlyphRange glyphRange: NSRange, lineFragmentRect: NSRect, containerOrigin: NSPoint) -> NSRect? {
        guard let lm = layoutManager, !strikeReveals.isEmpty, glyphRange.length > 0 else { return nil }
        let chars = lm.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard let reveal = strikeReveals.last(where: { NSIntersectionRange($0.range, chars).length > 0 }) else { return nil }
        let p = reveal.progress(at: CACurrentMediaTime())
        let segments = strikeSegments(reveal.range)
        // From the start of the item's text: its right end when its line runs right to left.
        let shown = strikeShown(segments, progress: reveal.striking ? p : 1 - p, rightToLeft: lineRunsRightToLeft(reveal.range.location))
        guard let i = segments.firstIndex(where: { $0.midY >= lineFragmentRect.minY && $0.midY <= lineFragmentRect.maxY }) else { return nil }
        let r = shown[i]
        return NSRect(x: r.minX + containerOrigin.x, y: lineFragmentRect.minY + containerOrigin.y, width: r.width, height: lineFragmentRect.height)
    }

    /// An unticked item's line drawing back out (its own strikethrough is already gone): AppKit's
    /// strikethrough, drawn over the glyphs in `glyphsToShow`, clipped to what is left of it.
    func drawRetractingStrikes(glyphs glyphsToShow: NSRange, at origin: NSPoint) {
        guard let lm = layoutManager, let s = textStorage, !strikeReveals.isEmpty else { return }
        let all = NSRange(location: 0, length: s.length)
        for reveal in strikeReveals where !reveal.striking {
            let r = NSIntersectionRange(reveal.range, all)
            guard r.length > 0 else { continue }
            let glyphs = NSIntersectionRange(lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), glyphsToShow)
            guard glyphs.length > 0 else { continue }
            lm.enumerateLineFragments(forGlyphRange: glyphs) { frag, _, _, fragGlyphs, _ in
                let line = NSIntersectionRange(fragGlyphs, glyphs)
                guard line.length > 0 else { return }
                lm.drawStrikethrough(forGlyphRange: line, strikethroughType: .single, baselineOffset: 0,
                                     lineFragmentRect: frag, lineFragmentGlyphRange: fragGlyphs, containerOrigin: origin)
            }
        }
    }
}
