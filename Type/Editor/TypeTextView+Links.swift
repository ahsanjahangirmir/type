import AppKit

/// ⌘K: find the link to edit (or the text to turn into one).
extension TypeTextView {
    struct LinkTarget {
        /// The existing `[label](url)`, or the text that will become the label.
        var range: NSRange
        /// What the popover shows: the label with its escapes resolved.
        var label: String
        /// The label as stored (with escapes), for turning the link back into text.
        var rawLabel: String
        var url: String
        var isExisting: Bool
    }

    /// The link around the selection, or else the selected text (one line,
    /// after any list/heading prefix) or the word at the caret.
    func linkTarget() -> LinkTarget {
        let ns = string as NSString
        let sel = selectedRange()
        let line = contentLineRange(at: sel.location)
        let text = ns.substring(with: line) as NSString
        let masked = MarkdownEscapes.masked(text as String)
        for m in MDPattern.link.matches(in: masked, range: NSRange(location: 0, length: text.length)) where m.range(at: 1).length == 0 {
            let r = NSRange(location: line.location + m.range.location, length: m.range.length)
            if sel.location >= r.location, sel.location <= NSMaxRange(r) {
                let raw = text.substring(with: m.range(at: 2))
                let label = visibleText(in: m.range(at: 2).offset(by: line.location))
                return LinkTarget(range: r, label: label, rawLabel: raw, url: text.substring(with: m.range(at: 3)), isExisting: true)
            }
        }
        let contentStart = line.location + InlineFormatter.contentStart(of: text as String)
        var r = NSIntersectionRange(sel, NSRange(location: contentStart, length: NSMaxRange(line) - contentStart))
        if sel.length == 0 {
            let word = wordRange(at: sel.location)
            r = word.length > 0 && word.location >= contentStart ? word : NSRange(location: max(sel.location, contentStart), length: 0)
        }
        while r.length > 0, ns.character(at: r.location) == 32 { r.location += 1; r.length -= 1 }
        while r.length > 0, ns.character(at: NSMaxRange(r) - 1) == 32 { r.length -= 1 }
        let raw = ns.substring(with: r)
        return LinkTarget(range: r, label: visibleText(in: r), rawLabel: raw, url: "", isExisting: false)
    }

    /// Writes `[label](url)` over the target and puts the caret after it.
    func applyLink(_ target: LinkTarget, label: String, url: String) {
        let link = Self.normalizedURL(url)
        guard !link.isEmpty else { return }
        // A label left as it was keeps its formatting; a typed one is literal text (`a*b` and `x]y` are stored escaped).
        let typed = label.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let unchanged = !typed.isEmpty && typed == target.label.trimmingCharacters(in: .whitespaces)
        let escaped = typed.isEmpty ? "" : MarkdownEscapes.escape(typed, linePrefix: "a")
        if !target.isExisting, target.range.length > 0,
           linkByRebuilding(target.range, url: link, label: unchanged ? nil : (typed, escaped)) { return }
        let text = unchanged ? target.rawLabel : escaped
        let markdown = "[\(text)](\(link))"
        replace(target.range, with: markdown, caret: target.range.location + (markdown as NSString).length)
    }

    /// Links `range` when it cuts a bold (or other) span or holds a link: the part of
    /// the line they make up is rebuilt so every span closes around both sides and
    /// links never nest. `label` (typed, escaped) replaces the text. False when not needed.
    private func linkByRebuilding(_ range: NSRange, url: String, label: (typed: String, escaped: String)?) -> Bool {
        let ns = string as NSString
        let line = contentLineRange(at: range.location)
        guard NSMaxRange(range) <= NSMaxRange(line), isFormattableLine(line) else { return false }
        let structure = InlineStructure(ns.substring(with: line))
        let local = range.offset(by: -line.location)
        guard structure.cuts(local) || structure.links.contains(where: { NSIntersectionRange($0.range, local).length > 0 }) else { return false }
        let region = structure.closure(of: local)
        var runs = structure.runs(in: NSRange(location: region.location, length: local.location - region.location))
        if let label {
            // A new label takes the formats all of the text it replaces had.
            let kept = (local.location..<NSMaxRange(local)).filter { !structure.syntax.contains($0) }.map { structure.formats(at: $0) }
            let shared = kept.dropFirst().reduce(kept.first ?? []) { $0.intersection($1) }
            structure.append(shared.contains(.code) ? label.typed : label.escaped, formats: shared, link: url, to: &runs)
        } else {
            for run in structure.runs(in: local) { structure.append(run.text, formats: run.formats, link: url, to: &runs) }
        }
        let head = InlineStructure.markdown(for: runs)
        runs += structure.runs(in: NSRange(location: NSMaxRange(local), length: NSMaxRange(region) - NSMaxRange(local)))
        let markdown = InlineStructure.markdown(for: runs)
        let start = line.location + region.location
        replace(NSRange(location: start, length: region.length), with: markdown, caret: start + (head as NSString).length)
        return true
    }

    /// Turns a link back into plain text, keeping the label selected.
    func removeLink(_ target: LinkTarget) {
        guard target.isExisting else { return }
        replace(target.range, with: target.rawLabel, caret: nil,
                select: NSRange(location: target.range.location, length: (target.rawLabel as NSString).length))
    }

    /// Adds `https://` (or `mailto:`) when missing and escapes what Markdown can't hold in a URL.
    static func normalizedURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return s }
        let hasScheme = s.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:(//|[^0-9])"#, options: .regularExpression) != nil
        if !hasScheme, !["/", "~", "#", "."].contains(where: { s.hasPrefix($0) }) {
            s = (s.contains("@") && !s.contains("/") ? "mailto:" : "https://") + s
        }
        return s.replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    /// Bounding rect of the first line of `range` in view coordinates (the caret when empty).
    func firstLineRect(for range: NSRange) -> NSRect {
        guard range.length > 0, let lm = layoutManager, let tc = textContainer else { return caretRect(at: range.location) }
        let line = contentLineRange(at: range.location)
        let r = NSIntersectionRange(range, line)
        let glyphs = lm.glyphRange(forCharacterRange: r.length > 0 ? r : range, actualCharacterRange: nil)
        var rect = NSRect.null
        lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, stop in
            rect = r
            stop.pointee = true
        }
        if rect.isNull { return caretRect(at: range.location) }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}
