import AppKit

/// The motion of folding, zooming and moving blocks. TextKit can't animate layout, so the page is
/// drawn to bitmaps before and after the change; slices of those slide and fade in a layer over the
/// text, and are taken away once the real text is where they end. Under Reduce Motion, a quick crossfade.
extension TypeTextView {
    // MARK: Fold

    /// Folding closes like a drawer: the text below slides up over the hidden lines as they fade.
    /// Unfolding runs it the other way.
    func animateFold(at anchor: Int, closing: Bool, change: () -> Void) {
        // A fold still sliding (⌥⌘← held down): this one starts from what shows, not from where that one ends.
        let running = closing ? runningFoldMotion(visibleRect) : nil
        finishOutlineMotion()
        let ns = string as NSString
        let keepChevron = outlining.hoverAnchor == anchor
        guard anchor < ns.length, !isCollapsed(anchor), !Motion.reduced,
              let hidden = closing ? blockMap.foldRange(at: anchor) : outlining.hidden[anchor] else { return crossfade(change, keepingChevron: keepChevron) }
        let vis = visibleRect
        let line = lineBand(ns.lineRange(for: NSRange(location: anchor, length: 0)))
        guard line.minY >= vis.minY, line.maxY < vis.maxY - 4 else { return crossfade(change, keepingChevron: keepChevron) }
        let scrollY = vis.minY
        let follower = NSMaxRange(hidden)
        let beforeY = lineTop(at: follower)
        // Bands on device pixels: a slice that starts between pixels is resampled, and its text would
        // shift by a fraction of a pixel as the motion starts and jump back as it ends.
        let scale = window?.backingScaleFactor ?? 2
        func pixel(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        // When the text after this fold is still sliding into place, it slides on from where it shows.
        var carry: CGFloat = 0
        var shown: CGImage?
        if let running, running.rect == vis, beforeY - vis.minY >= running.slideTop - 0.5 {
            shown = running.image
            carry = running.remaining   // as it shows: between pixels, like the band it takes over from
        }
        guard let before = shown ?? motionSnapshot(vis) else { return crossfade(change, keepingChevron: keepChevron) }
        change()
        guard visibleRect.minY == scrollY, let after = motionSnapshot(vis) else { return showCrossfade(before, from: vis) }
        let travel = pixel(abs(beforeY - lineTop(at: follower)))
        // The chevron of the line folding stays (and turns) over the motion; any other would be left behind.
        let overlay = beginMotion(vis, keepingChevron: keepChevron)
        let h = vis.height
        let top = pixel(line.minY - vis.minY), y0 = pixel(line.maxY - vis.minY)
        overlay.cover(top: top, height: h - top, color: pageColor)
        // The folded line itself: its capsule fades in (or out).
        let oldLine = overlay.slice(before, top: top, height: y0 - top)
        let newLine = overlay.slice(after, top: top, height: y0 - top)
        overlay.fade(oldLine, from: 1, to: 0, duration: 0.2)
        overlay.fade(newLine, from: 0, to: 1, duration: 0.2)
        let spring = OutlineMotionView.spring(0.3)
        if closing {
            let going = overlay.slice(before, top: y0, height: max(0, min(pixel(travel + carry), h - y0)))
            overlay.fade(going, from: 1, to: 0, duration: 0.18)
            let below = overlay.slice(after, top: y0, height: h - y0, background: pageColor)
            overlay.slide(below, fromTop: y0 + travel + carry, toTop: y0, spring: spring)
            overlay.sliding = (below, y0)
        } else {
            let coming = overlay.slice(after, top: y0, height: min(travel, h - y0))
            overlay.fade(coming, from: 0, to: 1, duration: 0.26, delay: 0.04)
            let below = overlay.slice(before, top: y0, height: h - y0, background: pageColor)
            overlay.slide(below, fromTop: y0, toTop: y0 + travel, spring: spring)
            overlay.sliding = (below, y0 + travel)
        }
        overlay.finish(after: spring.settlingDuration + 0.02)
    }

    // MARK: Zoom

    /// Zooming: the section whose heading starts at `anchor` glides to its new place while the rest of
    /// the page fades away (or back in).
    func animateZoom(carrying anchor: Int, change: () -> Void) {
        finishOutlineMotion()
        let map = blockMap
        guard !Motion.reduced, let target = zoomTarget(at: anchor, map: map), !isCollapsed(anchor) || outlining.zoom != nil else { return crossfade(change) }
        let vis = visibleRect
        guard let before = motionSnapshot(vis) else { return change() }
        let end = NSMaxRange(target.range)
        let oldTop = lineTop(at: anchor), oldBottom = min(lineTop(at: end), vis.maxY)
        change()
        let vis2 = visibleRect
        guard let after = motionSnapshot(vis2) else { return showCrossfade(before, from: vis) }
        let newTop = lineTop(at: anchor), newBottom = min(lineTop(at: end), vis2.maxY)
        let overlay = beginMotion(vis2)
        let h = vis2.height
        overlay.cover(top: 0, height: h, color: pageColor)
        // Old screen positions are kept (the overlay sits where the window shows).
        let a = max(0, oldTop - vis.minY), b = max(a, min(h, oldBottom - vis.minY))
        let c = max(0, newTop - vis2.minY), d = max(c, min(h, newBottom - vis2.minY))
        for (top, bottom) in [(0, a), (b, h)] where bottom - top > 0.5 {
            overlay.fade(overlay.slice(before, top: top, height: bottom - top), from: 1, to: 0, duration: 0.2)
        }
        for (top, bottom) in [(0, c), (d, h)] where bottom - top > 0.5 {
            overlay.fade(overlay.slice(after, top: top, height: bottom - top), from: 0, to: 1, duration: 0.24, delay: 0.12)
        }
        let spring = OutlineMotionView.spring(0.42)
        let travel = (newTop - vis2.minY) - (oldTop - vis.minY)
        if b - a > 0.5 {
            let carried = overlay.slice(before, top: a, height: b - a)
            overlay.slide(carried, fromTop: a, toTop: a + travel, spring: spring)
            overlay.fade(carried, from: 1, to: 0, duration: 0.14, delay: spring.settlingDuration * 0.55)
        }
        if d - c > 0.5 {
            overlay.fade(overlay.slice(after, top: c, height: d - c), from: 0, to: 1, duration: 0.14, delay: spring.settlingDuration * 0.55)
        }
        overlay.finish(after: spring.settlingDuration * 0.55 + 0.16)
    }

    // MARK: Move

    /// The moved blocks slide to their place while their neighbour slides the other way; then a soft
    /// accent wash over the moved blocks fades. Under Reduce Motion, only the wash.
    func animateMove(_ move: BlockMover.Move, change: () -> Void) {
        finishOutlineMotion()
        let vis = visibleRect
        let oldMoved = band(move.oldMoved), oldOther = band(move.oldNeighbour)
        let before = Motion.reduced || window == nil ? nil : motionSnapshot(vis)
        change()
        var moved = band(move.moved)
        // Keep the moved blocks on screen.
        if let scroll = enclosingScrollView, !visibleRect.insetBy(dx: 0, dy: 8).contains(NSRect(x: moved.minX, y: moved.minY, width: 1, height: min(moved.height, visibleRect.height - 80))) {
            let clip = scroll.contentView
            var y = clip.bounds.origin.y
            if moved.minY < visibleRect.minY + scroll.contentInsets.top + 12 { y = moved.minY - scroll.contentInsets.top - 40 }
            else { y = moved.maxY - clip.bounds.height + 60 }
            clip.setBoundsOrigin(NSPoint(x: 0, y: max(-scroll.contentInsets.top, min(y, frame.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
            moved = band(move.moved)
        }
        let other = band(move.neighbour)
        if let before, window != nil {
            let vis2 = visibleRect
            let overlay = beginMotion(vis2)
            let region = oldMoved.union(oldOther).union(moved).union(other)
            let pad = ((config?.fontSize ?? 16) * 0.35).rounded()
            overlay.cover(top: region.minY - vis2.minY, height: region.height + pad, color: pageColor)
            let spring = OutlineMotionView.spring(0.34)
            // Glyphs reach a little below their line (descenders): each slice takes that with it.
            let descent = ((config?.fontSize ?? 16) * 0.35).rounded()
            for (from, to) in [(oldOther, other), (oldMoved, moved)] {
                let shown = NSRect(x: from.minX, y: from.minY, width: from.width, height: from.height + descent).intersection(vis)
                guard !shown.isNull, shown.height > 0 else { continue }
                let slice = overlay.slice(before, top: shown.minY - vis.minY, height: shown.height)
                overlay.slide(slice, fromTop: shown.minY - vis2.minY, toTop: shown.minY - vis2.minY + (to.minY - from.minY), spring: spring)
            }
            overlay.finish(after: spring.settlingDuration)
            wash(moved, delay: 0.12)
        } else {
            wash(moved, delay: 0)
        }
    }

    /// At the top or bottom nothing moves: the block nudges toward the edge and settles back.
    func bumpBlock(at selection: NSRange, direction: BlockMover.Direction) {
        finishOutlineMotion()
        guard !Motion.reduced, window != nil else { return }
        let map = blockMap
        let loc = min(selection.location, max(0, (string as NSString).length - 1))
        let range = map.itemIndex(containing: loc).map { map.items[$0].range }
            ?? map.blocks(folded: outlining.folds).first { NSLocationInRange(loc, $0.range) }?.range
        guard let range else { return }
        let vis = visibleRect
        let rect = band(range).intersection(vis)
        guard !rect.isNull, rect.height > 0, let before = motionSnapshot(vis) else { return }
        let overlay = beginMotion(vis)
        let top = rect.minY - vis.minY
        overlay.cover(top: top - 6, height: rect.height + 12, color: pageColor)
        let slice = overlay.slice(before, top: top, height: rect.height)
        overlay.nudge(slice, by: direction == .up ? -5 : 5)
        overlay.finish(after: 0.3)
    }

    // MARK: Crossfade

    /// Reduce Motion (or a change too large to slide): the page as it was fades into the page as it is.
    func crossfade(_ change: () -> Void, keepingChevron: Bool = false) {
        finishOutlineMotion()
        guard window != nil else { return change() }
        let vis = visibleRect
        let before = motionSnapshot(vis)
        change()
        if let before { showCrossfade(before, from: vis, keepingChevron: keepingChevron) }
    }

    private func showCrossfade(_ before: CGImage, from vis: NSRect, keepingChevron: Bool = false) {
        let overlay = beginMotion(visibleRect, keepingChevron: keepingChevron)
        let cover = overlay.cover(top: 0, height: overlay.bounds.height, color: pageColor)
        let old = overlay.slice(before, top: 0, height: min(vis.height, overlay.bounds.height))
        let duration = Motion.reduced ? 0.15 : 0.2
        overlay.fade(cover, from: 1, to: 0, duration: duration)
        overlay.fade(old, from: 1, to: 0, duration: duration)
        overlay.finish(after: duration)
    }

    // MARK: Pieces

    /// Takes away a running animation at once (the text under it is already final).
    func finishOutlineMotion() {
        guard let motion = outlining.motion else { return caretOverlay.isHidden = false }
        motion.removeFromSuperview()
        outlining.motion = nil
        caretOverlay.isHidden = false
        // The pointer may rest over another line now: its chevron shows without waiting for a move.
        if let window, window.isKeyWindow {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            updateFoldHover(at: visibleRect.contains(point) ? point : nil)
        }
    }

    private func beginMotion(_ rect: NSRect, keepingChevron: Bool = false) -> OutlineMotionView {
        let view = OutlineMotionView(frame: rect)
        view.onFinish = { [weak self, weak view] in
            guard let self, let view, self.outlining.motion === view else { return }
            self.finishOutlineMotion()
        }
        if !keepingChevron { setFoldHover(nil) }
        if outlining.chevron.superview === self {
            addSubview(view, positioned: .below, relativeTo: outlining.chevron)
        } else {
            addSubview(view, positioned: .above, relativeTo: nil)
        }
        outlining.motion = view
        caretOverlay.isHidden = true
        return view
    }

    /// The page drawn in `rect`, without the caret, the chevron, a bullet's halo or a running animation.
    private func motionSnapshot(_ rect: NSRect) -> CGImage? {
        guard rect.width > 0, rect.height > 0, window != nil else { return nil }
        dropBulletHover()
        layoutManager?.ensureLayout(forBoundingRect: rect, in: textContainer!)
        let caretHidden = caretOverlay.isHidden, chevronHidden = outlining.chevron.isHidden
        caretOverlay.isHidden = true
        outlining.chevron.isHidden = true
        defer { caretOverlay.isHidden = caretHidden; outlining.chevron.isHidden = chevronHidden }
        guard let rep = bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        cacheDisplay(in: rect, to: rep)
        return rep.cgImage
    }

    /// A fold's motion still running over `rect`: what shows now (the text with the motion's layers as
    /// they are this moment), how far its sliding band still has to go (down is positive), and the top
    /// that band ends at (from the top of `rect`).
    private func runningFoldMotion(_ rect: NSRect) -> (rect: NSRect, image: CGImage, remaining: CGFloat, slideTop: CGFloat)? {
        guard let motion = outlining.motion, motion.frame == rect, let sliding = motion.sliding, let root = motion.layer,
              let presented = root.presentation(), let slid = sliding.layer.presentation() else { return nil }
        motion.isHidden = true
        let text = motionSnapshot(rect)
        motion.isHidden = false
        guard let text, let ctx = CGContext(data: nil, width: text.width, height: text.height, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(text, in: CGRect(x: 0, y: 0, width: text.width, height: text.height))
        ctx.scaleBy(x: CGFloat(text.width) / rect.width, y: CGFloat(text.height) / rect.height)
        presented.render(in: ctx)
        guard let image = ctx.makeImage() else { return nil }
        return (rect, image, sliding.layer.position.y - slid.position.y, sliding.toTop)
    }

    private var pageColor: CGColor {
        var color = palette.page.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = palette.page.cgColor }
        return color
    }

    /// The top of the line holding `location`, in view coordinates (the end of the text past the last line).
    private func lineTop(at location: Int) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        if location >= (string as NSString).length {
            lm.ensureLayout(for: tc)
            return lm.usedRect(for: tc).maxY + textContainerOrigin.y
        }
        let g = lm.glyphIndexForCharacter(at: location)
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + textContainerOrigin.y
    }

    /// The full-width band the lines of `range` take, in view coordinates.
    private func band(_ range: NSRange) -> NSRect {
        guard let lm = layoutManager, range.length > 0 else { return .null }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var union = NSRect.null
        lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            if rect.height > 0 { union = union.union(rect) }
        }
        guard !union.isNull else { return .null }
        return NSRect(x: 0, y: union.minY + textContainerOrigin.y, width: bounds.width, height: union.height)
    }

    private func lineBand(_ line: NSRange) -> NSRect {
        var r = line
        if r.length > 1, (string as NSString).character(at: NSMaxRange(r) - 1) == 10 { r.length -= 1 }
        return band(r)
    }

    /// A soft accent wash over `rect` that fades out.
    private func wash(_ rect: NSRect, delay: CFTimeInterval) {
        guard !rect.isNull, window != nil else { return }
        let view = OutlineWashView(frame: NSRect(x: textContainerOrigin.x - 8, y: rect.minY - 2, width: columnWidth + 16, height: rect.height + 4))
        var color = palette.accent.withAlphaComponent(0.13).cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = palette.accent.withAlphaComponent(0.13).cgColor }
        addSubview(view, positioned: .above, relativeTo: nil)
        view.run(color: color, delay: delay)
    }
}

/// The layer the motion is drawn in, over the text. Positions are given from its top.
final class OutlineMotionView: NSView {
    var onFinish: (() -> Void)?
    /// A fold's band of text sliding to its place, and the top it ends at.
    var sliding: (layer: CALayer, toTop: CGFloat)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func spring(_ duration: CFTimeInterval, bounce: CGFloat = 0) -> CASpringAnimation {
        CASpringAnimation(perceptualDuration: duration, bounce: bounce)
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// A layer frame for a band `top` points down, `height` tall (the root layer's origin is at the bottom),
    /// its edges on the pixel grid: a slice there shows its pixels as they were drawn, so the last frame
    /// is the page itself and nothing shifts or sharpens when the real text takes over.
    private func frame(top: CGFloat, height: CGFloat) -> CGRect {
        // (A band with no lines laid out comes as infinite: nothing to show.)
        guard top.isFinite, height.isFinite else { return .zero }
        let t = (top * scale).rounded() / scale, b = ((top + height) * scale).rounded() / scale
        return CGRect(x: 0, y: bounds.height - b, width: bounds.width, height: b - t)
    }

    @discardableResult
    func cover(top: CGFloat, height: CGFloat, color: CGColor) -> CALayer {
        let l = CALayer()
        l.frame = frame(top: top, height: height)
        l.backgroundColor = color
        layer?.addSublayer(l)
        return l
    }

    /// The band of `image` (a snapshot of this view's whole rect) `top` points down and `height` tall, placed where it was.
    func slice(_ image: CGImage, top: CGFloat, height: CGFloat, background: CGColor? = nil) -> CALayer {
        let l = CALayer()
        l.frame = frame(top: top, height: height)
        l.contentsScale = scale
        let px = CGFloat(image.width) / max(bounds.width, 1)
        let crop = CGRect(x: 0, y: (top * px).rounded(), width: CGFloat(image.width), height: ((top + height) * px).rounded() - (top * px).rounded())
        l.contents = image.cropping(to: crop)
        l.contentsGravity = .resize
        l.backgroundColor = background
        layer?.addSublayer(l)
        return l
    }

    func slide(_ l: CALayer, fromTop: CGFloat, toTop: CGFloat, spring: CASpringAnimation) {
        guard fromTop.isFinite, toTop.isFinite else { l.isHidden = true; return }
        let h = l.bounds.height
        let from = frame(top: fromTop, height: h), to = frame(top: toTop, height: h)
        let a = spring.copy() as! CASpringAnimation
        a.keyPath = "position.y"
        a.fromValue = from.midY
        a.toValue = to.midY
        a.duration = a.settlingDuration
        l.position.y = to.midY
        l.add(a, forKey: "slide")
    }

    func fade(_ l: CALayer, from: Float, to: Float, duration: CFTimeInterval, delay: CFTimeInterval = 0) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.beginTime = delay > 0 ? CACurrentMediaTime() + delay : 0
        a.fillMode = .backwards
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.opacity = to
        l.add(a, forKey: "fade")
    }

    func nudge(_ l: CALayer, by offset: CGFloat) {
        let a = CAKeyframeAnimation(keyPath: "position.y")
        let y = l.position.y
        a.values = [y, y - offset, y]
        a.keyTimes = [0, 0.35, 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)]
        a.duration = 0.28
        l.add(a, forKey: "nudge")
    }

    func finish(after delay: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.onFinish?() }
    }
}

/// A soft accent wash that fades away by itself.
final class OutlineWashView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func run(color: CGColor, delay: CFTimeInterval) {
        guard let layer else { return removeFromSuperview() }
        layer.backgroundColor = color
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.6
        fade.beginTime = CACurrentMediaTime() + delay
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.opacity = 0
        layer.add(fade, forKey: "wash")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.62) { [weak self] in self?.removeFromSuperview() }
    }
}
