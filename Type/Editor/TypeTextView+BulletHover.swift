import AppKit

/// The pointer over a bullet: a soft tinted halo blooms open behind it and the bullet swells a
/// little (a click there zooms into the item). It settles back when the pointer leaves and dips
/// while the button is down.
extension TypeTextView {
    /// Blooms the halo around the bullet of the item starting at `anchor`, or settles it (nil).
    func setBulletHover(_ anchor: Int?, animated: Bool = true) {
        let o = outlining
        let halo = o.bulletHalo
        guard let anchor, !hasMarkedText(), o.motion == nil, window != nil,
              let ring = foldedBulletRingRect(anchor), !ring.box, let s = textStorage else {
            o.bulletHoverAnchor = nil
            halo.hide(animated: animated && window != nil)
            return
        }
        if o.bulletHoverAnchor == anchor, halo.isShown { return }
        o.bulletHoverAnchor = anchor
        if halo.superview !== self { addSubview(halo, positioned: .below, relativeTo: caretOverlay) }
        // The dot takes the drawn bullet's colour (the "-" the "•" stands in for), dimmed as it is
        // drawn (focus mode dims with a temporary colour).
        let line = (string as NSString).lineRange(for: NSRange(location: anchor, length: 0))
        let bullet = attributeRuns(.typeGlyph, in: line).first { ($0.1 as? String) == "•" }?.0.location ?? anchor
        let drawn = layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: bullet, effectiveRange: nil) as? NSColor
        let ink = drawn ?? (s.attribute(.foregroundColor, at: bullet, effectiveRange: nil) as? NSColor) ?? palette.muted
        halo.show(ink: ring.ink, ring: ring.rect, room: bulletHaloRoom(anchor, ink: ring.ink), dot: ink, tint: palette.accent, animated: animated)
    }

    /// The bullet under the pointer is pressed (`down`) or let go.
    func pressBullet(_ down: Bool) {
        guard outlining.bulletHoverAnchor != nil else { return }
        outlining.bulletHalo.press(down)
    }

    /// Settles the halo at once: the text moved, scrolled or zoomed under the pointer, so the
    /// bullet it was around may be somewhere else. The next pointer move blooms it again.
    func dropBulletHover() {
        guard outlining.bulletHoverAnchor != nil || outlining.bulletHalo.isVisible else { return }
        setBulletHover(nil, animated: false)
    }
}

/// The halo and the swelling bullet, drawn over the text (the bullet underneath is covered by a
/// dot of its own colour, which can grow past it). Never takes a click: the text view handles
/// the bullet.
final class BulletHaloView: NSView {
    private let halo = CAShapeLayer()
    private let dot = CAShapeLayer()
    private(set) var isShown = false
    /// Shown, or still settling from a hide (the dot stays over the bullet until it's done).
    var isVisible: Bool { isShown || halo.opacity > 0 || dot.opacity > 0 }
    private var pressed = false
    private var tint: NSColor = .controlAccentColor
    private var dotColor: NSColor = .secondaryLabelColor
    /// Bumped by each show and hide, so a hide's late cleanup leaves a newer bloom alone.
    private var generation = 0

