import SwiftUI
import AppKit

/// The diagram editor's code field: plain monospaced text with quiet line numbers in a gutter.
/// It takes focus when it appears, so pasting works at once. Esc cancels, ⌘Return is Done.
struct DiagramCodeView: NSViewRepresentable {
    @Binding var code: String
    var errorLine: Int?
    var ink: NSColor
    var muted: NSColor
    var accent: NSColor
    var onCancel: () -> Void
    var onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        let tv = DiagramCodeTextView(frame: .zero)
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.lineFragmentPadding = 0
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.inlinePredictionType = .no
        tv.font = DiagramCodeTextView.codeFont
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.18
        tv.defaultParagraphStyle = p
        tv.typingAttributes = [.font: DiagramCodeTextView.codeFont, .paragraphStyle: p, .foregroundColor: ink]
        tv.string = code
        tv.textStorage?.setAttributes(tv.typingAttributes, range: NSRange(location: 0, length: (code as NSString).length))
        tv.delegate = context.coordinator
        tv.onCancel = onCancel
        tv.onDone = onDone
        tv.setAccessibilityLabel("Diagram code")
        scroll.documentView = tv
        apply(to: tv)
        DispatchQueue.main.async { [weak tv] in
            guard let tv else { return }
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? DiagramCodeTextView else { return }
        tv.onCancel = onCancel
        tv.onDone = onDone
        if tv.string != code {
            // A starter chip filled the field: replace it as one undoable edit.
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            if tv.shouldChangeText(in: all, replacementString: code) {
                tv.replaceCharacters(in: all, with: code)
                tv.didChangeText()
            }
            tv.setSelectedRange(NSRange(location: (code as NSString).length, length: 0))
        }
        apply(to: tv)
    }

    private func apply(to tv: DiagramCodeTextView) {
        tv.textColor = ink
        tv.insertionPointColor = accent
        tv.gutterColor = muted
        tv.errorColor = accent
        tv.selectedTextAttributes = [.backgroundColor: accent.withAlphaComponent(0.2)]
        if tv.errorLine != errorLine { tv.errorLine = errorLine }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DiagramCodeView
        init(_ parent: DiagramCodeView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.code = tv.string
        }
    }
}

/// A plain-text view that draws line numbers in its own left margin.
final class DiagramCodeTextView: NSTextView {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let gutter: CGFloat = 40
    static let inset = NSSize(width: 14, height: 14)

    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?
    var gutterColor: NSColor = .tertiaryLabelColor { didSet { needsDisplay = true } }
    var errorColor: NSColor = .systemOrange
    /// 1-based line to mark in the gutter.
    var errorLine: Int? { didSet { needsDisplay = true } }

    override var textContainerOrigin: NSPoint { NSPoint(x: Self.gutter, y: Self.inset.height) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let width = max(40, newSize.width - Self.gutter - Self.inset.width)
        if let container = textContainer, abs(container.size.width - width) >= 0.5 {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
    }

    override func layout() {
        super.layout()
        if let scroll = enclosingScrollView, let lm = layoutManager, let tc = textContainer {
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + Self.inset.height * 2
            let height = max(scroll.contentSize.height, used)
            if abs(frame.height - height) >= 0.5 { setFrameSize(NSSize(width: frame.width, height: height)) }
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command), event.keyCode == 36 || event.keyCode == 76 {
            onDone?()
            return
        }
        super.keyDown(with: event)
    }

    /// Tab indents with spaces, as Mermaid code is written.
    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer else { return }
        let ns = string as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: gutterColor.withAlphaComponent(0.75),
        ]
        let origin = textContainerOrigin
        func number(_ n: Int, at y: CGFloat, height: CGFloat) {
            let isError = n == errorLine
            var a = attrs
            if isError {
                a[.foregroundColor] = errorColor
                a[.font] = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            }
            let s = NSAttributedString(string: "\(n)", attributes: a)
            let size = s.size()
            let baselineY = y + (height - size.height) / 2
            s.draw(at: NSPoint(x: Self.gutter - 12 - size.width, y: baselineY))
            if isError {
                errorColor.withAlphaComponent(0.85).setFill()
                NSBezierPath(ovalIn: NSRect(x: 6, y: y + height / 2 - 2.5, width: 5, height: 5)).fill()
            }
        }
        guard ns.length > 0 else { return number(1, at: origin.y, height: lm.defaultLineHeight(for: Self.codeFont) * 1.18) }
        let visible = NSRect(x: 0, y: rect.minY - origin.y, width: tc.size.width, height: rect.height)
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Line number of the first visible line.
        var line = 1
        ns.enumerateSubstrings(in: NSRange(location: 0, length: chars.location), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        if chars.location > 0, ns.character(at: chars.location - 1) != 10 { line -= 1 }
        var index = chars.location
        while index < NSMaxRange(chars) || (index == ns.length && index == chars.location) {
            let paragraph = ns.lineRange(for: NSRange(location: index, length: 0))
            if paragraph.location == index || index == chars.location {
                let g = lm.glyphIndexForCharacter(at: min(paragraph.location, ns.length - 1))
                let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                if paragraph.location == index { number(line, at: frag.minY + origin.y, height: frag.height) }
            }
            line += 1
            index = NSMaxRange(paragraph)
            if paragraph.length == 0 { break }
        }
        // The empty line after a final newline.
        if NSMaxRange(chars) >= ns.length, ns.character(at: ns.length - 1) == 10 {
            let frag = lm.extraLineFragmentRect
            if frag.height > 0 { number(ns.components(separatedBy: "\n").count, at: frag.minY + origin.y, height: frag.height) }
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}
