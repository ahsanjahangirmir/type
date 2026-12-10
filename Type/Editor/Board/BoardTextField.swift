import AppKit
import SwiftUI

/// The field a card or column title is edited in: plain text in the page's font that wraps onto as
/// many lines as it needs. Its keys drive the board (see `BoardController`); its own typing has its
/// own undo, and only the finished text reaches the page, as one edit.
///
/// Only one field takes the keyboard: the one for the item being edited, drawn where that item is
/// now. A field still on screen from before a change (the card's old place, as it leaves one
/// column for another, or a detail's row, as Shift-Tab makes it a card) never takes it back.
struct BoardTextField: NSViewRepresentable {
    @ObservedObject var controller: BoardController
    /// The uid of the item being edited.
    let id: Int
    /// The column (its title's uid) the field is drawn in.
    let column: Int
    /// The card (or column title) it's drawn in, by uid: the item itself, or for a detail its card.
    let place: Int
    let text: String
    let font: NSFont
    let color: NSColor
    let placeholder: String
    /// Extra room between wrapped lines: the same as the text the field stands in for.
    var lineSpacing: CGFloat = 1
    /// One line that scrolls sideways under the caret, for text shown on one line (a column's
    /// title): never more lines than the place it's drawn in has room for.
    var singleLine = false
    /// The height the field last reported, and where it reports a new one: the row holding it is
    /// drawn again, so SwiftUI measures the field again (`sizeThatFits`) as its text wraps.
    var height: CGFloat = 0
    var heightChanged: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Where the field's first line sits, from its top. The field is an AppKit view, so SwiftUI
    /// can't find its text baseline; rows give it this one, so a checkbox beside a card being
    /// edited stays level with its text, as it is when the card isn't being edited.
    static func firstBaseline(for font: NSFont) -> CGFloat { baselineMeasurer.defaultBaselineOffset(for: font) }
    private static let baselineMeasurer = NSLayoutManager()

    /// How much taller SwiftUI sets a line of `font` than TextKit does. SwiftUI's line can be a
    /// point taller (New York at 14pt, SF at 11 and 16); it draws the glyphs where TextKit does and
    /// leaves the extra below them. The field keeps it there too, as space after every line, so
    /// the words stay put and the card keeps its height as the field takes the text's place.
    static func extraLineHeight(for font: NSFont) -> CGFloat {
        let key = "\(font.fontName) \(font.pointSize)"
        if let extra = extraLineHeights[key] { return extra }
        let swiftUI = NSHostingView(rootView: Text("X").font(Font(font))).fittingSize.height
        let extra = max(0, swiftUI - ceil(baselineMeasurer.defaultLineHeight(for: font)))
        extraLineHeights[key] = extra
        return extra
    }
    private static var extraLineHeights: [String: CGFloat] = [:]

