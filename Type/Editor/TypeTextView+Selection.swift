import AppKit

/// The selection highlight hugs the text: a soft rounded shape behind the
/// selected characters of each line (never past a line's end or into the
/// space between paragraphs). In a table, cells taken whole are tinted whole
/// and a selection inside a cell covers only its text.
extension TypeTextView {
    /// A code block nested under a list item has its background start where its text does, under
    /// the item's text: TextKit fills the lines inside a background's run from the page's edge.
    /// Right to left, mirrored: from the page's edge to where the text ends. Only the code block's own
    /// background (`color` its colour), never a tint over some of its text (a search match's). Nil when
    /// nothing in `rects` needs to change.
    func indentedCodeBackground(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) -> [NSRect]? {
        guard count > 0, let s = textStorage, let lm = layoutManager, let container = textContainer, range.location < s.length,
              s.attribute(.typeCodeBlock, at: range.location, effectiveRange: nil) != nil,
              (s.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor) == color else { return nil }
        // The block's part of the run (inline code just after it, of the same colour, may join it).
        var block = range
        _ = s.attribute(.typeCodeBlock, at: range.location, longestEffectiveRange: &block, in: range)
        let origin = textContainerOrigin
        // On a whole pixel (just outside the text's start), so every line's edge is the same crisp one.
        let scale = window?.backingScaleFactor ?? 2
        var out: [NSRect] = [], changed = false
        var rightToLeft: (start: CGFloat, end: CGFloat)?
        for k in 0..<count {
            var r = rects[k]
            let g = lm.glyphIndex(for: NSPoint(x: r.midX - origin.x, y: r.midY - origin.y), in: container)
            let i = lm.characterIndexForGlyph(at: g)
            if NSLocationInRange(i, block), let p = s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle,
               p.headIndent > 0 || p.baseWritingDirection == .rightToLeft {
                let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                let inset = container.lineFragmentPadding + p.headIndent
                if p.baseWritingDirection == .rightToLeft {
                    // Its box (below) stands for it.
                    rightToLeft = (line.minX + origin.x, ((line.maxX - inset + origin.x) * scale).rounded(.up) / scale)
                    continue
                } else {
                    let start = ((line.minX + inset + origin.x) * scale).rounded(.down) / scale
                    if r.minX < start + 1 { r.size.width = max(0, r.maxX - start); r.origin.x = start; changed = true }
                }
            }
            out.append(r)
        }
        guard let rightToLeft else { return changed ? out : nil }
        // Right to left, one box over every line of the block: TextKit fills its first line from where the
        // run starts towards the right, as if it ran left to right, and leaves out a line of hidden
        // characters at the page's edge (a fence), which it lays out with no used rect.
        var top = CGFloat.infinity, bottom = -CGFloat.infinity
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: block, actualCharacterRange: nil)) { rect, _, _, _, _ in
            top = min(top, rect.minY + origin.y)
            bottom = max(bottom, rect.maxY + origin.y)
        }
        guard top < bottom else { return changed ? out : nil }
        top = (top * scale).rounded() / scale
        bottom = (bottom * scale).rounded() / scale
        return out + [NSRect(x: rightToLeft.start, y: top, width: max(0, rightToLeft.end - rightToLeft.start), height: bottom - top)]
    }

    /// Whether a background fill for `range` in `color` is the selection (not a highlight or code background).
    func isSelectionFill(_ range: NSRange, color: NSColor) -> Bool {
        guard range.length > 0, selectedRanges.contains(where: { NSIntersectionRange($0.rangeValue, range) == range }) else { return false }
        if let selection = selectedTextAttributes[.backgroundColor] as? NSColor, selection == color { return true }
        if color == .selectedTextBackgroundColor || color == .unemphasizedSelectedTextBackgroundColor { return true }
        return (textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor) != color
    }

    /// The selection shape for the selected characters in `range`, in view
    /// coordinates. Only lines whose glyphs fall in `visible` are included;
    /// which table cells count as taken whole always depends on all of `range`.
    func selectionPath(for range: NSRange, visible: NSRange? = nil) -> NSBezierPath {
        let path = NSBezierPath()
        guard let lm = layoutManager, let s = textStorage, NSMaxRange(range) <= s.length, range.length > 0 else { return path }
        let ns = string as NSString
        let origin = textContainerOrigin
        let radius: CGFloat = 3
        var glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        if let visible { glyphs = NSIntersectionRange(glyphs, visible) }
        guard glyphs.length > 0 else { return path }
        let shownChars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        // Table cells taken whole are tinted whole; the rest of a table row shows only selected text.
        var cellText: [NSRange] = []
        var tablesSeen = Set<Int>()
        s.enumerateAttribute(.typeTable, in: shownChars) { value, run, _ in
            guard value != nil, let block = tableBlock(at: run.location), tablesSeen.insert(block.location).inserted,
                  let table = tableContext(at: block.location), let config else { return }
            let borders = tableBorders(table.block)
            let pad = MarkdownStyler.tableRowPadding(fontSize: config.fontSize)
            for (rowRange, rowRect) in tableRowRects(table.block) where NSIntersectionRange(rowRange, shownChars).length > 0 {
                let cells = tableCells(in: contentLineRange(at: rowRange.location))
                let touched = cells.filter { NSIntersectionRange($0.segment, range).length > 0 || NSLocationInRange($0.content.location, range) }
                // A selection that reaches past one cell takes the cells it covers whole.
                let spans = touched.count > 1 || touched.contains { range.location < $0.segment.location || NSMaxRange(range) > NSMaxRange($0.segment) }
                for (n, cell) in cells.enumerated() {
                    let whole = cell.content.length > 0
                        ? NSIntersectionRange(cell.content, range) == cell.content
                        : NSLocationInRange(cell.content.location, range) && NSIntersectionRange(cell.segment, range) == cell.segment
                    if spans, whole, n + 1 < borders.count {
                        // (A table laid out right to left has its borders from the right.)
                        let r = NSRect(x: min(borders[n], borders[n + 1]) + 2, y: rowRect.minY - pad + 2,
                                       width: abs(borders[n + 1] - borders[n]) - 4, height: rowRect.height + 2 * pad - 4)
                        path.append(NSBezierPath(roundedRect: r, xRadius: radius + 1, yRadius: radius + 1))
                    } else if cell.content.length > 0 {
                        let part = NSIntersectionRange(cell.content, range)
                        if part.length > 0 { cellText.append(part) }
                    }
                }
            }
        }

        // A code block taken whole is tinted whole, fences and all (Backspace at its start selects it).
        var wholeBlocks: [NSRange] = []
        let everything = NSRange(location: 0, length: s.length)
        var at = shownChars.location
        while at < NSMaxRange(shownChars) {
            var run = NSRange()
            guard s.attribute(.typeCodeBlock, at: at, longestEffectiveRange: &run, in: everything) != nil else {
                var plain = NSRange()
                _ = s.attribute(.typeCodeBlock, at: at, longestEffectiveRange: &plain, in: NSRange(location: at, length: NSMaxRange(shownChars) - at))
                at = max(at + 1, NSMaxRange(plain))
                continue
            }
            at = NSMaxRange(run)
            var block = run
            if NSMaxRange(block) > block.location, ns.character(at: NSMaxRange(block) - 1) == 10 { block.length -= 1 }
            if block.length > 0, NSIntersectionRange(block, range) == block { wholeBlocks.append(block) }
        }
        for block in wholeBlocks {
            let g = NSIntersectionRange(lm.glyphRange(forCharacterRange: block, actualCharacterRange: nil), glyphs)
            guard g.length > 0 else { continue }
            var rect = NSRect.null
            lm.enumerateLineFragments(forGlyphRange: g) { frag, _, _, _, _ in rect = rect.union(frag) }
            path.append(NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: radius, yRadius: radius))
        }

        lm.enumerateLineFragments(forGlyphRange: glyphs) { frag, used, _, lineGlyphs, _ in
            let lineChars = lm.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            var selected = NSIntersectionRange(lineChars, range)
            guard selected.length > 0 else { return }
            if wholeBlocks.contains(where: { NSLocationInRange(lineChars.location, $0) }) { return }
            if s.attribute(.typeAtomic, at: lineChars.location, effectiveRange: nil) != nil { return }
            // The line break itself shows as a short nub after the text.
            var breakSelected = false
            if ns.character(at: NSMaxRange(selected) - 1) == 10 {
                selected.length -= 1
                breakSelected = true
            }
            var pieces: [NSRange] = [selected]
            if s.attribute(.typeTable, at: lineChars.location, effectiveRange: nil) != nil {
                pieces = cellText.map { NSIntersectionRange($0, lineChars) }.filter { $0.length > 0 }
                breakSelected = false
            }
            for piece in pieces {
                let nub = breakSelected && NSMaxRange(piece) == NSMaxRange(selected)
                guard let r = self.selectionRect(for: piece, lineChars: lineChars, frag: frag, used: used, nub: nub) else { continue }
                path.append(NSBezierPath(roundedRect: r.offsetBy(dx: origin.x, dy: origin.y), xRadius: radius, yRadius: radius))
            }
        }
        return path
    }

    /// The highlight for `piece` (characters of one line, no line break), in text container coordinates.
    private func selectionRect(for piece: NSRange, lineChars: NSRange, frag: NSRect, used: NSRect, nub: Bool) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer, let s = textStorage, s.length > 0, let config else { return nil }
        let ns = string as NSString
        var font = (s.attribute(.font, at: min(piece.location, s.length - 1), effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: config.fontSize)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        var x0: CGFloat, x1: CGFloat
        var baseline: CGFloat
        if piece.length > 0 {
            s.enumerateAttribute(.font, in: piece) { value, _, _ in
                guard let f = value as? NSFont else { return }
                ascent = max(ascent, f.ascender)
                descent = max(descent, -f.descender)
                font = f
            }
            let g = lm.glyphRange(forCharacterRange: piece, actualCharacterRange: nil)
            let box = lm.boundingRect(forGlyphRange: g, in: tc)
            x0 = box.minX
            // A table cell's fill after the last glyph is padding, not text.
            x1 = box.maxX - tableFill(before: NSMaxRange(piece))
            let first = lm.glyphIndexForCharacter(at: piece.location)
            baseline = frag.minY + lm.location(forGlyphAt: first).y
        } else {
            // An empty line: a nub where its text would start.
            ascent = font.ascender
            descent = -font.descender
            x0 = used.minX
            x1 = used.minX
            let below = lm.defaultLineHeight(for: font) - lm.defaultBaselineOffset(for: font)
            baseline = used.maxY - below
            if lineChars.length > 0, ns.character(at: lineChars.location) != 10 {
                let g = lm.glyphIndexForCharacter(at: lineChars.location)
                baseline = frag.minY + lm.location(forGlyphAt: g).y
            }
        }
        if nub || piece.length == 0 { x1 += (font.pointSize * 0.35).rounded() }
        let padX: CGFloat = 1.5, padY: CGFloat = 2
        let top = baseline - ascent - padY
        let bottom = baseline + descent + padY
        guard x1 > x0 else { return nil }
        return NSRect(x: x0 - padX, y: top, width: x1 - x0 + 2 * padX, height: bottom - top)
    }

    /// Paints the selection shape for every selected range in `color`, limited to `glyphs`.
    /// The pieces go into one transparency layer so where they touch the tint never doubles.
    func drawSelection(in color: NSColor, glyphs: NSRange) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = NSBezierPath()
        for value in selectedRanges {
            path.append(selectionPath(for: value.rangeValue, visible: glyphs))
        }
        guard !path.isEmpty else { return }
        let resolved = color.usingColorSpace(.deviceRGB) ?? color
        ctx.saveGState()
        ctx.setAlpha(resolved.alphaComponent)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        resolved.withAlphaComponent(1).setFill()
        path.fill()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// Paints the selection as `selectionPath` (images and dividers draw their own),
