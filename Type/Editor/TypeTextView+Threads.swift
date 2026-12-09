import AppKit

/// The threads of an outline: a hairline from a list item's bullet, number or checkbox down to its
/// last child, so what is nested under an item (items and the lines written under it) reads as
/// belonging to it. Drawn with the page's other decorations, under the text.
extension TypeTextView {
    /// The colour of the threads: a quiet line, a little firmer than the page's dividers.
    var listThreadColor: NSColor { palette.rule.dynamicBlend(0.22, with: palette.muted) }

    /// Draws the thread of every list item with something under it that the characters `visible`
    /// reach (an item above them whose children run into them included).
    func drawListThreads(in visible: NSRange, rect: NSRect) {
        guard let s = textStorage, s.length > 0, visible.length > 0 || visible.location < s.length else { return }
        let map = blockMap
        guard !map.items.isEmpty else { return }
        listThreadColor.setFill()
        for item in map.items where item.children.length > 0 {
            guard NSIntersectionRange(item.range, visible).length > 0 || NSLocationInRange(visible.location, item.range) else { continue }
            for thread in listThreadRects(item) where thread.intersects(rect) { thread.fill() }
        }
    }

    /// Where an item's thread is drawn (view coordinates), or nothing when it has none showing: it
    /// has nothing under it, is folded or hidden, or is the item zoomed into (drawn as the title). A
    /// device pixel wide, on the pixel grid, centred under the marker's ink; it starts a little
    /// below the marker (and the halo a bullet shows under the pointer) and ends with the last
    /// line under the item. A block drawn across it (a code block, quote, table, rule or image
    /// nested in the item) breaks it: it runs beside the lines on either side, never over the block.
    func listThreadRects(_ item: BlockMap.Item) -> [NSRect] {
        let anchor = item.line.location
        guard item.children.length > 0, !outlining.folds.contains(anchor), anchor != outlining.zoom?.location, !isCollapsed(anchor),
              let lm = layoutManager, let s = textStorage, let ring = foldedBulletRingRect(anchor) else { return [] }
        let ink = ring.ink
        let scale = window?.backingScaleFactor ?? 2
        let x = (ink.midX * scale).rounded(.down) / scale
        var markerBottom = ink.maxY
        if !ring.box, s.attribute(.typeGlyph, at: markerLocation(anchor), effectiveRange: nil) != nil {
            markerBottom = max(markerBottom, ink.midY + BulletHaloView.haloDiameter(ring: ring.rect, room: bulletHaloRoom(anchor, ink: ink)) / 2)
        }
        markerBottom += ((config?.fontSize ?? 16) * 0.12).rounded()
        // The runs of lines under the item that show (a folded child's own line, not what it hides),
        // split where a block is drawn across the thread; blank lines neither start nor end one.
        let ns = s.string as NSString
        var runs: [(first: Int, last: Int, afterBlock: Bool)] = []
        var open: (first: Int, last: Int, afterBlock: Bool)?
        var blocked = false
        var loc = item.children.location
        while loc < NSMaxRange(item.range) {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(line)
            guard !isCollapsed(line.location) else { continue }
            var first = line.location
            while first < NSMaxRange(line), ns.character(at: first) == 32 || ns.character(at: first) == 9 { first += 1 }
            guard first < NSMaxRange(line), ns.character(at: first) != 10 else { continue }
            if blocksThread(line) {
                if let o = open { runs.append(o); open = nil }
                blocked = true
            } else if open == nil {
                open = (line.location, line.location, blocked)
            } else {
                open?.last = line.location
            }
        }
        if let o = open { runs.append(o) }
        let o = textContainerOrigin
        return runs.compactMap { run in
            func used(_ i: Int) -> NSRect? {
                let glyph = lm.glyphIndexForCharacter(at: i)
                guard glyph < lm.numberOfGlyphs else { return nil }
                return lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
            }
            let line = ns.lineRange(for: NSRange(location: run.last, length: 0))
            var end = NSMaxRange(line) - 1
            if end > line.location, ns.character(at: end) == 10 { end -= 1 }
            guard let bottom = used(end)?.maxY else { return nil }
            // From the marker, or after a block, from the top of the first line past it.
            guard let top = run.afterBlock ? used(run.first)?.minY : markerBottom, bottom - top > 2 else { return nil }
            // Each edge on the pixel grid (rounding the length instead could leave the end off by a pixel).
            let y0 = (top * scale).rounded() / scale, y1 = (bottom * scale).rounded() / scale
            return NSRect(x: x, y: y0, width: 1 / scale, height: y1 - y0)
        }
    }

    /// Whether the line is a block drawn across an item's thread: a code block, quote, table, rule,
    /// image or diagram (the lines under an item, and its items, sit beside it).
    private func blocksThread(_ line: NSRange) -> Bool {
        guard let s = textStorage else { return false }
        return [NSAttributedString.Key.typeCodeBlock, .typeQuoteBar, .typeTable, .typeAtomic, .typeBoard]
            .contains { s.attribute($0, at: line.location, effectiveRange: nil) != nil }
    }

    /// Where the bullet or number of the item at `anchor` is in the text.
    private func markerLocation(_ anchor: Int) -> Int {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
        guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) else { return anchor }
        return line.location + m.range(at: 2).location
    }
}
