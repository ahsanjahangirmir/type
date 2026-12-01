import AppKit

extension NSAttributedString.Key {
    /// A page link (`[[Page]]`), over the whole link. Value is `true`.
    static let typePageLink = NSAttributedString.Key("TypePageLink")
}

/// Page links in the editor: the brackets are hidden like other syntax (and the target too when the
/// link has `|shown text`), the text is in the accent colour, and a link to a page that doesn't
/// exist is dimmed with a dotted underline.
extension MarkdownStyler {
    /// `masked` (a line's text with escapes masked) with each of `links` blanked out, so no other
    /// inline pattern (emphasis inside a title, a Markdown link) reads its characters as syntax.
    static func masking(_ links: [PageLink], in masked: String) -> String {
        guard !links.isEmpty else { return masked }
        var units = Array(masked.utf16)
        for link in links { for i in link.range.location..<NSMaxRange(link.range) where i < units.count { units[i] = 0xE000 } }
        return String(utf16CodeUnits: units, count: units.count)
    }

    /// Styles `links` (ranges relative to `base`) in `s`.
    func stylePageLinks(_ s: NSTextStorage, _ links: [PageLink], base: Int) {
        for local in links {
            let link = local.offset(by: base)
            let whole = link.range
            let exists = link.isSamePage || (pageLinkExists?(link) ?? true)
            let ink: NSColor = exists ? accentColor : accentColor.dynamicAlphaScaled(0.55)
            dim(s, whole)
            s.addAttribute(.typePageLink, value: true, range: whole)
            hideRange(s, NSRange(location: whole.location, length: 2))
            hideRange(s, NSRange(location: NSMaxRange(whole) - 2, length: 2))
            let inner = NSRange(location: whole.location + 2, length: whole.length - 4)
            var shown = inner
            if let alias = link.aliasRange {
                // `Target|shown text`: only the shown text is drawn.
                hideRange(s, NSRange(location: inner.location, length: alias.location - inner.location))
                shown = alias
            } else if let heading = link.headingRange {
                let hash = heading.location - 1
                if link.isSamePage {
                    hideRange(s, NSRange(location: inner.location, length: heading.location - inner.location))
                    shown = heading
                } else {
                    // `Page#Heading` reads as `Page › Heading`.
                    s.addAttributes([.typeGlyph: "›", .foregroundColor: mutedColor,
                                     .kern: config.fontSize * 0.3], range: NSRange(location: hash, length: 1))
                    if hash > inner.location { addKern(s, at: hash - 1, config.fontSize * 0.3) }
                }
            }
            s.addAttributes([.foregroundColor: ink, .underlineColor: ink.dynamicAlphaScaled(exists ? 0.35 : 0.7),
                             .underlineStyle: exists ? NSUnderlineStyle.single.rawValue
                                                     : NSUnderlineStyle.single.union(.patternDot).rawValue], range: shown)
            if link.aliasRange == nil, let heading = link.headingRange, !link.isSamePage {
                // The `›` stays quiet; the link's colour runs on either side of it.
                s.addAttribute(.foregroundColor, value: mutedColor, range: NSRange(location: heading.location - 1, length: 1))
            }
            if link.aliasRange == nil, let nb = link.notebookRange {
                // `Notebook/` is quieter than the title it qualifies.
                s.addAttribute(.foregroundColor, value: mutedColor, range: NSRange(location: nb.location, length: link.pageRange.location - nb.location))
            }
        }
    }

    private func addKern(_ s: NSTextStorage, at index: Int, _ amount: CGFloat) {
        let current = (s.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat) ?? 0
        s.addAttribute(.kern, value: current + amount, range: NSRange(location: index, length: 1))
    }
}
