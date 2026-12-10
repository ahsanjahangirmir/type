import AppKit
import SwiftUI

/// Measurements every part of a board shares.
enum BoardMetrics {
    /// Every column is this wide.
    static let columnWidth: CGFloat = 280
    /// Cards sit this far in from their column's edges; the first card lines up with the text column.
    static let columnInset: CGFloat = 12
    static let headerHeight: CGFloat = 44
    static let cardSpacing: CGFloat = 8
    static let cardRadius: CGFloat = 8
    static let cardPadding = EdgeInsets(top: 9, leading: 12, bottom: 10, trailing: 12)
    static let addRowHeight: CGFloat = 32
    static let addTileSize: CGFloat = 32
    /// A collapsed column's width, and the height it asks for.
    static let collapsedWidth: CGFloat = 44
    static let collapsedHeight: CGFloat = 150
    /// Room left clear at the right edge for the heading rail.
    static let railClearance: CGFloat = 48
    /// A board grows with its cards up to this share of the visible page; past it each column scrolls.
    static let maxShare: CGFloat = 0.6

    /// The board's height for `content` (the tallest column's cards), capped by the visible height.
    static func height(content: CGFloat, visible: CGFloat) -> CGFloat {
        let cap = max(180, (visible * maxShare).rounded())
        return min(headerHeight + content, cap).rounded()
    }

    /// A first guess at the height before the board has measured itself (so little moves when it has).
    static func estimatedHeight(of board: Board, config: EditorConfig?, visible: CGFloat) -> CGFloat {
        let font = BoardStyle(config: config).cardFont
        let inner = columnWidth - 2 * columnInset - cardPadding.leading - cardPadding.trailing
        let line = ceil(font.ascender - font.descender + font.leading) + 2
        let tallest = board.columns.map { column -> CGFloat in
            column.cards.reduce(CGFloat(0)) { sum, card in
                let width = (card.item.text as NSString).size(withAttributes: [.font: font]).width
                let lines = max(1, ceil(width / inner))
                let details = CGFloat(card.details.count) * (line * 0.9)
                return sum + lines * line + cardPadding.top + cardPadding.bottom + details + cardSpacing
            } + addRowHeight + 12
        }.max() ?? addRowHeight
        return height(content: tallest, visible: visible)
    }
}

/// The page's look, as a board needs it: fonts, colours and the config inline Markdown is drawn with.
struct BoardStyle: Equatable {
    var config: EditorConfig?

    var palette: ThemePalette { (config?.theme ?? AppSettings.shared.theme).palette }
    var fontSize: CGFloat { config?.fontSize ?? 17 }
    private func base(_ size: CGFloat) -> NSFont {
        guard let config else { return .systemFont(ofSize: size) }
        return MarkdownStyler.baseFont(choice: config.fontChoice, family: config.customFontFamily, weight: config.bodyWeight, size: size)
    }
    /// Card text (and the field that edits it): the page's font, a touch smaller.
    var cardSize: CGFloat { max(12, (fontSize * 0.88).rounded()) }
    var cardFont: NSFont { base(cardSize) }
    var detailFont: NSFont { base(max(11, (fontSize * 0.78).rounded())) }
    /// Column titles: semibold at body size.
    var titleFont: NSFont {
        let f = base(fontSize)
        return FontResolver.convert(f, bold: true, italic: false).withWeight(.semibold) ?? f
    }

    var ink: Color { Color(nsColor: palette.ink) }
    var muted: Color { Color(nsColor: palette.muted) }
    var accent: Color { Color(nsColor: palette.accent) }
    var onAccent: Color { Color(nsColor: palette.onAccent) }
    var rule: Color { Color(nsColor: palette.rule) }
    var page: Color { Color(nsColor: palette.page) }
    var tint: Color { Color(nsColor: palette.tint) }
    /// A card's fill over the page: the faintest wash of the theme's tint.
    var cardFill: Color { Color(nsColor: palette.tint).opacity(0.035) }
}

