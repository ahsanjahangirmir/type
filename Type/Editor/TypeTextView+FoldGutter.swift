import AppKit

/// What folding looks like: a chevron in the left margin beside a hovered heading or list item that
/// folds, a soft "⋯ 12 lines" capsule at the end of a folded line (click it to unfold), and a ring
/// around a folded list item's bullet.
extension TypeTextView {
    /// Adds the chevron and starts following the pointer. Safe to call more than once.
    func installFoldGutter() {
        let o = outlining
        startOutlineTracking()
        if o.chevron.superview !== self {
            addSubview(o.chevron, positioned: .above, relativeTo: nil)
            o.chevron.onClick = { [weak self] in
                guard let self, let anchor = self.outlining.hoverAnchor else { return }
                self.window?.makeFirstResponder(self)
                self.toggleFold(anchor)
                self.outlining.chevron.setFolded(self.isFolded(anchor), animated: true)
            }
        }
        if o.hoverTracking == nil {
            let owner = FoldHoverOwner(textView: self)
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: owner, userInfo: nil)
            addTrackingArea(area)
            o.hoverOwner = owner
            o.hoverTracking = area
        }
    }

    // MARK: Chevron

    /// Shows the chevron for the heading or list item under `point` (view coordinates), or hides it.
    func updateFoldHover(at point: NSPoint?) {
        let o = outlining
        // While lines slide, the chevron stays as it is (the motion's end looks again).
        if point != nil, o.motion != nil { return }
        guard let point, let lm = layoutManager, let tc = textContainer, !hasMarkedText() else { return setFoldHover(nil) }
        let origin = textContainerOrigin
        // The line's band runs from the chevron in the margin to the column's right edge.
        guard point.x >= origin.x - 34, point.x <= origin.x + columnWidth + 8 else { return setFoldHover(nil) }
        let inContainer = NSPoint(x: max(0, min(point.x - origin.x, columnWidth - 1)), y: point.y - origin.y)
        let glyph = lm.glyphIndex(for: inContainer, in: tc)
        guard glyph < lm.numberOfGlyphs else { return setFoldHover(nil) }
        let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard inContainer.y >= frag.minY - 1, inContainer.y <= frag.maxY + 1 else { return setFoldHover(nil) }
        let char = lm.characterIndexForGlyph(at: glyph)
        guard !isCollapsed(char), let anchor = foldAnchor(onLineAt: char) else { return setFoldHover(nil) }
        // The line a zoom opens on doesn't fold: that would hide everything the zoom shows.
        guard anchor != o.zoom?.location else { return setFoldHover(nil) }
        setFoldHover(anchor)
    }

    func setFoldHover(_ anchor: Int?) {
        let o = outlining
        let chevron = o.chevron
        guard let anchor, let mid = lineMidY(anchor) else {
            o.hoverAnchor = nil
            chevron.show(false)
            return
        }
        let frame = foldChevronFrame(anchor, lineMid: mid)
        let moved = o.hoverAnchor != anchor
        o.hoverAnchor = anchor
        chevron.color = palette.muted
        chevron.hoverColor = palette.ink
        if chevron.frame != frame { chevron.frame = frame }
        // Folded or unfolded some other way (the keys, a capsule) while the pointer stayed: it turns.
        if moved || chevron.isFolded != isFolded(anchor) { chevron.setFolded(isFolded(anchor), animated: !moved && chevron.isShown) }
        chevron.show(true)
    }

    /// Where the chevron for the line at `anchor` sits: in the margin beside a heading, and just
    /// before a list item's bullet, number or box (clear of the bullet's hover halo), at any depth.
    /// On a line that runs right to left, mirrored: in the right margin, right of the bullet.
    func foldChevronFrame(_ anchor: Int, lineMid: CGFloat) -> NSRect {
        let size = FoldChevronView.size
        let rightToLeft = lineRunsRightToLeft(anchor)
        var center = NSPoint(x: rightToLeft ? textContainerOrigin.x + columnWidth + 20 : textContainerOrigin.x - 20, y: lineMid)
        if blockMap.itemIndex(at: anchor) != nil, let ring = foldedBulletRingRect(anchor) {
            let halo = ring.box ? ring.rect.width : BulletHaloView.haloDiameter(ring: ring.rect, room: bulletHaloRoom(anchor, ink: ring.ink))
            let offset = Self.chevronGap + FoldChevronView.inkWidth / 2
            if rightToLeft {
                let right = max(ring.rect.maxX, ring.ink.midX + halo / 2)
                center = NSPoint(x: min(bounds.width - size / 2, right + offset), y: ring.rect.midY)
            } else {
                let left = min(ring.rect.minX, ring.ink.midX - halo / 2)
                center = NSPoint(x: max(size / 2, left - offset), y: ring.rect.midY)
            }
        }
        // On the pixel grid (half points on Retina), so it centres on a ring or line that sits between points.
        let scale = window?.backingScaleFactor ?? 2
        func pixel(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        return NSRect(x: pixel(center.x - size / 2), y: pixel(center.y - size / 2), width: size, height: size)
    }

    /// The column moved (a new width): the chevron leaves the place its line was, and comes back over
    /// whatever line the pointer is on once the text has rewrapped.
    func columnMovedUnderFoldHover() {
        setFoldHover(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.outlining.motion == nil, let window = self.window, window.isKeyWindow else { return }
            let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            self.updateFoldHover(at: self.visibleRect.contains(point) ? point : nil)
        }
    }

    /// The room between a list item's chevron and its bullet's halo.
    static let chevronGap: CGFloat = 5

    /// Hides the chevron when its line folded away or no longer folds.
    func hideFoldChevronIfStale() {
        guard let anchor = outlining.hoverAnchor else { return }
        if isCollapsed(anchor) || foldAnchor(onLineAt: anchor) != anchor { setFoldHover(nil) } else { setFoldHover(anchor) }
    }

    /// The middle of the text on the line starting at `location`, in view coordinates (between baseline and cap height).
    func lineMidY(_ location: Int) -> CGFloat? {
        guard let lm = layoutManager, let s = textStorage, location < s.length else { return nil }
        let ns = s.string as NSString
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        // The first drawn character sets the size (a heading's `#` is hidden).
        var i = line.location
        while i < NSMaxRange(line) - 1, isHidden(i) || ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
        let g = lm.glyphIndexForCharacter(at: i)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let baseline = frag.minY + lm.location(forGlyphAt: g).y
        let font = (s.attribute(.font, at: i, effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: config?.fontSize ?? 16)
        return baseline - font.capHeight / 2 + textContainerOrigin.y
    }

    // MARK: Folded cue

    static let foldCapsuleFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    /// "⋯ 12 lines": how much a fold hides, counting lines with something on them.
    func foldCapsuleLabel(for hidden: NSRange) -> String {
        let text = (string as NSString).substring(with: hidden)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return "⋯  " + DocumentStats.count(max(lines, 1), "line")
    }

    /// Where the capsule for the fold at `anchor` sits, in view coordinates.
    func foldCapsuleRect(_ anchor: Int) -> NSRect? {
        guard let hidden = outlining.hidden[anchor], let lm = layoutManager, let mid = lineMidY(anchor) else { return nil }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
        var end = NSMaxRange(line)
        if end > line.location, ns.character(at: end - 1) == 10 { end -= 1 }
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: line.location, length: max(1, end - line.location)), actualCharacterRange: nil)
        let used = lm.lineFragmentUsedRect(forGlyphAt: max(glyphs.location, NSMaxRange(glyphs) - 1), effectiveRange: nil)
        let label = foldCapsuleLabel(for: hidden) as NSString
        let textWidth = label.size(withAttributes: [.font: Self.foldCapsuleFont]).width
        let width = (textWidth + 16).rounded(), height: CGFloat = 18
        // After the line's text: to its left, right to left.
        let x = lineRunsRightToLeft(anchor)
            ? max(used.minX + textContainerOrigin.x - 10 - width, textContainerOrigin.x)
            : min(used.maxX + textContainerOrigin.x + 10, textContainerOrigin.x + columnWidth - width)
        return NSRect(x: x.rounded(), y: (mid - height / 2).rounded(), width: width, height: height)
    }

    /// The capsules after folded lines and the rings around folded bullets, drawn under the text.
    func drawFoldDecorations(in visible: NSRange) {
        let o = outlining
        guard !o.hidden.isEmpty, let s = textStorage else { return }
        let ns = s.string as NSString
        let probe = NSRange(location: max(0, visible.location - 1), length: visible.length + 2)
        for (anchor, hidden) in o.hidden where NSLocationInRange(anchor, probe) || NSIntersectionRange(ns.lineRange(for: NSRange(location: anchor, length: 0)), visible).length > 0 {
            guard !isCollapsed(anchor), let rect = foldCapsuleRect(anchor) else { continue }
            let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            palette.muted.dynamicAlpha(0.13).setFill()
            pill.fill()
            let label = foldCapsuleLabel(for: hidden) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.foldCapsuleFont, .foregroundColor: palette.muted]
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            drawFoldedBulletRing(anchor)
        }
    }

    /// A subtle ring around a folded list item's bullet, number or checkbox.
    private func drawFoldedBulletRing(_ anchor: Int) {
        guard let (r, box, _) = foldedBulletRingRect(anchor) else { return }
        let radius = box ? r.height * 0.3 : r.height / 2
        let ring = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        // A soft halo rather than an outline: it says "more here" without boxing the bullet in.
        palette.accent.dynamicAlpha(0.2).setFill()
        ring.fill()
        ring.lineWidth = 1
        palette.accent.dynamicAlpha(0.35).setStroke()
        ring.stroke()
    }

    /// Where the ring around a list item's marker goes, centred on the ink of the drawn bullet
    /// or number (not on its advance, which a bullet's kerning pads); `box` for a checklist item.
    /// `ink` is the drawn marker's own bounds (the box's, for a checklist item).
    func foldedBulletRingRect(_ anchor: Int) -> (rect: NSRect, box: Bool, ink: NSRect)? {
        guard let lm = layoutManager, let s = textStorage, let config, anchor < s.length else { return nil }
        let ns = s.string as NSString
        let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
        guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) else { return nil }
        var marker = NSRange(location: line.location + m.range(at: 2).location, length: m.range(at: 2).length)
        var box = false
        if m.range(at: 3).location != NSNotFound {
            // A checklist item: its box is drawn over the middle of the hidden "[ ]".
            let task = NSRange(location: line.location + m.range(at: 3).location, length: m.range(at: 3).length)
            var found: Int?
            s.enumerateAttribute(.typeTaskBox, in: task) { v, r, stop in if v != nil { found = r.location; stop.pointee = true } }
            guard let found else { return nil }
            marker = NSRange(location: found, length: 1)
            box = true
        }
        let glyphs = lm.glyphRange(forCharacterRange: marker, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let first = lm.location(forGlyphAt: glyphs.location)
        let frag = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let font = (s.attribute(.font, at: marker.location, effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: config.fontSize)
        let x0 = frag.minX + first.x + textContainerOrigin.x
        let baseline = frag.minY + first.y + textContainerOrigin.y
        if box {
            // Around the box as it is drawn, at its size on this line (a title's box is larger).
            let drawn = checkboxRect(forCharacterAt: marker.location)
            return (drawn.insetBy(dx: -3.5, dy: -3.5), true, drawn)
        }
        // The ink of the glyphs as drawn ("•" stands in for "-", "*" or "+").
        var ink = NSRect.null
        for g in glyphs.location..<NSMaxRange(glyphs) {
            let glyph = lm.cgGlyph(at: g)
            let at = lm.location(forGlyphAt: g).x - first.x
            let bounds = font.boundingRect(forCGGlyph: glyph)
            if !bounds.isEmpty { ink = ink.union(bounds.offsetBy(dx: at, dy: 0)) }
        }
        guard !ink.isNull else { return nil }
        // Flipped view: the ink's y runs up from the baseline.
        let center = NSPoint(x: x0 + ink.midX, y: baseline - ink.midY)
        var height = font.capHeight + 5
        var width = max(height, ink.width + 9)
        // It stops short of the item's text (which starts at the paragraph's head indent, or right to
        // left, ends there).
        let textX = listTextX(at: marker.location)
        let room = textX.map { lineRunsRightToLeft(anchor) ? center.x - $0 - Self.ringClearance : $0 - Self.ringClearance - center.x } ?? .infinity
        if width / 2 > room {
            width = max(ink.width + 4, 2 * room)
            height = min(height, width)
        }
        let drawn = NSRect(x: center.x - ink.width / 2, y: center.y - ink.height / 2, width: ink.width, height: ink.height)
        return (NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height), false, drawn)
    }

    /// The least room between a bullet's ring (or halo) and the item's text.
    static let ringClearance: CGFloat = 2

    /// Where a list item's text starts (view coordinates): its paragraph's head indent, which the
    /// styler sets to the end of the marker. Right to left, where the marker ends on its left (the
    /// text's right edge).
    func listTextX(at location: Int) -> CGFloat? {
        guard let s = textStorage, location < s.length,
              let style = s.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle else { return nil }
        if lineRunsRightToLeft(location), let lm = layoutManager {
            let ns = s.string as NSString
            let line = contentLineRange(at: location)
            let textStart = blockPrefixEnd(of: line)
            guard textStart > line.location else { return nil }
            // The last character of the marker (the space after it) is drawn just right of the text.
            let g = lm.glyphIndexForCharacter(at: textStart - 1)
            guard g < lm.numberOfGlyphs, ns.length > 0 else { return nil }
            return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x + textContainerOrigin.x
        }
        return textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0) + style.headIndent
    }

    /// The most a bullet's halo may reach from its centre: short of the item's text.
    func bulletHaloRoom(_ anchor: Int, ink: NSRect) -> CGFloat {
        guard let x = listTextX(at: anchor) else { return .infinity }
        return lineRunsRightToLeft(anchor) ? ink.midX - x - Self.ringClearance : x - Self.ringClearance - ink.midX
    }

    /// Whether the line at `location` runs right to left (its bullet, number or heading mark drawn at
    /// its right): its paragraph's direction, or with Automatic, its first letter's.
    func lineRunsRightToLeft(_ location: Int) -> Bool {
        guard let s = textStorage, location < s.length else { return false }
        let ns = s.string as NSString
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        switch (s.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection ?? .natural {
        case .rightToLeft: return true
        case .leftToRight: return false
        default: return MarkdownStyler.startsRightToLeft(ns, line)
        }
    }

    /// A click on a folded line's capsule unfolds it. True when the click was handled.
    func foldCapsuleClick(at point: NSPoint) -> Bool {
        guard let anchor = foldCapsule(at: point) else { return false }
        unfold(anchor)
        return true
    }

    /// The fold whose capsule is under `point`, if any.
    func foldCapsule(at point: NSPoint) -> Int? {
        outlining.hidden.keys.first { anchor in
            !isCollapsed(anchor) && foldCapsuleRect(anchor)?.insetBy(dx: -3, dy: -3).contains(point) == true
        }
    }

    func isOverFoldCapsule(_ point: NSPoint) -> Bool { foldCapsule(at: point) != nil }

    /// The pointing hand over each capsule on screen.
    func addFoldCursorRects() {
        let visible = visibleRect
        for anchor in outlining.hidden.keys where !isCollapsed(anchor) {
            guard let rect = foldCapsuleRect(anchor), rect.intersects(visible) else { continue }
            addCursorRect(rect.insetBy(dx: -3, dy: -3), cursor: .pointingHand)
        }
    }
}

