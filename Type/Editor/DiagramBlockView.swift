import AppKit
import QuartzCore

/// A Mermaid diagram drawn over its (hidden) fence: centred in the text column, vector-sharp,
/// with a glass Edit button that fades in on hover. Before the first render it shows a quiet
/// placeholder; for code Mermaid can't read, a calm note with the first line of the error.
final class DiagramBlockView: NSView {
    weak var textView: TypeTextView?
    private(set) var spec: DiagramSpec?
    private(set) var style: DiagramStyle?
    /// What is shown: the last diagram drawn for this code, or why there isn't one.
    private(set) var result: DiagramResult?

    private var front = DiagramCanvas()
    private var back = DiagramCanvas()
    private let ringLayer = CALayer()
    private let placeholder = DiagramNote()
    private let editButton = DiagramBlockView.makeEditButton()
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { if hovering != oldValue { updateChrome() } } }
    var isSelected = false { didSet { if isSelected != oldValue { updateChrome() } } }
    /// The render this view waits for, so a late one for older code is ignored.
    private var pending: (code: String, style: DiagramStyle)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for canvas in [back, front] { addSubview(canvas) }
        back.alphaValue = 0
        ringLayer.cornerRadius = 12
        ringLayer.cornerCurve = .continuous
        ringLayer.borderWidth = 2
        ringLayer.opacity = 0
        layer?.addSublayer(ringLayer)
        addSubview(placeholder)
        placeholder.isHidden = true
        placeholder.onEdit = { [weak self] in self?.edit() }
        addSubview(editButton)
        editButton.isHidden = true
        (editButton.contentView as? NSButton)?.target = self
        (editButton.contentView as? NSButton)?.action = #selector(editPressed)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Content

    /// Shows `spec` drawn in `style`, rendering it if it hasn't been drawn yet. A new render
    /// crossfades over the old one; the old one stays until the new one is ready.
    func configure(spec: DiagramSpec, style: DiagramStyle) {
        let changed = spec.code != self.spec?.code || style != self.style
        self.spec = spec
        self.style = style
        guard changed else { return }
        let renderer = DiagramRenderer.shared
        if let hit = renderer.cached(spec.code, style: style) {
            show(hit, animated: result != nil)
            return
        }
        if result == nil { showPlaceholder() }
        pending = (spec.code, style)
        Task { @MainActor [weak self] in
            let r = await renderer.render(spec.code, style: style)
            guard let self, let pending = self.pending, pending.code == spec.code, pending.style == style else { return }
            self.pending = nil
            self.show(r, animated: true)
            self.textView?.diagramDidRender(spec.code)
        }
    }

    private func show(_ r: DiagramResult, animated: Bool) {
        pending = nil
        result = r
        switch r {
        case .diagram(let d):
            placeholder.isHidden = true
            crossfade(to: d.image, animated: animated)
            setAccessibilityLabel("Diagram")
        case .failure(let e):
            crossfade(to: nil, animated: animated)
            placeholder.show(error: e.summary)
            placeholder.isHidden = false
            setAccessibilityLabel("Diagram that can’t be drawn: \(e.summary)")
        }
        updateChrome()
    }

    private func showPlaceholder() {
        placeholder.show(error: nil)
        placeholder.isHidden = false
        updateChrome()
    }

    /// Puts `image` in front, fading the previous drawing out underneath (a plain swap with no window).
    private func crossfade(to image: NSImage?, animated: Bool) {
        swap(&front, &back)
        front.image = image
        front.frame = bounds
        addSubview(front, positioned: .above, relativeTo: back)
        guard animated, window != nil else {
            front.alphaValue = 1
            back.alphaValue = 0
            back.image = nil
            return
        }
        front.alphaValue = 0
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.reduced ? 0.12 : 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            front.animator().alphaValue = 1
            back.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.back.alphaValue == 0 else { return }
            self.back.image = nil
        })
    }

    /// The diagram as an image (for Copy Image), if it has been drawn.
    var diagram: RenderedDiagram? { result?.diagram }

    // MARK: Layout & chrome

    override func layout() {
        super.layout()
        front.frame = bounds
        back.frame = bounds
        placeholder.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.frame = bounds.insetBy(dx: -8, dy: -8)
        CATransaction.commit()
        let size = editButton.fittingSize
        let w = max(54, size.width), h: CGFloat = 26
        editButton.frame = NSRect(x: bounds.maxX - w - 6, y: max(-4, bounds.minY + 2), width: w, height: h)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
        // The theme's Light or Dark colors may have changed: draw again in the new ones.
        textView?.scheduleImageLayout(textChanged: false)
    }

    func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = AppSettings.shared.theme.palette
            ringLayer.borderColor = palette.accent.dynamicAlpha(0.7).cgColor
            placeholder.updateColors(palette)
        }
        fade(ringLayer, visible: isSelected)
        // An error already shows its own Edit button.
        fade(editButton, visible: (hovering || isSelected) && result?.error == nil && spec != nil)
    }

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

    private func fade(_ view: NSView, visible: Bool) {
        if visible {
            guard view.isHidden || view.alphaValue < 1 else { return }
            if view.isHidden { view.alphaValue = 0; view.isHidden = false }
            guard window != nil else { view.alphaValue = 1; return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.animator().alphaValue = 1
            }
        } else {
            guard !view.isHidden else { return }
            guard window != nil else { view.isHidden = true; return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.animator().alphaValue = 0
            }, completionHandler: { [weak view] in
                if let view, view.alphaValue == 0 { view.isHidden = true }
            })
        }
    }

    #if DEBUG
    /// Shows the hover chrome without a pointer (screenshots).
    func showHoverForPreview() { hovering = true }
    #endif

    // MARK: Hover & mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// The arrow over the diagram (a click selects it; it isn't text), the hand over its Edit button.
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return edit() }
        textView?.selectDiagram(self)
    }

    @objc private func editPressed() { edit() }

    private func edit() {
        guard let spec else { return }
        textView?.editDiagram(block: spec.block)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let spec, let tv = textView else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Edit Diagram…") { tv.editDiagram(block: spec.block) })
        let copy = ClosureMenuItem(title: "Copy Image") { [weak self] in self?.copyImage() }
        copy.isEnabled = diagram != nil
        menu.autoenablesItems = false
        menu.addItem(copy)
        menu.addItem(ClosureMenuItem(title: "Show Code") { tv.toggleDiagramCode(block: spec.block) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Delete") { tv.deleteDiagram(block: spec.block) })
        return menu
    }

    /// Puts the diagram on the pasteboard as vector PDF and as a sharp bitmap.
    func copyImage(to pb: NSPasteboard = .general) {
        guard let d = diagram else { return }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(d.pdf, forType: .pdf)
        if let png = d.png(scale: 3) { item.setData(png, forType: .png) }
        pb.writeObjects([item])
    }

    // MARK: Factories

    private static func makeEditButton() -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.cornerRadius = 13
        let button = PointingHandButton(title: "Edit", target: nil, action: nil)
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.contentTintColor = .labelColor
        button.setAccessibilityLabel("Edit Diagram")
        glass.contentView = button
        return glass
    }
}

