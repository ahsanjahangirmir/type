import AppKit
import SwiftUI

/// The field a card or column title is edited in: plain text in the page's font that wraps onto as
/// many lines as it needs. Its keys drive the board (see `BoardController`); its own typing has its
/// own undo, and only the finished text reaches the page, as one edit.
struct BoardTextField: NSViewRepresentable {
    @ObservedObject var controller: BoardController
    /// The id of the line being edited.
    let id: Int
    let text: String
    let font: NSFont
    let color: NSColor
    let placeholder: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Where the field's first line sits, from its top. The field is an AppKit view, so SwiftUI
    /// can't find its text baseline; rows give it this one, so a checkbox beside a card being
    /// edited stays level with its text, as it is when the card isn't being edited.
    static func firstBaseline(for font: NSFont) -> CGFloat { baselineMeasurer.defaultBaselineOffset(for: font) }
    private static let baselineMeasurer = NSLayoutManager()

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
        let refocus = c.lastFocus != controller.focusToken
        if refocus || c.base.id != id {
            // Focused again, or handed another line (SwiftUI can reuse the view after an undo or a
            // move): the field shows that line's text, not what it held for the last one.
            c.lastFocus = controller.focusToken
            c.load(text, for: id, into: tv)
            if refocus { DispatchQueue.main.async { c.focus(tv) } }
        } else if text != c.base.text, tv.string == c.base.text {
            // The line changed under a field nobody has typed in: show it as it is now.
            c.load(text, for: id, into: tv)
        }
        c.measure(tv)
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
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 1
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
        /// The line the field's text was loaded for, and that text. The field writes back only while
        /// the line still holds it: never over another line, or over a change made under it.
        var base: (id: Int, text: String) = (0, "")
        private let undo = UndoManager()

        init(_ parent: BoardTextField) { self.parent = parent }

        private var controller: BoardController { parent.controller }
        private var line: Int? { controller.line(ofID: parent.id) }

        /// Whether the field's text still belongs to the line it edits (see `base`).
        private func isCurrent(_ line: Int) -> Bool {
            base.id == parent.id && controller.board?.item(atLine: line)?.text == base.text
        }

        /// Shows `text` for the line `id`, with no undo left from what the field held before (undoing
        /// that typing here would apply it to this line's text).
        func load(_ text: String, for id: Int, into tv: NSTextView) {
            if tv.string != text {
                tv.string = text
                undo.removeAllActions()
            }
            base = (id, text)
        }

        /// After a command that wrote the text and kept the field, the line holds what it shows.
        private func rebase() {
            guard let line, let item = controller.board?.item(atLine: line) else { return }
            base = (parent.id, item.text)
        }

        func focus(_ tv: BoardFieldTextView) {
            guard let window = tv.window else { return }
            handled = false
            window.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: controller.editingCaret == .start ? 0 : end, length: 0))
            measure(tv)
        }

        func measure(_ tv: BoardFieldTextView) {
            let h = tv.fittingHeight(width: tv.frame.width > 0 ? tv.frame.width : 200)
            if abs(parent.height - h) > 0.5 { DispatchQueue.main.async { self.parent.height = h } }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? BoardFieldTextView else { return }
            measure(tv)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !handled, let tv = notification.object as? NSTextView, let line else { return }
            handled = true
            // A field left over from before an undo or a move holds another line's text: it goes
            // quietly rather than writing that text here.
            guard isCurrent(line) else {
                if controller.editingID == parent.id { controller.endEditing() }
                return
            }
            controller.fieldDidEnd(text: tv.string, line: line)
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
                controller.returnKey(text: text, line: line)
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), #selector(NSResponder.insertLineBreak(_:)):
                return true
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                handled = true
                controller.tab(text: text, line: line, out: selector == #selector(NSResponder.insertBacktab(_:)))
            case #selector(NSResponder.deleteBackward(_:)):
                guard length == 0 else { return false }
                handled = true
                if !controller.deleteEmpty(line: line) { handled = false; return false }
            case #selector(NSResponder.moveUp(_:)):
                guard (tv as? BoardFieldTextView)?.caretOnFirstLine ?? true else { return false }
                handled = true
                controller.step(text: text, line: line, by: -1)
            case #selector(NSResponder.moveDown(_:)):
                guard (tv as? BoardFieldTextView)?.caretOnLastLine ?? true else { return false }
                handled = true
                controller.step(text: text, line: line, by: 1)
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
            // The command kept this field (nothing moved): let it write again later.
            if controller.editingID == parent.id, tv.window?.firstResponder === tv {
                handled = false
                rebase()
            }
            return true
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
            if controller.editingID == parent.id, tv.window?.firstResponder === tv {
                handled = false
                rebase()
            }
            return true
        }
    }
}

/// The text view inside `BoardTextField`.
final class BoardFieldTextView: NSTextView {
    weak var field: BoardTextField.Coordinator?
    var placeholder = ""
    var placeholderColor = NSColor.placeholderTextColor

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let field, MainActor.assumeIsolated({ field.moveKey(event, in: self) }) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        (placeholder as NSString).draw(at: .zero, withAttributes: [.font: font, .foregroundColor: placeholderColor])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    /// The height the text needs at `width`.
    func fittingHeight(width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer, let font else { return 20 }
        if abs(tc.size.width - width) > 0.5 { tc.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let line = ceil(lm.defaultLineHeight(for: font)) + 1
        return max(line, ceil(lm.usedRect(for: tc).height))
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