private extension NSFont {
    /// The same family at `weight`, when it has one.
    func withWeight(_ weight: NSFont.Weight) -> NSFont? {
        let traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight]
        let d = fontDescriptor.addingAttributes([.traits: traits])
        guard let f = NSFont(descriptor: d, size: pointSize), f.familyName == familyName else { return nil }
        return f
    }
}

/// The board's SwiftUI host. The click that brings the window forward only does that, as it does
/// in the text around the board: it never ticks a box, opens a card or starts a drag.
final class BoardHostingView: NSHostingView<BoardView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

/// A board drawn over its marker line: an AppKit host for the SwiftUI `BoardView`, placed and
/// sized by the text view.
final class BoardBlockView: NSView {
    weak var textView: TypeTextView?
    let controller = BoardController()
    private(set) var sourceRange = NSRange(location: 0, length: 0)
    private var hosting: BoardHostingView!
    /// True once the board has been sized; later size changes glide.
    private(set) var hasAppeared = false

    override var isFlipped: Bool { true }

    init(textView: TypeTextView) {
        self.textView = textView
        super.init(frame: .zero)
        controller.host = self
        hosting = BoardHostingView(rootView: BoardView(controller: controller))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        hosting.frame = bounds
    }

    private var wheelMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        guard window != nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.routeWheel(event) ? nil : event }
        }
    }

    /// Up-and-down scrolling over the board moves the page, unless the column under the pointer
    /// has more cards than fit (then that column scrolls). Sideways scrolling stays with the board.
    private func routeWheel(_ event: NSEvent) -> Bool {
        guard event.window === window, !isHidden, let tv = textView, let scroll = tv.enclosingScrollView else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return false }
        if controller.columnScrolls(atX: point.x, boardHeight: bounds.height) { return false }
        scroll.scrollWheel(with: event)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    func update(source: String, range: NSRange, ordinal: Int, config: EditorConfig?) {
        sourceRange = range
        controller.update(source: source, config: config)
    }

    /// The tallest column's content changed: ask the text view for the room it needs.
    func contentHeightChanged(_ content: CGFloat) {
        guard let tv = textView else { return }
        let visible = tv.enclosingScrollView?.contentView.bounds.height ?? 800
        tv.boardView(self, wantsHeight: BoardMetrics.height(content: content, visible: visible))
        if !hasAppeared {
            DispatchQueue.main.async {
                self.hasAppeared = true
                #if DEBUG
                self.controller.applyDebugPreview()
                #endif
            }
        }
    }

    // MARK: Edits (all through the page)

    func commit(old: String, new: String, action: String?) -> Bool {
        textView?.commitBoard(self, old: old, new: new, actionName: action) ?? false
    }

    func turnIntoList() { textView?.turnBoardIntoList(self) }

    func returnToText() { textView?.returnFromBoard(self) }

    /// ↑ past a column's title or ↓ past its last card: the caret goes to the text above or below.
    func leave(upward: Bool) {
        if upward { textView?.leaveBoardUpward(self) } else { textView?.returnFromBoard(self) }
    }

    /// Return in an empty last card: writing goes on below the board, on a new line when the
    /// board ends the page.
    func continueBelow() { textView?.continueAfterBoard(self) }

    /// Nothing follows the board in the page: there's no line below it to go to.
    var endsPage: Bool {
        guard let tv = textView else { return false }
        return NSMaxRange(sourceRange) >= (tv.string as NSString).length
    }

    /// Removes the board whole: marker line, list and the newline after it. Only while the page
    /// still holds this board where it was last drawn; otherwise it is drawn again from the page.
    func deleteWholeBoard() {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        guard NSMaxRange(sourceRange) <= ns.length, ns.substring(with: sourceRange) == controller.source else {
            NSSound.beep()
            tv.boardRunsStale = true
            tv.layoutBoardViews()
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.deleteLine(containing: sourceRange)
        tv.undoManager?.setActionName("Delete Board")
    }
}