/// Draws a diagram's vector image, fitted and centred, so it stays sharp at any size.
final class DiagramCanvas: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

/// The quiet panel shown before a diagram is drawn, or instead of one Mermaid can't read.
final class DiagramNote: NSView {
    var onEdit: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let button = PointingHandButton(title: "Edit", target: nil, action: nil)
    private let glass = NSGlassEffectView()
    private let stack = NSStackView()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        icon.symbolConfiguration = .init(pointSize: 15, weight: .light)
        label.font = .systemFont(ofSize: 12.5)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 2
        label.alignment = .center
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.target = self
        button.action = #selector(editPressed)
        glass.cornerRadius = 13
        glass.contentView = button
        glass.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([glass.widthAnchor.constraint(equalToConstant: 58), glass.heightAnchor.constraint(equalToConstant: 26)])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setViews([icon, label, glass], in: .center)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func editPressed() { onEdit?() }

    /// `error` nil: the quiet "being drawn" state.
    func show(error: String?) {
        if let error {
            icon.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
            label.stringValue = error
            label.isHidden = false
            glass.isHidden = false
        } else {
            icon.image = NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: nil)
            label.isHidden = true
            glass.isHidden = true
        }
    }

    func updateColors(_ palette: ThemePalette) {
        layer?.backgroundColor = palette.code.dynamicAlpha(0.7).cgColor
        layer?.borderColor = palette.rule.dynamicAlpha(0.6).cgColor
        icon.contentTintColor = palette.muted
        label.textColor = palette.muted
        button.contentTintColor = palette.ink
    }
}

/// A button in Type's own chrome over the page: the pointing hand over it, as over the SwiftUI ones.
final class PointingHandButton: NSButton {
    private var cursorArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        cursorArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        (isEnabled ? NSCursor.pointingHand : .arrow).set()
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