/// Receives the pointer moves for the fold chevron (a tracking area of its own, beside the text view's).
@MainActor
final class FoldHoverOwner: NSResponder {
    weak var textView: TypeTextView?

    init(textView: TypeTextView) {
        self.textView = textView
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseMoved(with event: NSEvent) {
        guard let tv = textView else { return }
        tv.updateFoldHover(at: tv.convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) { textView?.setFoldHover(nil) }
}

/// The chevron beside a heading or list item that folds: pointing down while open, turned to point
/// right while folded. It fades in and turns with a spring.
final class FoldChevronView: NSView {
    static let size: CGFloat = 18
    /// How wide the drawn "v" is.
    static let inkWidth: CGFloat = 8
    var onClick: (() -> Void)?
    var color: NSColor = .secondaryLabelColor { didSet { updateColor() } }
    var hoverColor: NSColor = .labelColor
    private let shape = CAShapeLayer()
    private var shown = false
    private var folded = false
    /// Whether it shows (or is fading in), and whether it's turned to say "folded".
    var isShown: Bool { shown }
    var isFolded: Bool { folded }
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        layer?.opacity = 0
        let s = Self.size
        shape.frame = CGRect(x: 0, y: 0, width: s, height: s)
        let path = CGMutablePath()
        // A "v" in a flipped layer: 8 wide, 4.5 tall, centred.
        path.move(to: CGPoint(x: s / 2 - 4, y: s / 2 - 2.25))
        path.addLine(to: CGPoint(x: s / 2, y: s / 2 + 2.25))
        path.addLine(to: CGPoint(x: s / 2 + 4, y: s / 2 - 2.25))
        shape.path = path
        shape.fillColor = nil
        shape.lineWidth = 1.6
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
        updateColor()
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel("Fold")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        shape.frame = bounds
    }

    private func updateColor() {
        let ink = hovering ? hoverColor : color
        effectiveAppearance.performAsCurrentDrawingAppearance { shape.strokeColor = ink.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    func show(_ visible: Bool) {
        guard visible != shown, let layer else { return }
        shown = visible
        let to: Float = visible ? 1 : 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = to
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.opacity = to
        layer.add(fade, forKey: "fade")
        if !visible { hovering = false; updateColor() }
        window?.invalidateCursorRects(for: self)
    }

    func setFolded(_ folded: Bool, animated: Bool) {
        self.folded = folded
        // Turned a quarter: from pointing down to pointing right (the layer is flipped).
        let angle: CGFloat = folded ? -.pi / 2 : 0
        let from = (shape.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? angle
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.setValue(angle, forKeyPath: "transform.rotation.z")
        CATransaction.commit()
        guard animated, from != angle else { return }
        let turn: CABasicAnimation
        if Motion.reduced {
            turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.duration = 0.12
        } else {
            let spring = CASpringAnimation(perceptualDuration: 0.32, bounce: 0.18)
            spring.keyPath = "transform.rotation.z"
            turn = spring
        }
        turn.fromValue = from
        turn.toValue = angle
        shape.add(turn, forKey: "turn")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        shown ? super.hitTest(point) : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = shown; updateColor() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateColor() }

    override func resetCursorRects() {
        if shown { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard shown else { return super.mouseDown(with: event) }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}
