import AppKit

/// Start-of-line shortcuts: a space after `-`, `*`, `1.` makes a list item, and
/// a space after `[]` / `[ ]` / `[x]` makes a checklist item. Everything else
/// typed stays literal text. ⌘Z right after a conversion brings back exactly
/// what was typed.
extension TypeTextView {
    /// The line prefix a typed space turns `typed` (the source of the line
    /// before the caret) into, or nil when it is no shortcut.
    static func listShortcut(for typed: String) -> String? {
        let ns = typed as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard ns.length > 0, ns.length <= 40 else { return nil }
        // Already a list item: `[] ` after its marker makes it a checklist item.
        if let m = MDPattern.list.firstMatch(in: typed, range: all), m.range(at: 3).location == NSNotFound {
            let rest = MarkdownEscapes.unescaped(ns.substring(from: m.range.length))
            guard let box = taskBox(rest) else { return nil }
            let indent = ns.substring(with: m.range(at: 1))
            var marker = ns.substring(with: m.range(at: 2))
            if marker == "+" { marker = "-" }
            return indent + marker + " " + box + " "
        }
        let plain = MarkdownEscapes.unescaped(typed)
        let indent = String(plain.prefix { $0 == " " || $0 == "\t" })
        let body = String(plain.dropFirst(indent.count))
        if body == "-" || body == "*" { return indent + body + " " }
        if body.count >= 2, body.count <= 10, body.hasSuffix("."), body.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
           let n = Int(body.dropLast()) {
            return indent + "\(n). "
        }
        if let box = taskBox(body) { return indent + "- " + box + " " }
        return nil
    }

    /// `[ ]` or `[x]` for a typed checkbox (`[]`, `[ ]`, `[x]`).
    private static func taskBox(_ text: String) -> String? {
        switch text {
        case "[]", "[ ]": "[ ]"
        case "[x]", "[X]": "[x]"
        default: nil
        }
    }

    /// Typing a space after a list or checklist trigger at the start of a line
    /// turns the line into a list item. The space goes in first as typed and
    /// the conversion is its own undo step.
    func convertListShortcut() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, !hasMarkedText() else { return false }
        let ns = string as NSString
        let line = contentLineRange(at: sel.location)
        let before = NSRange(location: line.location, length: sel.location - line.location)
        guard before.length > 0, !isInsideCode(at: sel.location), tableContext(at: sel.location) == nil,
              Self.listShortcut(for: ns.substring(with: before)) != nil else { return false }

        // The space goes in as typed (with the typing's own undo); the conversion is undone on its own.
        commit(" ", replacing: sel)
        // The space may have been stored differently (an escape added before it), so look again.
        let caret = selectedRange().location
        let lineStart = contentLineRange(at: caret).location
        let typed = (string as NSString).substring(with: NSRange(location: lineStart, length: caret - lineStart))
        guard typed.hasSuffix(" "), let prefix = Self.listShortcut(for: String(typed.dropLast())) else { return true }
        swapUndoably(NSRange(location: lineStart, length: caret - lineStart), with: prefix)
        breakUndoCoalescing()
        return true
    }

    /// Replaces `range` with `text` as its own undo step, whose undo puts the old text back
    /// (and whose redo makes the change again). Structure is allowed: this is not typing.
    private func swapUndoably(_ range: NSRange, with text: String) {
        let ns = string as NSString
        guard NSMaxRange(range) <= ns.length else { return }
        let old = ns.substring(with: range)
        let um = undoManager
        um?.disableUndoRegistration()
        let depth = userEditDepth
        userEditDepth = 0
        replace(range, with: text, caret: range.location + (text as NSString).length)
        userEditDepth = depth
        um?.enableUndoRegistration()
        let changed = NSRange(location: range.location, length: (text as NSString).length)
        um?.registerUndo(withTarget: self) { tv in tv.swapUndoably(changed, with: old) }
    }
}