    func makeNSView(context: Context) -> BoardFieldTextView {
        let tv = BoardFieldTextView(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.focusRingType = .none
        tv.delegate = context.coordinator
        tv.field = context.coordinator
        tv.string = text
        apply(to: tv)
        context.coordinator.base = (id, text)
        context.coordinator.lastFocus = controller.focusToken
        DispatchQueue.main.async { context.coordinator.focus(tv) }
        return tv
    }

    func updateNSView(_ tv: BoardFieldTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        apply(to: tv)
        if c.base.id != id {
            // Handed another item (SwiftUI can reuse the view): show its text, not the last one's.
            c.load(text, for: id, into: tv)
        } else if text != c.base.text, tv.string == c.base.text {
            // The line changed under a field nobody has typed in: show it as it is now.
            c.load(text, for: id, into: tv)
        }
        if c.lastFocus != controller.focusToken {
            c.lastFocus = controller.focusToken
            // Asked to take the keyboard again: only the live field does, showing the line as it is.
            if c.isLive {
                c.load(text, for: id, into: tv)
                DispatchQueue.main.async { c.focus(tv) }
            }
        }
        if tv.frame.width > 0, abs(tv.fittingHeight(width: tv.frame.width) - height) > 0.5 {
            DispatchQueue.main.async { c.reportHeight(tv) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: BoardFieldTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? tv.frame.width
        return CGSize(width: width, height: tv.fittingHeight(width: width))
    }

    private func apply(to tv: BoardFieldTextView) {
        if tv.font != font { tv.font = font }
        tv.textColor = color
        tv.insertionPointColor = controller.style.palette.caret
        tv.placeholder = placeholder
        tv.placeholderColor = controller.style.palette.muted.withAlphaComponent(0.6)
        tv.singleLine = singleLine
        let extra = Self.extraLineHeight(for: font)
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing + extra
        tv.lineSpacing = lineSpacing
        tv.extraLineHeight = extra
        if tv.defaultParagraphStyle?.lineSpacing != p.lineSpacing, let storage = tv.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: storage.length))
        }
        tv.defaultParagraphStyle = p
        tv.typingAttributes = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        tv.selectedTextAttributes = [.backgroundColor: controller.style.palette.selection]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BoardTextField
        var lastFocus = 0
        /// Set once a key command has written the text, so losing focus after it writes nothing.
        var handled = false
        /// Asked to take the keyboard before it was in a window: it does when it gets there.
        var pendingFocus = false
        /// The line the field's text was loaded for, and that text. The field writes back only while
        /// the line still holds it: never over another line, or over a change made under it.
        var base: (id: Int, text: String) = (0, "")
        let undo = UndoManager()

        init(_ parent: BoardTextField) { self.parent = parent }

        private var controller: BoardController { parent.controller }
        private var line: Int? { controller.board?.item(withID: parent.id)?.line }

        /// Whether this is the field for the item being edited, where that item is now.
        var isLive: Bool {
            controller.editingID == parent.id && controller.shownColumnID(of: parent.id) == parent.column
                && controller.placeID(of: parent.id) == parent.place
        }

        /// Whether the field's text still belongs to the line it edits (see `base`).
        private func isCurrent(_ line: Int) -> Bool {
            base.id == parent.id && controller.board?.item(atLine: line)?.text == base.text
        }

        /// Shows `text` for the item `id`, with no undo left from what the field held before (undoing
        /// that typing here would apply it to this item's text).
        func load(_ text: String, for id: Int, into tv: NSTextView) {
            if tv.string != text {
                tv.string = text
                undo.removeAllActions()
            }
            base = (id, text)
        }

        /// After a command that wrote the text and kept the field, the line holds what it shows.
        private func rebase() {
            guard let item = controller.board?.item(withID: parent.id) else { return }
            base = (parent.id, item.text)
        }

        func focus(_ tv: BoardFieldTextView) {
            guard isLive else { pendingFocus = false; return }
            guard let window = tv.window else { pendingFocus = true; return }
            pendingFocus = false
            handled = false
            if window.firstResponder !== tv { window.makeFirstResponder(tv) }
            let length = (tv.string as NSString).length
            let caret: Int
            switch controller.editingCaret {
            case .start: caret = 0
            case .end: caret = length
            case .offset(let n): caret = min(max(0, n), length)
            case .point(let p): caret = tv.characterIndex(near: p)
            }
            tv.setSelectedRange(NSRange(location: caret, length: 0))
        }

        /// The field arrived in a window: it takes the keyboard if it was asked to meanwhile.
        func movedToWindow(_ tv: BoardFieldTextView) {
            guard pendingFocus, tv.window != nil else { return }
            focus(tv)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? BoardFieldTextView else { return }
            // The card grows (or shrinks) with its text.
            reportHeight(tv)
        }

        func reportHeight(_ tv: BoardFieldTextView) {
            let h = tv.fittingHeight(width: tv.frame.width > 0 ? tv.frame.width : 200)
            if abs(h - parent.height) > 0.5 { parent.heightChanged(h) }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !handled, let tv = notification.object as? NSTextView, let line else { return }
            handled = true
            // A field left over from before an undo or a move may hold another line's text: then
            // it writes nothing.
            controller.fieldDidEnd(text: isCurrent(line) ? tv.string : nil, line: line, id: parent.id)
        }

        func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            // One line per card: pasted line breaks become spaces.
            guard let text, text.contains(where: \.isNewline) else { return true }
            tv.insertText(text.components(separatedBy: .newlines).joined(separator: " "), replacementRange: range)
            return false
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let line else { return false }
            guard isCurrent(line) else {
                // Showing another line's text: show this one's instead; the key goes on that.
                if let item = controller.board?.item(atLine: line) { load(item.text, for: parent.id, into: tv) }
                NSSound.beep()
                return true
            }
            let text = tv.string
            let sel = tv.selectedRange()
            let length = (text as NSString).length
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                handled = true
                controller.returnKey(text: text, line: line, caret: sel.length == 0 ? sel.location : nil)
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), #selector(NSResponder.insertLineBreak(_:)):
                return true
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                handled = true
                controller.tab(text: text, line: line, out: selector == #selector(NSResponder.insertBacktab(_:)))
            case #selector(NSResponder.deleteBackward(_:)):
                guard sel.length == 0, sel.location == 0 else { return false }
                handled = true
                let done = length == 0 ? controller.deleteEmpty(line: line) : controller.joinWithPrevious(text: text, line: line)
                if !done { handled = false; return false }
            case #selector(NSResponder.deleteForward(_:)):
                guard sel.length == 0, sel.location == length, length > 0 else { return false }
                handled = true
                if !controller.joinWithNext(text: text, line: line) { handled = false; return false }
            case #selector(NSResponder.moveUp(_:)):
                guard (tv as? BoardFieldTextView)?.caretOnFirstLine ?? true else { return false }
                handled = true
                controller.step(text: text, line: line, by: -1, x: (tv as? BoardFieldTextView)?.caretX)
            case #selector(NSResponder.moveDown(_:)):
                guard (tv as? BoardFieldTextView)?.caretOnLastLine ?? true else { return false }
                handled = true
                controller.step(text: text, line: line, by: 1, x: (tv as? BoardFieldTextView)?.caretX)
            case #selector(NSResponder.moveLeft(_:)):
                guard sel.length == 0, sel.location == 0 else { return false }
                handled = true
                controller.sideways(text: text, line: line, by: -1)
            case #selector(NSResponder.moveRight(_:)):
                guard sel.length == 0, sel.location == length else { return false }
                handled = true
                controller.sideways(text: text, line: line, by: 1)
            case #selector(NSResponder.cancelOperation(_:)):
                handled = true
                controller.escape(text: text, line: line)
            default:
                return false
            }
            keepIfStill(tv)
            return true
        }

        /// The command kept this field (nothing moved): let it write again later.
        private func keepIfStill(_ tv: NSTextView) {
            if controller.editingID == parent.id, tv.window?.firstResponder === tv {
                handled = false
                rebase()
            }
        }

        /// ⌥⌘ with an arrow moves the card (taken before the menus see it).
        func moveKey(_ event: NSEvent, in tv: NSTextView) -> Bool {
            guard let line else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains([.option, .command]), !flags.contains(.shift), !flags.contains(.control) else { return false }
            let (dx, dy): (Int, Int)
            switch event.keyCode {
            case 126: (dx, dy) = (0, -1)
            case 125: (dx, dy) = (0, 1)
            case 123: (dx, dy) = (-1, 0)
            case 124: (dx, dy) = (1, 0)
            default: return false
            }
            guard isCurrent(line) else { NSSound.beep(); return true }
            handled = true
            controller.moveCard(text: tv.string, line: line, dx: dx, dy: dy)
            keepIfStill(tv)
            return true
        }

        // MARK: Undo

        /// Undo and Redo take back the field's own typing first, then the page's edits.
        func performUndo(redo: Bool, in tv: NSTextView) {
            if redo ? undo.canRedo : undo.canUndo {
                if redo { undo.redo() } else { undo.undo() }
                return
            }
            guard let line, isCurrent(line) else { NSSound.beep(); return }
            // What's typed and not yet undone is the page's first: commit it as its own step.
            handled = true
            controller.commitText(tv.string, forLine: line)
            controller.pageUndo(redo: redo)
            keepIfStill(tv)
        }

        func validateUndo(_ item: NSMenuItem, redo: Bool) -> Bool {
            if redo ? undo.canRedo : undo.canUndo {
                item.title = redo ? undo.redoMenuItemTitle : undo.undoMenuItemTitle
                return true
            }
            let page = controller.host?.textView?.undoManager
            item.title = (redo ? page?.redoMenuItemTitle : page?.undoMenuItemTitle) ?? (redo ? "Redo" : "Undo")
            return redo ? page?.canRedo == true : page?.canUndo == true
        }
    }
}

