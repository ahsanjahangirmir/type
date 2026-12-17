import AppKit
import QuartzCore

/// An inline image block drawn over its (hidden) Markdown line: rounded
/// corners, a soft shadow, and glass resize handles on hover.
final class ImageBlockView: NSView {
    weak var textView: TypeTextView?
    private(set) var spec: ImageSpec?
    private(set) var sourceRange = NSRange(location: 0, length: 0)

    private let imageLayer = CALayer()
    private let ringLayer = CALayer()
    private let edgeHandle = ImageBlockView.makeHandle()
    private let cornerHandle = ImageBlockView.makeHandle()
    private let sizeBadge = ImageBlockView.makeBadge()
    private let placeholder = NSView()
    private let placeholderLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { updateChrome() } }
    var isSelected = false { didSet { if isSelected != oldValue { updateChrome() } } }

    private enum Drag { case none, edge, corner }
    private var drag: Drag = .none
    private var dragStart: NSPoint = .zero
    private var startWidth: CGFloat = 0
    private var aspect: CGFloat = 1
    private static let radius: CGFloat = 12

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.14
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        imageLayer.cornerRadius = Self.radius
        imageLayer.cornerCurve = .continuous
        imageLayer.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.borderWidth = 0.5
        layer?.addSublayer(imageLayer)

        ringLayer.cornerRadius = Self.radius + 3
        ringLayer.cornerCurve = .continuous
        ringLayer.borderWidth = 3
        ringLayer.opacity = 0
        layer?.addSublayer(ringLayer)

        configurePlaceholder()
        addSubview(placeholder)
        for v in [edgeHandle, cornerHandle, sizeBadge] {
            v.isHidden = true
            addSubview(v)
        }
        toolTip = nil
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// False until `configure` runs again after `invalidateConfiguration`.
    private(set) var isConfigured = false
    func invalidateConfiguration() { isConfigured = false }

    func configure(image: NSImage?, spec: ImageSpec, range: NSRange) {
        isConfigured = true
        self.spec = spec
        sourceRange = range
        let fileName = ((spec.path.removingPercentEncoding ?? spec.path) as NSString).lastPathComponent
        if let image {
            if shownImage !== image {
                shownImage = image
                aspect = image.size.width > 0 ? image.size.height / image.size.width : 1
                show(image, from: textView?.resolveImageURL(spec.path))
            }
        } else {
            // Views are reused for different images: never keep showing a previous one.
            shownImage = nil
            setContents(nil)
            placeholderLabel.stringValue = fileName
        }
        placeholder.isHidden = image != nil
        updateChrome()
        toolTip = spec.alt.isEmpty ? nil : spec.alt
        let label = spec.alt.isEmpty ? fileName : spec.alt
        setAccessibilityLabel(image == nil ? "Missing image: \(label)" : label)
    }

    /// The image this view shows (or is decoding to show).
    private var shownImage: NSImage?

    /// Shows the decoded bitmap for `url` when it's ready, else a soft tint that the
    /// image fades into once decoded in the background (never decoding while scrolling).
    private func show(_ image: NSImage, from url: URL?) {
        guard let url else { return setContents(image) }
        if let decoded = ImageCache.shared.decodedImage(at: url) { return setContents(decoded) }
        setContents(nil)
        ImageCache.shared.decode(at: url) { [weak self] decoded in
            guard let self, self.shownImage === image else { return }
            if !Motion.reduced {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.2
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.imageLayer.add(fade, forKey: "appear")
            }
            self.setContents(decoded ?? image)
        }
    }

    private func setContents(_ contents: Any?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = contents
        CATransaction.commit()
        updateChrome()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        placeholder.frame = bounds
        ringLayer.frame = bounds.insetBy(dx: -4, dy: -4)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
        CATransaction.commit()
        let hw: CGFloat = 8, hh = min(56, bounds.height * 0.35)
        edgeHandle.frame = NSRect(x: bounds.maxX - hw - 6, y: bounds.midY - hh / 2, width: hw, height: hh)
        cornerHandle.frame = NSRect(x: bounds.maxX - 22, y: bounds.maxY - 22, width: 16, height: 16)
        sizeBadge.frame = NSRect(x: bounds.minX + 10, y: bounds.minY + 10, width: 96, height: 24)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
    }

    /// Redraws the outline and selection ring (after a hover, selection, appearance or theme change).
    func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = AppSettings.shared.theme.palette
            imageLayer.borderColor = palette.rule.cgColor
            imageLayer.backgroundColor = imageLayer.contents == nil ? NSColor.secondaryLabelColor.withAlphaComponent(0.08).cgColor : nil
            ringLayer.borderColor = palette.accent.dynamicAlpha(0.85).cgColor
        }
        fade(ringLayer, visible: isSelected)
        let showHandles = (hovering || isSelected) && drag == .none || drag != .none
        fade(edgeHandle, visible: showHandles)
        fade(cornerHandle, visible: showHandles)
        fade(sizeBadge, visible: drag != .none)
    }

    // MARK: Chrome motion

    /// Fades the selection ring in or out (a quick fade, also with Reduce Motion).
    private func fade(_ layer: CALayer, visible: Bool) {
        let target: Float = visible ? 1 : 0
        guard layer.opacity != target else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        guard window != nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = target
        fade.duration = visible ? 0.16 : 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "fade")
    }

    /// Fades hover chrome in or out, hiding it once gone so it never takes a click.
    private func fade(_ view: NSView, visible: Bool) {
        if visible {
            guard view.isHidden || view.alphaValue < 1 else { return }
            if view.isHidden {
                view.alphaValue = 0
                view.isHidden = false
            }
            guard window != nil else { view.alphaValue = 1; return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.animator().alphaValue = 1
            }
        } else {
            guard !view.isHidden else { return }
            guard window != nil else { view.isHidden = true; return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.animator().alphaValue = 0
            }, completionHandler: { [weak view] in
                if let view, view.alphaValue == 0 { view.isHidden = true }
            })
        }
    }

    // MARK: Hover & cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // The pointer follows the regions a press acts on: resize arrows over the handles, the arrow
    // over the image (a click selects it, so not the text's I-beam).
    override func cursorUpdate(with event: NSEvent) { cursor(at: convert(event.locationInWindow, from: nil)).set() }

    override func mouseMoved(with event: NSEvent) {
        guard drag == .none else { return }
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    func cursor(at p: NSPoint) -> NSCursor {
        switch dragRegion(at: p) {
        case .corner: .frameResize(position: .bottomRight, directions: .all)
        case .edge: .frameResize(position: .right, directions: .all)
        case .none: .arrow
        }
    }

    private func dragRegion(at p: NSPoint) -> Drag {
        if cornerHandle.frame.insetBy(dx: -6, dy: -6).contains(p) { return .corner }
        if edgeHandle.frame.insetBy(dx: -8, dy: -8).contains(p) { return .edge }
        return .none
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        drag = dragRegion(at: convert(event.locationInWindow, from: nil))

        if drag == .none {
            if event.clickCount == 2, let spec, let url = textView?.resolveImageURL(spec.path) {
                NSWorkspace.shared.open(url)
                return
            }
            textView?.selectImage(self)
            return
        }
        dragStart = event.locationInWindow
        startWidth = bounds.width
        updateChrome()
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != .none, let tv = textView else { return }
        // The side the image keeps to is its own (its page's, or its list's when nested), not the view's.
        let rtl = spec?.rightToLeft ?? false
        var dx = event.locationInWindow.x - dragStart.x
        if rtl { dx = -dx }
        if drag == .corner {
            // Corner drags follow whichever axis moved more, preserving aspect.
            let dy = -(event.locationInWindow.y - dragStart.y)
            if abs(dy / max(aspect, 0.01)) > abs(dx) { dx = dy / max(aspect, 0.01) }
        }
        let width = min(max(80, startWidth + dx), tv.columnWidth - (spec?.inset ?? 0)).rounded()
        let newSize = NSSize(width: width, height: (width * aspect).rounded())
        var f = frame
        if rtl { f.origin.x = f.maxX - newSize.width }
        f.size = newSize
        frame = f
        (sizeBadge.contentView as? NSTextField)?.stringValue = "\(Int(newSize.width)) × \(Int(newSize.height))"
        updateChrome()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != .none else { return }
        drag = .none
        updateChrome()
        if abs(bounds.width - startWidth) >= 1, let spec { textView?.commitImageWidth(Int(bounds.width), spec: spec, range: sourceRange) }
    }

    /// Copy the original image even after its layer has switched to a decoded CGImage.
    func copyImage(to pasteboard: NSPasteboard) {
        guard let shownImage else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([shownImage])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let spec, let tv = textView else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Actual Size") { tv.commitImageWidth(nil, spec: spec, range: self.sourceRange) })
        menu.addItem(ClosureMenuItem(title: "Fit Width") { tv.commitImageWidth(Int(tv.columnWidth - spec.inset), spec: spec, range: self.sourceRange) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Copy Image") {
            self.copyImage(to: .general)
        })
        if let url = tv.resolveImageURL(spec.path) {
            menu.addItem(ClosureMenuItem(title: "Open in Preview") { NSWorkspace.shared.open(url) })
            menu.addItem(ClosureMenuItem(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Delete Image") { tv.deleteImage(range: self.sourceRange) })
        return menu
    }

    // MARK: Chrome factories

    /// What stands in for an image whose file can't be found: a symbol and the file name.
    private func configurePlaceholder() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 28, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        placeholderLabel.font = .systemFont(ofSize: 12)
        placeholderLabel.textColor = .secondaryLabelColor
        placeholderLabel.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [icon, placeholderLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        placeholder.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: placeholder.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: placeholder.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: placeholder.leadingAnchor, constant: 12),
        ])
        placeholder.isHidden = true
    }

    private static func makeHandle() -> NSGlassEffectView {
        let v = NSGlassEffectView()
        v.cornerRadius = 8
        v.tintColor = NSColor.white.withAlphaComponent(0.25)
        return v
    }

    private static func makeBadge() -> NSGlassEffectView {
        let v = NSGlassEffectView()
        v.cornerRadius = 12
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        v.contentView = label
        return v
    }
}
