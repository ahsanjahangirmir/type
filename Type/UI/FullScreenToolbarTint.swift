import AppKit
import SwiftUI

/// In full screen AppKit moves the toolbar into a window of its own, which slides down with the menu
/// bar, and draws a strip of system material and a divider behind it. That strip takes its tint from
/// the desktop, not from the page, and no SwiftUI or AppKit setting reaches it (`toolbarBackground`,
/// `scrollEdgeEffectHidden` and friends only change the window's own titlebar).
///
/// While the window is in full screen this hides that material and divider and paints the page's
/// colour behind the toolbar instead, fading out at its lower edge, so the toolbar looks as it does in
/// a window: its buttons floating over the page. Everything it changes is put back as the window
/// leaves full screen (AppKit then moves the same titlebar views back into the window). If AppKit's
/// views are ever arranged differently, nothing is found and the strip is left as the system draws it.
@MainActor
final class FullScreenToolbarTint {
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    /// The toolbar's full-screen window being watched (it moves as it slides in and out).
    private weak var barWindow: NSWindow?
    private var barObservers: [NSObjectProtocol] = []
    /// What was changed, to put back.
    private var hidden: [Weak<NSView>] = []
    private var clearedLayers: [(layer: Weak<CALayer>, color: CGColor?)] = []
    private var bands: [Weak<ToolbarBandView>] = []

    var color: NSColor {
        didSet { if color != oldValue { bands.forEach { $0.value?.color = color } } }
    }

    init(window: NSWindow, color: NSColor) {
        self.window = window
        self.color = color
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.apply() }
            },
            center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restore() }
            },
        ]
        if window.styleMask.contains(.fullScreen) { apply() }
    }

    deinit {
        let center = NotificationCenter.default
        (observers + barObservers).forEach { center.removeObserver($0) }
    }

    func isTinting(_ window: NSWindow) -> Bool { self.window === window }

    /// The window AppKit shows the toolbar in while `window` is in full screen.
    static func toolbarWindow(of window: NSWindow) -> NSWindow? {
        NSApp.windows.first { $0.parent === window && className($0).contains("ToolbarFullScreen") }
    }

    private static func className(_ object: AnyObject) -> String { NSStringFromClass(type(of: object)) }

    /// Tints the toolbar's full-screen window (again: AppKit rebuilds parts of it as it reveals it,
    /// and when the sidebar or the toolbar's items change).
    func apply() {
        guard let window, window.styleMask.contains(.fullScreen), let bar = Self.toolbarWindow(of: window),
              let root = bar.contentView else { return }
        watch(bar)
        tint(root)
    }

    /// Hides the material and divider behind each part of the toolbar under `root` and paints the band.
    func tint(_ root: NSView) {
        for background in Self.descendants(of: root, named: "NSTitlebarBackgroundView") {
            for view in background.subviews {
                let name = Self.className(view)
                if name == "NSScrollPocket" || name == "NSTitlebarSeparatorView" { hide(view) }
            }
            if let layer = background.layer, layer.backgroundColor != nil {
                clearedLayers.append((Weak(layer), layer.backgroundColor))
                layer.backgroundColor = nil
            }
            if !background.subviews.contains(where: { $0 is ToolbarBandView }) {
                let band = ToolbarBandView(frame: background.bounds)
                band.autoresizingMask = [.width, .height]
                band.color = color
                background.addSubview(band, positioned: .below, relativeTo: nil)
                bands.append(Weak(band))
            }
        }
    }

    /// Puts back everything `apply` changed.
    func restore() {
        for view in hidden { view.value?.isHidden = false }
        for (layer, color) in clearedLayers { layer.value?.backgroundColor = color }
        for band in bands { band.value?.removeFromSuperview() }
        hidden = []
        clearedLayers = []
        bands = []
        let center = NotificationCenter.default
        barObservers.forEach { center.removeObserver($0) }
        barObservers = []
        barWindow = nil
    }

    private func hide(_ view: NSView) {
        guard !view.isHidden else { return }
        view.isHidden = true
        hidden.append(Weak(view))
    }

    /// Applies again whenever the toolbar's window moves or resizes (it slides in from above the screen).
    private func watch(_ bar: NSWindow) {
        guard barWindow !== bar else { return }
        let center = NotificationCenter.default
        barObservers.forEach { center.removeObserver($0) }
        barWindow = bar
        barObservers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            center.addObserver(forName: name, object: bar, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.apply() }
            }
        }
    }

    private static func descendants(of view: NSView, named name: String) -> [NSView] {
        var found: [NSView] = []
        for sub in view.subviews {
            if className(sub) == name { found.append(sub) } else { found += descendants(of: sub, named: name) }
        }
        return found
    }

    private struct Weak<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }
}

/// The page's colour behind the full-screen toolbar: solid behind the title and buttons, easing out
/// over the strip's lower edge, as the toolbar's fade does in a window.
final class ToolbarBandView: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }

    /// How much of the strip, from its lower edge, fades out.
    static let fade: CGFloat = 12

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let fade = min(Self.fade, bounds.height)
        color.setFill()
        NSRect(x: bounds.minX, y: bounds.minY + fade, width: bounds.width, height: bounds.height - fade).fill()
        let stops: [(CGFloat, CGFloat)] = [(1, 0), (0.82, 0.3), (0.42, 0.6), (0.12, 0.85), (0, 1)]
        let gradient = NSGradient(colors: stops.map { color.withAlphaComponent($0.0) },
                                  atLocations: stops.map(\.1), colorSpace: .sRGB)
        // From the solid part down to the strip's lower edge (this view isn't flipped).
        gradient?.draw(from: NSPoint(x: 0, y: bounds.minY + fade), to: NSPoint(x: 0, y: bounds.minY), options: [])
    }
}

/// Keeps a `FullScreenToolbarTint` on the window this sits in, with the page's colour.
struct FullScreenToolbarTinter: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> TintHost { TintHost() }

    func updateNSView(_ view: TintHost, context: Context) {
        view.color = color
    }

    final class TintHost: NSView {
        var color: NSColor = .clear { didSet { tint?.color = color } }
        private var tint: FullScreenToolbarTint?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, tint?.isTinting(window) != true else {
                if window == nil { tint?.restore(); tint = nil }
                return
            }
            tint?.restore()
            tint = FullScreenToolbarTint(window: window, color: color)
        }
    }
}