/// The text view inside `BoardTextField`.
final class BoardFieldTextView: NSTextView {
    weak var field: BoardTextField.Coordinator?
    var lineSpacing: CGFloat = 1
    /// See `BoardTextField.extraLineHeight(for:)`.
    var extraLineHeight: CGFloat = 0
    /// See `BoardTextField.singleLine`. The text runs on past the field's width, and the field
    /// shows the stretch of it the caret is in: the text slides along under it, as a text field's does.
    var singleLine = false {
        didSet {
            guard singleLine != oldValue, let tc = textContainer else { return }
            tc.widthTracksTextView = !singleLine
            if singleLine { tc.size = NSSize(width: 1_000_000, height: 1_000_000) }
            clipsToBounds = singleLine
            keepCaretInView()
        }
    }
    /// How far a single line's text has slid left.
    private var slide: CGFloat = 0

    override var textContainerOrigin: NSPoint {
        let o = super.textContainerOrigin
        return NSPoint(x: o.x - slide, y: o.y)
    }
    var placeholder = ""
    var placeholderColor = NSColor.placeholderTextColor

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let field, MainActor.assumeIsolated({ field.moveKey(event, in: self) }) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let field { MainActor.assumeIsolated { field.movedToWindow(self) } }
    }

    @objc func undo(_ sender: Any?) {
        if let field { MainActor.assumeIsolated { field.performUndo(redo: false, in: self) } }
    }

    @objc func redo(_ sender: Any?) {
        if let field { MainActor.assumeIsolated { field.performUndo(redo: true, in: self) } }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) {
            guard let field else { return false }
            let redo = item.action == #selector(redo(_:))
            return MainActor.assumeIsolated { field.validateUndo(item, redo: redo) }
        }
        return super.validateMenuItem(item)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        (placeholder as NSString).draw(at: .zero, withAttributes: [.font: font, .foregroundColor: placeholderColor])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        keepCaretInView()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        keepCaretInView()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        keepCaretInView()
    }

    /// One line: slides the text along so the caret stays in the field (and no further than its
    /// end needs).
    private func keepCaretInView() {
        guard singleLine, let lm = layoutManager, let tc = textContainer, bounds.width > 0 else { return }
        lm.ensureLayout(for: tc)
        let width = bounds.width
        let x = caretX
        var origin = slide
        if x > origin + width - 1 { origin = x - width + 1 }
        if x < origin { origin = x }
        origin = max(0, min(origin, ceil(lm.usedRect(for: tc).width) + 1 - width)).rounded()
        guard origin != slide else { return }
        slide = origin
        invalidateTextContainerOrigin()
        needsDisplay = true
    }

    /// The height the text needs at `width`: the height of the text it stands in for, so the card
    /// keeps its size as the field takes the text's place. Measured apart from the field's own
    /// layout, which follows the field's frame: a new field (no frame yet) measures right too.
    func fittingHeight(width: CGFloat) -> CGFloat {
        guard let font else { return 20 }
        let (storage, lm, tc) = Self.measurer
        tc.size = NSSize(width: singleLine ? 1_000_000 : max(1, width), height: .greatestFiniteMagnitude)
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing + extraLineHeight
        // Empty, it's as tall as a line (as its placeholder, and the card's " ", are).
        storage.setAttributedString(NSAttributedString(string: string.isEmpty ? " " : string, attributes: [.font: font, .paragraphStyle: p]))
        lm.ensureLayout(for: tc)
        // TextKit leaves no space after the last line; SwiftUI's line keeps its extra below it.
        return ceil(max(ceil(lm.defaultLineHeight(for: font)), lm.usedRect(for: tc).height)) + extraLineHeight
    }

    private static let measurer: (NSTextStorage, NSLayoutManager, NSTextContainer) = {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: .zero)
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        return (storage, lm, tc)
    }()

    /// The caret position nearest `point` (in the field's own space, as the text was drawn).
    func characterIndex(near point: CGPoint) -> Int {
        let length = (string as NSString).length
        guard let lm = layoutManager, let tc = textContainer, length > 0 else { return length }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let p = CGPoint(x: max(0, point.x), y: min(max(0, point.y), max(0, used.maxY - 1)))
        var fraction: CGFloat = 0
        let i = lm.characterIndex(for: p, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
        return min(length, fraction > 0.5 ? i + 1 : i)
    }

    /// How far across its line the caret is.
    var caretX: CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        let length = (string as NSString).length
        let loc = min(selectedRange().location, length)
        guard length > 0 else { return 0 }
        if loc == length {
            let g = lm.glyphIndexForCharacter(at: length - 1)
            return lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX
        }
        let g = lm.glyphIndexForCharacter(at: loc)
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x
    }

    private var caretFragment: (rect: NSRect, all: NSRect)? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let used = lm.usedRect(for: tc)
        let loc = selectedRange().location
        let length = (string as NSString).length
        guard length > 0 else { return nil }
        let g = lm.glyphIndexForCharacter(at: min(loc, length - 1))
        var rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        if loc == length, lm.extraLineFragmentRect.height > 0 { rect = lm.extraLineFragmentRect }
        return (rect, used)
    }

    var caretOnFirstLine: Bool {
        guard let f = caretFragment else { return true }
        return f.rect.minY <= f.all.minY + 0.5
    }

    var caretOnLastLine: Bool {
        guard let f = caretFragment else { return true }
        return f.rect.maxY >= f.all.maxY - 0.5
    }
}
