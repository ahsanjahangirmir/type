import AppKit

extension NSAttributedString.Key {
    /// The first line of a ```mermaid block drawn as a diagram; value is a `DiagramSpec`.
    static let typeDiagram = NSAttributedString.Key("TypeDiagram")
}

/// A ```mermaid fence drawn as a diagram: its code, where it is, and the room its view takes.
final class DiagramSpec: NSObject {
    let code: String
    /// The whole fence, opening and closing lines included (final newline not).
    let block: NSRange
    /// The size the diagram is drawn at on the page.
    let displaySize: CGSize
    /// Nested under a list item: how far in from the column's leading edge the item's text starts. The
    /// diagram is centred in the room from there to the column's other edge.
    let inset: CGFloat
    /// Whether that leading edge is the column's right one (nested in a list that runs right to left).
    let rightToLeft: Bool

    init(code: String, block: NSRange, displaySize: CGSize, inset: CGFloat = 0, rightToLeft: Bool = false) {
        self.code = code
        self.block = block
        self.displaySize = displaySize
        self.inset = inset
        self.rightToLeft = rightToLeft
    }

    /// The same diagram, its fence now at `block`.
    func moved(to block: NSRange) -> DiagramSpec {
        DiagramSpec(code: code, block: block, displaySize: displaySize, inset: inset, rightToLeft: rightToLeft)
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? DiagramSpec else { return false }
        return o.code == code && o.block == block && o.displaySize == displaySize && o.inset == inset && o.rightToLeft == rightToLeft
    }

    override var hash: Int { code.hashValue ^ block.location }

    /// Room above and below a diagram, inside its line.
    static let padding: CGFloat = 14
}

extension MarkdownStyler {
    private static let opening = try! NSRegularExpression(pattern: #"^[ \t]*(`{3,}|~{3,})[ \t]*mermaid[ \t]*$"#, options: [.caseInsensitive])

    /// The code of `block` when it is a closed ```mermaid fence (nil for any other code block,
    /// and for a fence still being typed, which would otherwise swallow the page below it).
    static func mermaidCode(in block: NSRange, of ns: NSString) -> String? {
        let open = ns.lineRange(for: NSRange(location: block.location, length: 0))
        let first = ns.substring(with: NSRange(location: open.location, length: max(0, NSMaxRange(open) - open.location))).trimmingCharacters(in: .newlines)
        guard let m = opening.firstMatch(in: first, range: NSRange(location: 0, length: (first as NSString).length)) else { return nil }
        let fence = (first as NSString).substring(with: m.range(at: 1))
        guard NSMaxRange(open) < NSMaxRange(block) else { return nil }
        let lastLine = ns.lineRange(for: NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0))
        guard lastLine.location > open.location else { return nil }
        let closing = ns.substring(with: lastLine).trimmingCharacters(in: .whitespacesAndNewlines)
        guard closing.first == fence.first, closing.count >= fence.count, closing.allSatisfy({ $0 == fence.first }) else { return nil }
        let bodyStart = NSMaxRange(open)
        let body = NSRange(location: bodyStart, length: max(0, lastLine.location - bodyStart))
        // Without the indentation that nests the block under a list item (as Markdown reads it).
        let nesting = leadingBlanks(ns, open).columns
        var code = ""
        ns.enumerateSubstrings(in: body, options: [.byLines, .substringNotRequired]) { _, line, enclosing, _ in
            let cut = leadingBlankChars(ns, line, columns: nesting)
            code += ns.substring(with: NSRange(location: line.location + cut, length: NSMaxRange(enclosing) - line.location - cut))
        }
        if code.hasSuffix("\n") { code.removeLast() }
        return code
    }

    /// `code` written into a block whose opening fence is `fence`: each line indented as the fence
    /// is, so a diagram nested under a list item stays in it.
    static func nestedDiagramCode(_ code: String, fence: NSRange, of ns: NSString) -> String {
        let indent = ns.substring(with: NSRange(location: fence.location, length: leadingBlanks(ns, fence).chars))
        guard !indent.isEmpty, !code.isEmpty else { return code }
        return code.components(separatedBy: "\n").map { indent + $0 }.joined(separator: "\n")
    }

    /// Styles a line of a ```mermaid fence as part of a drawn diagram: the first line keeps the
    /// diagram's room and is atomic; the others take no room. Every character stays as it is.
    /// False when the block isn't a diagram (or shows its code), so it is styled as code.
    /// Nested under a list item, the diagram has the room from the item's text to the column's other
    /// edge (mirrored in a list that runs right to left), as a top-level one has the column.
    func styleDiagramLine(_ s: NSTextStorage, ns: NSString, line: NSRange, enclosing: NSRange, block: NSRange) -> Bool {
        guard let sizeOf = diagramSize, diagramShowsCode?(block.location) != true,
              let code = Self.mermaidCode(in: block, of: ns) else { return false }
        s.addAttributes([.typeHidden: true, .typeCode: true], range: enclosing)
        if line.location == block.location {
            let inset = nestedCodeIndent(s, ns: ns, block: block)?.indent ?? 0
            let size = sizeOf(code, inset)
            let spec = DiagramSpec(code: code, block: block, displaySize: size, inset: inset, rightToLeft: lineRunsRightToLeft)
            s.addAttributes([.typeDiagram: spec, .typeAtomic: AtomicKind.diagram.rawValue], range: line)
            s.addAttribute(.paragraphStyle, value: diagramParagraphStyle(height: size.height), range: enclosing)
        } else {
            s.addAttribute(.typeCollapsed, value: true, range: enclosing)
        }
        return true
    }

    /// The first line of a diagram: exactly as tall as the diagram and its padding.
    func diagramParagraphStyle(height: CGFloat) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let h = (height + 2 * DiagramSpec.padding).rounded()
        p.minimumLineHeight = h
        p.maximumLineHeight = h
        p.paragraphSpacing = config.paragraphSpacing ? config.fontSize * 0.5 : 0
        p.baseWritingDirection = config.direction.nsDirection
        return p
    }
}