    static let swell: CGFloat = 1.3
    static let pressedSwell: CGFloat = 1.08
    static let pressedHalo: CGFloat = 0.86

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for l in [halo, dot] {
            l.opacity = 0
            l.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "fillColor": NSNull()]
            layer?.addSublayer(l)
        }
        setAccessibilityElement(false)
    }

    convenience init() { self.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            halo.fillColor = tint.dynamicAlpha(0.2).cgColor
            dot.fillColor = dotColor.cgColor
        }
    }

    /// The halo's diameter around a bullet ring `ring` tall: a little wider than the ring a folded
    /// item shows, so the two read as one family.
    /// Never reaching past `room` from its centre (the item's text starts beyond it).
    static func haloDiameter(ring: NSRect, room: CGFloat = .infinity) -> CGFloat {
        min((ring.height + 5).rounded(), (2 * room).rounded(.down))
    }

    /// Blooms around a bullet whose ink is `ink` (in the superview's coordinates).
    func show(ink: NSRect, ring: NSRect, room: CGFloat = .infinity, dot dotColor: NSColor, tint: NSColor, animated: Bool) {
        generation += 1
        self.tint = tint
        self.dotColor = dotColor
        let d = Self.haloDiameter(ring: ring, room: room)
        let center = NSPoint(x: ink.midX, y: ink.midY)
        frame = NSRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        let dotSize = max(ink.width, ink.height) + 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.frame = CGRect(x: 0, y: 0, width: d, height: d)
        halo.path = CGPath(ellipseIn: halo.bounds, transform: nil)
        dot.frame = CGRect(x: (d - dotSize) / 2, y: (d - dotSize) / 2, width: dotSize, height: dotSize)
        dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
        updateColors()
        CATransaction.commit()
        let wasShown = isShown
        isShown = true
        pressed = false
        let reduced = Motion.reduced
        // The dot starts exactly over the drawn bullet, so it appears without a seam and then grows.
        set(dot, opacity: 1, animated: false)
        set(halo, opacity: 1, animated: animated, duration: 0.16)
        if reduced {
            set(halo, scale: 1, animated: false)
            set(dot, scale: 1, animated: false)
            return
        }
        if !wasShown {
            set(halo, scale: 0.4, animated: false)
            set(dot, scale: 1, animated: false)
        }
        set(halo, scale: 1, animated: animated, bounce: 0.32)
        set(dot, scale: Self.swell, animated: animated, bounce: 0.4)
    }

    /// Settles back: the halo shrinks away and the bullet returns to its size.
    func hide(animated: Bool) {
        guard isShown || halo.opacity > 0 || dot.opacity > 0 else { return }
        generation += 1
        isShown = false
        pressed = false
        guard animated else {
            for l in [halo, dot] { l.removeAllAnimations(); set(l, scale: 1, animated: false); set(l, opacity: 0, animated: false) }
            return
        }
        let reduced = Motion.reduced
        set(halo, opacity: 0, animated: true, duration: 0.18)
        if !reduced { set(halo, scale: 0.6, animated: true, duration: 0.2) }
        set(dot, scale: 1, animated: !reduced, duration: 0.16)
        // The dot hides once it's back over the bullet it covers.
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduced ? 0 : 0.17)) { [weak self] in
            guard let self, self.generation == g else { return }
            self.set(self.dot, opacity: 0, animated: false)
        }
    }

    /// Dips while the button is down; springs back when it's let go.
    func press(_ down: Bool) {
        guard isShown, down != pressed else { return }
        pressed = down
        if Motion.reduced {
            set(halo, opacity: down ? 0.7 : 1, animated: true, duration: 0.1)
            return
        }
        set(halo, scale: down ? Self.pressedHalo : 1, animated: true, bounce: down ? 0 : 0.35)
        set(dot, scale: down ? Self.pressedSwell : Self.swell, animated: true, bounce: down ? 0 : 0.35)
    }

    // MARK: Layer motion

    var haloScale: CGFloat { (halo.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1 }
    var dotScale: CGFloat { (dot.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1 }
    var haloOpacity: Float { halo.opacity }
    var dotOpacity: Float { dot.opacity }

    private func set(_ l: CALayer, scale: CGFloat, animated: Bool, duration: CFTimeInterval = 0.2, bounce: CGFloat? = nil) {
        let from = (l.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat) ?? (l.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.setValue(scale, forKeyPath: "transform.scale")
        CATransaction.commit()
        guard animated, from != scale else { l.removeAnimation(forKey: "scale"); return }
        let a: CABasicAnimation
        if let bounce {
            let spring = CASpringAnimation(perceptualDuration: 0.34, bounce: bounce)
            spring.keyPath = "transform.scale"
            a = spring
        } else {
            a = CABasicAnimation(keyPath: "transform.scale")
            a.duration = duration
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        a.fromValue = from
        a.toValue = scale
        l.add(a, forKey: "scale")
    }

    private func set(_ l: CALayer, opacity: Float, animated: Bool, duration: CFTimeInterval = 0.16) {
        let from = l.presentation()?.opacity ?? l.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.opacity = opacity
        CATransaction.commit()
        guard animated, from != opacity else { l.removeAnimation(forKey: "fade"); return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = opacity
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(a, forKey: "fade")
    }
}