/// and the decorations (quote bars, rules, tables, checkboxes) above it.
final class TypeLayoutManager: NSLayoutManager {
    /// The selection color AppKit asked for during the current background pass.
    private var selectionColor: NSColor?

    /// Text edits laid out late (see `processEditing`), for tests.
    private(set) var lateEdits = 0

    /// Text changed while an edit is being taken in (by something the edit set off: a selection
    /// change, the page resizing) is never passed on: the text storage only adds it to the edit it
    /// is processing, then forgets it. The glyphs then no longer match the text, and the next layout
    /// to the end of the page (sizing it after an edit there, say) loops forever looking for the
    /// missing ones. So once the edit is taken in, any length change the storage noted beyond it is too.
    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions, range newCharRange: NSRange,
                                 changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta, invalidatedRange: invalidatedCharRange)
        var seen = delta
        for _ in 0..<16 {
            let range = textStorage.editedRange, total = textStorage.changeInLength
            guard total != seen, range.location != NSNotFound else { return }
            lateEdits += 1
            // `range` covers this edit and the late one in the text as it is now; before the late one it was `total - seen` shorter.
            super.processEditing(for: textStorage, edited: textStorage.editedMask.union(.editedCharacters), range: range,
                                 changeInLength: total - seen, invalidatedRange: range)
            seen = total
        }
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        guard let tv = firstTextView as? TypeTextView, tv.isSelectionFill(charRange, color: color) else {
            if let tv = firstTextView as? TypeTextView, let rects = tv.indentedCodeBackground(rectArray, count: rectCount, forCharacterRange: charRange, color: color) {
                return rects.withUnsafeBufferPointer { super.fillBackgroundRectArray($0.baseAddress!, count: rects.count, forCharacterRange: charRange, color: color) }
            }
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        // AppKit clips this call to its own rectangles; the shape is drawn after the pass instead.
        selectionColor = color
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        selectionColor = nil
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let tv = firstTextView as? TypeTextView else { return }
        if let color = selectionColor {
            tv.drawSelection(in: color, glyphs: glyphsToShow)
            selectionColor = nil
        }
        tv.drawDecorations(glyphs: glyphsToShow)
    }

    /// A checklist item's strikethrough in motion (see `StrikeReveal`): drawn only as far as it has got.
    override func drawStrikethrough(forGlyphRange glyphRange: NSRange, strikethroughType: NSUnderlineStyle, baselineOffset: CGFloat,
                                    lineFragmentRect: NSRect, lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        guard let tv = firstTextView as? TypeTextView,
              let clip = tv.strikeClip(forGlyphRange: glyphRange, lineFragmentRect: lineFragmentRect, containerOrigin: containerOrigin) else {
            return super.drawStrikethrough(forGlyphRange: glyphRange, strikethroughType: strikethroughType, baselineOffset: baselineOffset,
                                           lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange, containerOrigin: containerOrigin)
        }
        guard clip.width > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        clip.clip()
        super.drawStrikethrough(forGlyphRange: glyphRange, strikethroughType: strikethroughType, baselineOffset: baselineOffset,
                                lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange, containerOrigin: containerOrigin)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Nothing on a collapsed line is drawn. Its glyphs are hidden, but a glyph the typesetter swaps
    /// in when it lays the line out (a bracket's mirror image, right to left) isn't, and would show
    /// over the line the collapsed ones sit on.
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let tv = firstTextView as? TypeTextView else { return super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin) }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        for part in tv.uncollapsedRanges(in: chars) {
            let glyphs = NSIntersectionRange(glyphRange(forCharacterRange: part, actualCharacterRange: nil), glyphsToShow)
            if glyphs.length > 0 { super.drawGlyphs(forGlyphRange: glyphs, at: origin) }
        }
        tv.drawRetractingStrikes(glyphs: glyphsToShow, at: origin)
    }

    /// Nothing is underlined on a collapsed line (a misspelling there would show as a stray mark).
    override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType: NSUnderlineStyle, baselineOffset: CGFloat,
                                lineFragmentRect: NSRect, lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        if let tv = firstTextView as? TypeTextView, tv.isCollapsed(characterIndexForGlyph(at: glyphRange.location)) { return }
        super.drawUnderline(forGlyphRange: glyphRange, underlineType: underlineType, baselineOffset: baselineOffset,
                            lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange, containerOrigin: containerOrigin)
    }
}
