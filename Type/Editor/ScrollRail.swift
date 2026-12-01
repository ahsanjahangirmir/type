import AppKit
import SwiftUI

/// The scroll position of a page as the hairline rail draws it: everything in points of content,
/// with `offset` 0 at the very top (above any inset) and `content - visible` at the bottom.
struct RailMetrics: Equatable {
    var content: CGFloat
    var visible: CGFloat
    var offset: CGFloat

    static let zero = RailMetrics(content: 0, visible: 0, offset: 0)

    var scrollable: Bool { content > visible + 1 && visible > 0 }
    var maxOffset: CGFloat { max(0, content - visible) }
    /// How far down the page is scrolled, from 0 to 1.
    var progress: CGFloat { maxOffset > 0 ? min(max(offset / maxOffset, 0), 1) : 0 }

    /// The knob's top and length on a track `track` points long.
    func knob(track: CGFloat, minLength: CGFloat = 28) -> (y: CGFloat, length: CGFloat) {
        guard scrollable, track > 0 else { return (0, max(0, track)) }
        let length = min(track, max(minLength, track * visible / content))
        return (progress * (track - length), length)
    }

    /// The offset that puts the knob's top at `y`.
    func offset(forKnobY y: CGFloat, track: CGFloat, minLength: CGFloat = 28) -> CGFloat {
        let length = knob(track: track, minLength: minLength).length
        guard track > length else { return 0 }
        return min(max(y / (track - length), 0), 1) * maxOffset
    }

    /// The offset that centres the point `fraction` of the way down the content.
    func offset(centering fraction: CGFloat) -> CGFloat {
        min(max(fraction * content - visible / 2, 0), maxOffset)
    }

    /// Where a point `y` points down the content sits on the track.
    func trackY(forContentY y: CGFloat, track: CGFloat) -> CGFloat {
        content > 0 ? min(max(y / content, 0), 1) * track : 0
    }
}

/// A mark along the rail: a heading, or a search match.
struct RailMark: Identifiable, Equatable {
    let id: Int
    /// Points down the content (see `RailMetrics`).
    let y: CGFloat
    var title = ""
    var level = 0
    /// The text location the mark stands for.
    var location = 0
}

/// The page editor's scroll view. Reports the Find bar opening and closing, so the rail can mark
/// what Find is looking for.
final class EditorScrollView: NSScrollView {
    var onFindBarChange: ((Bool) -> Void)?

    override var isFindBarVisible: Bool {
        get { super.isFindBarVisible }
        set {
            let old = super.isFindBarVisible
            super.isFindBarVisible = newValue
            if old != newValue { onFindBarChange?(newValue) }
        }
    }

    /// The Find bar's search field, once the bar has been shown.
    var findField: NSSearchField? {
        func search(_ view: NSView?) -> NSSearchField? {
            guard let view else { return nil }
            if let field = view as? NSSearchField { return field }
            for sub in view.subviews { if let f = search(sub) { return f } }
            return nil
        }
        return search(findBarView)
    }
}

/// Follows the editor's scroll view for the hairline rail: where the page is, whether it is
/// moving, and where its headings and search matches fall.
@MainActor
final class EditorScrollRail: ObservableObject {
    @Published private(set) var metrics = RailMetrics.zero
    @Published private(set) var headings: [RailMark] = []
    @Published private(set) var matches: [RailMark] = []
    /// True while the page scrolls and for a moment after.
    @Published private(set) var scrolling = false

    /// Called on every scroll (the format bar steps aside while the page moves).
    var onScroll: (() -> Void)?

    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var fade: Task<Void, Never>?
    private var marksTask: Task<Void, Never>?
    private var outline: [OutlineItem] = []
    private var matchRanges: [NSRange] = []
    private var lastDocumentHeight: CGFloat = 0
    /// Marks beyond this many add nothing a reader can see.
    static let maxMatches = 400

    private var textView: TypeTextView? { scrollView?.documentView as? TypeTextView }

    func attach(_ scroll: NSScrollView) {
        guard scroll !== scrollView else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        scrollView = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        scroll.documentView?.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            },
            center.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resized() }
            },
        ]
        if let doc = scroll.documentView {
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: doc, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resized() }
            })
        }
        measure()
    }

    // MARK: Position

    private func measure() {
        guard let scroll = scrollView, let doc = scroll.documentView else { return }
        let insets = scroll.contentInsets
        let clip = scroll.contentView.bounds
        let new = RailMetrics(content: doc.frame.height + insets.top + insets.bottom, visible: clip.height, offset: clip.origin.y + insets.top)
        if new != metrics { metrics = new }
    }

    private func scrolled() {
        measure()
        if !scrolling { scrolling = true }
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.scrolling = false
        }
        onScroll?()
    }

    private func resized() {
        measure()
        // The text rewrapped: headings and matches moved.
        let height = scrollView?.documentView?.frame.height ?? 0
        if abs(height - lastDocumentHeight) >= 1 {
            lastDocumentHeight = height
            scheduleMarks()
        }
    }

    /// Scrolls so the rail's `offset` is at the top.
    func scroll(to offset: CGFloat, animated: Bool) {
        guard let scroll = scrollView else { return }
        let clip = scroll.contentView
        let target = NSPoint(x: clip.bounds.origin.x, y: min(max(offset, 0), metrics.maxOffset) - scroll.contentInsets.top)
        if animated && !Motion.reduced {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: Marks

    func setHeadings(_ outline: [OutlineItem]) {
        guard outline != self.outline else { return }
        self.outline = outline
        scheduleMarks()
    }

    func setMatches(_ ranges: [NSRange]) {
        guard ranges != matchRanges else { return }
        matchRanges = ranges
        scheduleMarks(immediately: true)
    }

    private func scheduleMarks(immediately: Bool = false) {
        marksTask?.cancel()
        marksTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            self?.placeMarks()
        }
    }

    /// Places every heading and match at its height on the page.
    func placeMarks() {
        guard let tv = textView, let scroll = scrollView else { return }
        let top = scroll.contentInsets.top
        let length = (tv.string as NSString).length
        func y(_ location: Int) -> CGFloat { tv.caretRect(at: min(max(0, location), length)).midY + top }
        let newHeadings = outline.map { RailMark(id: $0.id, y: y($0.location), title: $0.title, level: $0.level, location: $0.location) }
        let newMatches = matchRanges.prefix(Self.maxMatches).enumerated().map { RailMark(id: $0.offset, y: y($0.element.location), location: $0.element.location) }
        if newHeadings != headings { headings = newHeadings }
        if newMatches != matches { matches = newMatches }
        measure()
    }
}
