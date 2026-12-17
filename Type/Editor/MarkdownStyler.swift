import AppKit

extension NSAttributedString.Key {
    /// Marks characters inside code spans / fenced blocks (smart typing is suppressed there).
    static let typeCode = NSAttributedString.Key("TypeCode")
    /// Marks characters inside `<!-- comments -->`.
    static let typeComment = NSAttributedString.Key("TypeComment")
    /// URL for ⌘-clickable links.
    static let typeLink = NSAttributedString.Key("TypeLink")
    /// Heading level (Int) on heading lines.
    static let typeHeading = NSAttributedString.Key("TypeHeading")
    /// Syntax characters that produce no glyphs ("Hide Markdown syntax").
    static let typeHidden = NSAttributedString.Key("TypeHidden")
    /// Whole lines that take no room at all: the source of a block drawn by a view of its own
    /// (a diagram, a board) after its first line. See `TypeTextView.isCollapsed(_:)`.
    static let typeCollapsed = NSAttributedString.Key("TypeCollapsed")
    /// Hidden line prefixes (`## `, `> `, `- `); Backspace after one removes it whole.
    static let typeHiddenPrefix = NSAttributedString.Key("TypeHiddenPrefix")
    /// Replacement glyph (String) drawn instead of the character, e.g. "•" for "-".
    static let typeGlyph = NSAttributedString.Key("TypeGlyph")
    /// Checklist box: value is a Bool (checked). The character is drawn as a checkbox.
    static let typeTaskBox = NSAttributedString.Key("TypeTaskBox")
    /// Quote lines get an accent bar instead of `>`.
    static let typeQuoteBar = NSAttributedString.Key("TypeQuoteBar")
    /// Horizontal rules drawn as a hairline.
    static let typeRule = NSAttributedString.Key("TypeRule")
    /// Block image line; value is an `ImageSpec`.
    static let typeImage = NSAttributedString.Key("TypeImage")
    /// A line drawn as a single object (image, divider, hidden code fence, hidden
    /// table divider). The caret never rests inside it. Value is an `AtomicKind` raw value.
    static let typeAtomic = NSAttributedString.Key("TypeAtomic")
    /// Every line of a fenced code block.
    static let typeCodeBlock = NSAttributedString.Key("TypeCodeBlock")
    /// Every line of a table, with its final newline; the value is the table's `TableMarker`.
    /// The table is the attribute's run, so it follows edits made around it.
    static let typeTable = NSAttributedString.Key("TypeTable")
    /// The column borders of a table (a `TableLayout`), over the whole table.
    static let typeTableLayout = NSAttributedString.Key("TypeTableLayout")
    /// Extra advance (CGFloat) a table cell's last character carries to fill the
    /// cell when no whitespace follows it. The caret after it is drawn without it.
    static let typeTableFill = NSAttributedString.Key("TypeTableFill")
}

/// Marks the lines of one table (the value of `.typeTable`). A new one each time a table is styled,
/// equal only to itself, so the attribute's run is exactly that table even next to another one.
/// It holds no position: an absolute range went stale whenever text above the table changed
/// without restyling it, and the table's grid and editing then worked on the wrong lines.
final class TableMarker: NSObject {}

/// Where a table's column borders are, measured from where its rows start: the column's leading
/// edge, or nested under a list item, `indent` in from it (the item's text). Leading is the column's
/// left edge, or its right one for a table laid out `rightToLeft`, whose first column is on the right.
final class TableLayout: NSObject {
    let borders: [CGFloat]
    let indent: CGFloat
    let rightToLeft: Bool
    init(borders: [CGFloat], indent: CGFloat = 0, rightToLeft: Bool = false) {
        self.borders = borders
        self.indent = indent
        self.rightToLeft = rightToLeft
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? TableLayout else { return false }
        return o.borders == borders && o.indent == indent && o.rightToLeft == rightToLeft
    }
    override var hash: Int { borders.count }
}

/// One cell of a table row, as offsets into the row's text.
struct TableCell: Equatable {
    /// The cell's left border.
    var pipe: Int
    /// Between this border and the next one (or the end of the row).
    var segment: NSRange
    /// Whitespace before the text (in an empty cell: before its caret position).
    var lead: NSRange
    /// The trimmed text. In an empty cell, zero-length at the one place the caret goes.
    var content: NSRange
    /// Whitespace after the text.
    var trail: NSRange
    /// Whether a border closes the cell.
    var closed: Bool

    func offset(by delta: Int) -> TableCell {
        func o(_ r: NSRange) -> NSRange { NSRange(location: r.location + delta, length: r.length) }
        return TableCell(pipe: pipe + delta, segment: o(segment), lead: o(lead), content: o(content), trail: o(trail), closed: closed)
    }
}

enum AtomicKind: String {
    case image, rule, fence, tableDivider, board, diagram
}

/// A Markdown image that sits alone on its line and is rendered as a block.
final class ImageSpec: NSObject {
    let alt: String
    let path: String
    let width: CGFloat?
    let displaySize: CGSize
    /// Nested under a list item: how far in from the column's leading edge the item's text starts,
    /// where the image starts (its room is the rest of the column).
    let inset: CGFloat
    /// Whether the image keeps to the column's right edge: on a right-to-left page, or nested in a
    /// list that runs right to left.
    let rightToLeft: Bool
    init(alt: String, path: String, width: CGFloat?, displaySize: CGSize, inset: CGFloat = 0, rightToLeft: Bool = false) {
        self.alt = alt; self.path = path; self.width = width; self.displaySize = displaySize
        self.inset = inset; self.rightToLeft = rightToLeft
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? ImageSpec else { return false }
        return o.path == path && o.width == width && o.displaySize == displaySize && o.alt == alt && o.inset == inset && o.rightToLeft == rightToLeft
    }
    override var hash: Int { path.hashValue ^ Int(displaySize.width) }

    private static let widthRegex = try! NSRegularExpression(pattern: #"width=(\d+)"#)
    static func width(fromTitle title: String) -> CGFloat? {
        let ns = title as NSString
        guard let m = widthRegex.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)),
              let w = Double(ns.substring(with: m.range(at: 1))) else { return nil }
        return CGFloat(w)
    }

    /// The canonical Markdown for this image at `width`.
    static func markdown(alt: String, path: String, width: Int?) -> String {
        width.map { "![\(alt)](\(path) \"width=\($0)\")" } ?? "![\(alt)](\(path))"
    }
}

/// Ranges that span multiple paragraphs and therefore need a document-wide scan.
struct BlockRanges: Equatable {
    var code: [NSRange] = []
    var comments: [NSRange] = []
    /// Pipe tables (header, divider, rows), each a run of whole lines without the final newline.
    var tables: [NSRange] = []

    /// A single line whose edit cannot create, remove or move a fence, comment or table
    /// delimiter. Inspect both versions so deleting a delimiter also forces a rescan.
    struct LocalEdit {
        let before: String
        let after: String
        let start: Int
        let delta: Int

        init?(from old: NSString, to new: NSString, range: NSRange, delta: Int) {
            guard old.length + delta == new.length, range.length >= delta,
                  NSMaxRange(range) <= new.length else { return nil }
            func line(_ text: NSString, length: Int) -> (Int, String)? {
                var start = 0, end = 0
                text.getLineStart(&start, end: nil, contentsEnd: &end,
                                  for: NSRange(location: range.location, length: 0))
                guard range.location + length <= end, start < end,
                      start == 0 || text.character(at: start - 1) == 10,
                      end == text.length || text.character(at: end) == 10 else { return nil }
                let content = text.substring(with: NSRange(location: start, length: end - start))
                guard content.rangeOfCharacter(from: Self.delimiters) == nil else { return nil }
                return (start, content)
            }
            guard let (start, before) = line(old, length: range.length - delta),
                  let (_, after) = line(new, length: range.length) else { return nil }
            self.start = start
            self.before = before
            self.after = after
            self.delta = delta
        }

        private static let delimiters = CharacterSet(charactersIn: "`~<>|")

        // All structural ranges start and end on line boundaries or on delimiters.
        func shift(_ range: NSRange) -> NSRange {
            if range.location > start { return range.offset(by: delta) }
            if NSMaxRange(range) > start { return NSRange(location: range.location, length: range.length + delta) }
            return range
        }
    }

    func updating(_ edit: LocalEdit) -> BlockRanges {
        BlockRanges(code: code.map(edit.shift), comments: comments.map(edit.shift), tables: tables.map(edit.shift))
    }

    func intersects(_ range: NSRange) -> Bool {
        let probe = NSRange(location: max(0, range.location - 1), length: range.length + 2)
        return code.contains { NSIntersectionRange($0, probe).length > 0 }
            || comments.contains { NSIntersectionRange($0, probe).length > 0 }
    }

    /// Whether these blocks (after an edit at `edit` that changed the length by `delta`) are
    /// `old`'s blocks: those before the edit as they were, those after it moved by `delta`,
    /// and any holding the edit grown or shrunk by `delta` from the same start.
    func sameBlocks(as old: BlockRanges, afterEditing edit: NSRange, delta: Int) -> Bool {
        func same(_ new: [NSRange], _ old: [NSRange]) -> Bool {
            guard new.count == old.count else { return false }
            return zip(new, old).allSatisfy { n, o in
                if NSMaxRange(n) < edit.location { return n == o }
                if n.location > NSMaxRange(edit) { return n == o.offset(by: delta) }
                // The block being typed in: same start (its opening line untouched), new length.
                return n.location == o.location && n.length == o.length + delta && n.location < edit.location && NSMaxRange(edit) <= NSMaxRange(n)
            }
        }
        // Tables are restyled whole by the styler whenever an edit touches one.
        return same(code, old.code) && same(comments, old.comments)
    }
}

/// Live Markdown styling: headings, emphasis, lists, quotes, code, links,
/// comments and tables are styled in place. Syntax is either shown quietly
/// hidden entirely.
final class MarkdownStyler {
    private(set) var config: EditorConfig
    private var fontCache: [String: NSFont] = [:]
    /// The marker for each table being styled (by its start), so all its rows share one.
    private var tableMarkers: [Int: TableMarker] = [:]
    /// Each top-level table's direction under Automatic, found once a style pass (its rows ask in turn).
    private var tableDirections: [Int: Bool] = [:]

    /// Width available to block images (the text column).
    var columnWidth: CGFloat = 700
    /// Resolves an image path from the Markdown source to a loaded image.
    var imageProvider: ((String) -> NSImage?)?
    /// Whether a page link finds its page (see MarkdownStyler+PageLinks); nil treats every link as found.
    var pageLinkExists: ((PageLink) -> Bool)?
    /// The room a board takes, from its place among the page's boards and its source (see MarkdownStyler+Board).
    var boardHeightProvider: ((Int, String) -> CGFloat)?
    /// The size a diagram's code is drawn at on the page (see MarkdownStyler+Diagrams); nil draws no diagrams.
    var diagramSize: ((String, CGFloat) -> CGSize)?
    /// Whether the diagram fenced at this location shows its code instead.
    var diagramShowsCode: ((Int) -> Bool)?
    /// The list item the page is zoomed into, if any (see MarkdownStyler+Outline).
    var listZoom: (() -> ListZoom?)?
    /// That zoom, read once for each restyle.
    private(set) var activeListZoom: ListZoom?
    /// Whether the line being styled runs right to left (see `lineDirection`).
    private(set) var lineRunsRightToLeft = false

    init(config: EditorConfig) { self.config = config }

    func update(config: EditorConfig) {
        if config.fontChoice != self.config.fontChoice || config.customFontFamily != self.config.customFontFamily || config.fontSize != self.config.fontSize
            || config.headingFamily != self.config.headingFamily || config.codeFamily != self.config.codeFamily || config.bodyWeight != self.config.bodyWeight
            || config.fontCatalogueVersion != self.config.fontCatalogueVersion {
            fontCache.removeAll()
        }
        self.config = config
    }

    // MARK: Fonts

    func font(scale: CGFloat = 1, bold: Bool = false, italic: Bool = false, mono: Bool = false, heading: Bool = false) -> NSFont {
        let size = (config.fontSize * scale).rounded()
        let key = "\(size)-\(bold)-\(italic)-\(mono)-\(heading)"
        if let f = fontCache[key] { return f }
        // A chosen heading or code family: bold and italic come from the family's own faces.
        if mono, !config.codeFamily.isEmpty, let code = FontResolver.font(config.codeFamily, size: size * 0.9) {
            let f = FontResolver.convert(code, bold: bold, italic: italic)
            fontCache[key] = f
            return f
        }
        if heading, !config.headingFamily.isEmpty, let head = FontResolver.font(config.headingFamily, size: size) {
            let f = FontResolver.convert(head, bold: bold, italic: italic)
            fontCache[key] = f
            return f
        }
        var base: NSFont
        if mono {
            base = .monospacedSystemFont(ofSize: size * 0.9, weight: bold ? .semibold : .regular)
        } else {
            base = Self.baseFont(choice: config.fontChoice, family: config.customFontFamily, weight: config.bodyWeight, size: size)
        }
        base = FontResolver.adding(bold: bold, italic: italic, to: base)
        fontCache[key] = base
        return base
    }

    /// The body font. A family that can't be found (a catalogue font whose folder moved, say)
    /// falls back to the system font; the choice is kept for when it is back.
    static func baseFont(choice: FontChoice, family: String, weight: BodyWeight = .regular, size: CGFloat) -> NSFont {
        if choice == .custom {
            return FontResolver.font(family, weight: weight, size: size) ?? .systemFont(ofSize: size, weight: weight.system)
        }
        return FontResolver.systemFont(choice, weight: weight, size: size)
    }

    // MARK: Colors

    var palette: ThemePalette { config.theme.palette }
    var textColor: NSColor { palette.ink }
    var syntaxColor: NSColor { palette.syntax }
    var mutedColor: NSColor { palette.muted }
    /// What a bulleted or numbered item's text gains beyond a word-gap from its marker (3pt at 16pt).
    var listMarkerGap: CGFloat { config.fontSize * 3 / 16 }
    var accentColor: NSColor { palette.accent }
    var codeBackground: NSColor { palette.code }
    var commentColor: NSColor { config.commentTint.nsColor }

    // MARK: Paragraph style

    func paragraphStyle(headIndent: CGFloat = 0, firstLineIndent: CGFloat = 0, spacingBefore: CGFloat = 0, scale: CGFloat = 1) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = config.lineHeight
        p.paragraphSpacing = config.paragraphSpacing ? config.fontSize * 0.5 : 0
        p.paragraphSpacingBefore = spacingBefore
        p.headIndent = headIndent
        p.firstLineHeadIndent = firstLineIndent
        p.baseWritingDirection = config.direction.nsDirection
        p.alignment = .natural
        return p
    }

    /// With the direction set to Automatic, a line is laid out right to left whole when its first
    /// strong letter is (Arabic, Hebrew…), as with Right to Left chosen: aligned and indented from the
    /// right. TextKit on its own orders its letters so, but aligns it from the left (where the app's
    /// language starts lines), and a list's nesting then doesn't show. A list keeps to one side: its
    /// items, the lines written under them and the code nested in them all run as its first item with
    /// a letter does (see `lineDirection`). Tables and drawn blocks keep the page's direction, and so
    /// does code that isn't in a list.
    ///
    /// `rightToLeft` is how the line runs (`lineDirection`); `inList` whether it is a list's.
    func followParagraphDirection(_ s: NSTextStorage, ns: NSString, line: NSRange, enclosing: NSRange, rightToLeft: Bool?, inList: Bool) {
        if config.direction == .rightToLeft, line.length > 0, s.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil {
            return keepCodeLeftToRight(s, line: line)
        }
        guard config.direction == .natural, line.length > 0, let rightToLeft, rightToLeft || inList else { return }
        let code = s.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil
        if code, !inList { return }
        // A code block's fences are atomic lines of its own: they run as its lines do, so its background does too.
        for key in [NSAttributedString.Key.typeTable, .typeAtomic, .typeBoard] where !(code && key == .typeAtomic)
        && s.attribute(key, at: line.location, effectiveRange: nil) != nil { return }
        let direction: NSWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        s.enumerateAttribute(.paragraphStyle, in: enclosing) { value, r, _ in
            let p = ((value as? NSParagraphStyle) ?? paragraphStyle()).mutableCopy() as! NSMutableParagraphStyle
            p.baseWritingDirection = direction
            s.addAttribute(.paragraphStyle, value: p, range: r)
        }
        if code, rightToLeft { keepCodeLeftToRight(s, line: line) }
    }

    /// Code in a line laid out right to left (nested in such a list item, or on a Right to Left page)
    /// sits on the right, but reads left to right as code does: its punctuation stays where it was
    /// written (at the line's ends the bidi algorithm would move it to the other side).
    private func keepCodeLeftToRight(_ s: NSTextStorage, line: NSRange) {
        let embedding = [NSNumber(value: NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.embedding.rawValue)]
        s.addAttribute(.writingDirection, value: embedding, range: line)
    }

    // MARK: Direction

    /// A line as a list's direction goes: blank, a list item (numbered or not: a bulleted list and a
    /// numbered one beside it are two lists, as they show), indented (under an item), or neither.
    enum ListLine: Equatable { case blank, item(ordered: Bool), indented, other }

    /// What `line` is to a list (as `BlockMap` takes lines): a line of code is a list's only when
    /// indented (nested in an item), whatever it looks like.
    static func listLine(_ ns: NSString, _ line: NSRange, inCode: Bool) -> ListLine {
        let end = NSMaxRange(line)
        var i = line.location
        while i < end, ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
        if i >= end || ns.character(at: i) == 10 || ns.character(at: i) == 13 { return .blank }
        if i > line.location { return .indented }
        if inCode { return .other }
        // A bullet, or a number with "." or ")", and a space.
        var j = i
        let c = ns.character(at: j)
        let bullet = c == 0x2D || c == 0x2A || c == 0x2B
        if bullet {
            j += 1
        } else {
            while j < end, (0x30...0x39).contains(ns.character(at: j)) { j += 1 }
            guard j > i, j - i <= 9, j < end, ns.character(at: j) == 0x2E || ns.character(at: j) == 0x29 else { return .other }
            j += 1
        }
        return j < end && (ns.character(at: j) == 32 || ns.character(at: j) == 9) ? .item(ordered: !bullet) : .other
    }

    /// The code block holding `location`, among `code` (in order).
    static func codeBlock(at location: Int, in code: [NSRange]) -> NSRange? {
        var lo = 0, hi = code.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if location < code[mid].location { hi = mid - 1 } else if location >= NSMaxRange(code[mid]) { lo = mid + 1 } else { return code[mid] }
        }
        return nil
    }

    static func listLine(_ ns: NSString, _ line: NSRange, code: [NSRange]) -> ListLine {
        listLine(ns, line, inCode: codeBlock(at: line.location, in: code) != nil)
    }

    /// The text of the item on `line` (an `.item` line): past its marker, the spaces after it and a
    /// task's box (as `MDPattern.list` matches them).
    static func itemText(_ ns: NSString, _ line: NSRange) -> NSRange {
        let end = NSMaxRange(line)
        var i = line.location
        func isSpace(_ k: Int) -> Bool { k < end && (ns.character(at: k) == 32 || ns.character(at: k) == 9) }
        while isSpace(i) { i += 1 }
        while i < end, !isSpace(i) { i += 1 }
        while isSpace(i) { i += 1 }
        if i + 3 < end, ns.character(at: i) == 0x5B, [32, 0x78, 0x58].contains(ns.character(at: i + 1)), ns.character(at: i + 2) == 0x5D, isSpace(i + 3) {
            i += 3
            while isSpace(i) { i += 1 }
        }
        return NSRange(location: i, length: end - i)
    }

    /// Where the list holding `line` starts (its first item's line) and whether it is numbered, looking
    /// up past its items, the lines indented under them and blank lines; nil when `line` is in no list.
    static func listStart(of line: NSRange, in ns: NSString, code: [NSRange]) -> (location: Int, ordered: Bool)? {
        var first: (location: Int, ordered: Bool)?
        var current = line
        while true {
            switch listLine(ns, current, code: code) {
            case .other: return first
            case .item(let ordered):
                // An item of the other kind is the list before's.
                if let first, first.ordered != ordered { return first }
                first = (current.location, ordered)
            case .blank, .indented: break
            }
            guard current.location > 0 else { return first }
            current = ns.lineRange(for: NSRange(location: current.location - 1, length: 0))
        }
    }

    /// The most items `listRunsRightToLeft` reads for a letter: a list with none in its first ones (of
    /// numbers, or emoji) runs as TextKit takes it, so a key typed in a long one doesn't read it all.
    static let listDirectionItems = 64

    /// How the list starting at `start` (numbered as `ordered` says) runs: as its first item with a
    /// letter does. Nil when none of its first `listDirectionItems` items has one.
    static func listRunsRightToLeft(from start: Int, ordered: Bool, in ns: NSString, code: [NSRange]) -> Bool? {
        var location = start, items = 0
        while location < ns.length, items < listDirectionItems {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            switch listLine(ns, line, code: code) {
            case .other where line.location > start: return nil
            case .item(let o):
                if o != ordered { return nil }
                items += 1
                if let rightToLeft = firstStrongRightToLeft(ns, itemText(ns, line)) { return rightToLeft }
            default: break
            }
        }
        return nil
    }

    /// Whether `line` is a quote's (not code's).
    static func isQuoteLine(_ ns: NSString, _ line: NSRange, code: [NSRange]) -> Bool {
        let end = NSMaxRange(line)
        var i = line.location
        while i < end, ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
        return i < end && ns.character(at: i) == 0x3E && codeBlock(at: line.location, in: code) == nil
    }

    /// How far `quoteRunsRightToLeft` looks, each way.
    static let quoteDirectionLines = 200

    /// How a quote's line with no letter (an empty `>`, a year, a dash) runs: as the nearest line of the
    /// quote with one does, above it or else below, so the quote keeps its side and its bar one piece.
    static func quoteRunsRightToLeft(around line: NSRange, in ns: NSString, code: [NSRange]) -> Bool {
        for up in [true, false] {
            var current = line
            for _ in 0..<quoteDirectionLines {
                if up {
                    guard current.location > 0 else { break }
                    current = ns.lineRange(for: NSRange(location: current.location - 1, length: 0))
                } else {
                    guard NSMaxRange(current) < ns.length else { break }
                    current = ns.lineRange(for: NSRange(location: NSMaxRange(current), length: 0))
                }
                guard isQuoteLine(ns, current, code: code) else { break }
                if let rightToLeft = firstStrongRightToLeft(ns, current) { return rightToLeft }
            }
        }
        return false
    }

    /// How the lines of a style pass run, in order (see `lineDirection`): the list the last ones were
    /// in, and the lists' starts and directions found so far (the text doesn't change while styling, so
    /// the pass that widens the range and the one that styles it share them).
    struct DirectionPass {
        var list: (start: Int, ordered: Bool, rightToLeft: Bool?)?
        var starts: [Int: (location: Int, ordered: Bool)] = [:]
        var directions: [Int: Bool?] = [:]
    }

    /// How `line` runs: true right to left, false left to right, nil as TextKit takes it (no letter
    /// says); and whether it is a list's. With Automatic chosen, a list's line runs as the list does
    /// (`listRunsRightToLeft`), a quote's line with no letter as its quote (`quoteRunsRightToLeft`), any
    /// other line as its first strong letter does.
    private func lineDirection(_ ns: NSString, line: NSRange, code: [NSRange], pass: inout DirectionPass) -> (rightToLeft: Bool?, inList: Bool) {
        switch config.direction {
        case .rightToLeft: return (true, false)
        case .leftToRight: return (false, false)
        case .natural: break
        }
        let kind = Self.listLine(ns, line, code: code)
        switch kind {
        case .other:
            pass.list = nil
        case .blank:
            return (nil, pass.list != nil)
        case .item, .indented:
            if case .item(let ordered) = kind, let list = pass.list, list.ordered != ordered { pass.list = nil }
            if pass.list == nil, let start = pass.starts[line.location] ?? Self.listStart(of: line, in: ns, code: code) {
                pass.starts[line.location] = start
                let rightToLeft: Bool?
                if let known = pass.directions[start.location] {
                    rightToLeft = known
                } else {
                    rightToLeft = Self.listRunsRightToLeft(from: start.location, ordered: start.ordered, in: ns, code: code)
                    pass.directions[start.location] = .some(rightToLeft)
                }
                pass.list = (start.location, start.ordered, rightToLeft)
            }
            if let list = pass.list { return (list.rightToLeft, true) }
        }
        let own = Self.firstStrongRightToLeft(ns, line)
        if own == nil, Self.isQuoteLine(ns, line, code: code) { return (Self.quoteRunsRightToLeft(around: line, in: ns, code: code), false) }
        return (own == true, false)
    }

    /// `range` widened over each list it holds lines of whose lines outside it run otherwise than the
    /// list now does: a list runs as its first item with a letter, so an edit there (or one joining or
    /// splitting lists) can turn every line of it. Leaves `pass` with what it found of the lists.
    func extendedOverListDirection(_ range: NSRange, storage s: NSTextStorage, in ns: NSString, code: [NSRange],
                                   pass: inout DirectionPass) -> NSRange {
        defer { pass.list = nil }
        guard config.direction == .natural, range.length < ns.length else { return range }
        var result = range
        var checked = Set<Int>()
        /// How a line is set now, as a list's line of that list would be.
        func stale(_ location: Int, _ rightToLeft: Bool?) -> Bool {
            let want: NSWritingDirection = rightToLeft.map { $0 ? .rightToLeft : .leftToRight } ?? .natural
            let have = (s.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection ?? .natural
            return have != want
        }
        /// Whether a line of `kind` is past the end of a list numbered as `ordered` says.
        func ends(_ kind: ListLine, ordered: Bool) -> Bool {
            if case .item(let o) = kind { return o != ordered }
            return kind == .other
        }
        func check(_ start: Int, ordered: Bool, _ rightToLeft: Bool?) {
            guard checked.insert(start).inserted else { return }
            // The list's first line before the range, and its first item or note after it: either set
            // otherwise than the list now runs (an edit joined lists, or split one) and all of it restyles.
            var outside: [Int] = start < range.location ? [start] : []
            var location = NSMaxRange(range)
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(line)
                let kind = Self.listLine(ns, line, code: code)
                if ends(kind, ordered: ordered) { break }
                // A line of the list set as one (not a block that keeps the page's direction).
                if kind != .blank, Self.codeBlock(at: line.location, in: code) == nil,
                   ![NSAttributedString.Key.typeTable, .typeAtomic, .typeBoard].contains(where: { s.attribute($0, at: line.location, effectiveRange: nil) != nil }) {
                    outside.append(line.location)
                    break
                }
            }
            guard outside.contains(where: { stale($0, rightToLeft) }) else { return }
            // The whole list.
            var end = start
            location = start
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                if line.location > start, ends(Self.listLine(ns, line, code: code), ordered: ordered) { break }
                location = NSMaxRange(line)
                end = location
            }
            result = NSUnionRange(result, NSRange(location: start, length: end - start))
        }
        var location = range.location
        // The line right after the range too: a list may start there that the edit split off.
        while location < ns.length, location <= NSMaxRange(range) {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let direction = lineDirection(ns, line: line, code: code, pass: &pass)
            if direction.inList, let list = pass.list { check(list.start, ordered: list.ordered, direction.rightToLeft) }
        }
        return result
    }

    /// `range` widened over the quote lines with no letter just above and below it: they run as the
    /// nearest line of their quote with one (`quoteRunsRightToLeft`), which may be in the range.
    func extendedOverQuoteDirection(_ range: NSRange, in ns: NSString, code: [NSRange]) -> NSRange {
        guard config.direction == .natural else { return range }
        var start = range.location, end = NSMaxRange(range)
        for _ in 0..<Self.quoteDirectionLines {
            guard start > 0 else { break }
            let line = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            guard Self.isQuoteLine(ns, line, code: code), Self.firstStrongRightToLeft(ns, line) == nil else { break }
            start = line.location
        }
        for _ in 0..<Self.quoteDirectionLines {
            guard end < ns.length else { break }
            let line = ns.lineRange(for: NSRange(location: end, length: 0))
            guard Self.isQuoteLine(ns, line, code: code), Self.firstStrongRightToLeft(ns, line) == nil else { break }
            end = NSMaxRange(line)
        }
        return NSRange(location: start, length: end - start)
    }

    /// Hidden syntax stays hidden in right-to-left text. There the bidi algorithm draws a bracket as
    /// its mirror image (`[` as `]`), and TextKit lays the mirrored glyph out as an ordinary one: shown,
    /// with its width, though the bracket is hidden. A hidden bracket is set left to right instead,
    /// where nothing is mirrored. It takes no room, so the letters around it keep their order.
    ///
    /// A task's box is drawn over its hidden "[ ]", so in a line that runs right to left its text is
    /// embedded right to left: else the brackets, now left to right, would join the text after them
    /// when it is English (one run, laid out left to right) and the box would sit at the text's far end.
    private func keepHiddenBracketsUnmirrored(_ s: NSTextStorage, ns: NSString, range: NSRange) {
        let ltr = NSNumber(value: NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue)
        var paragraph = NSRange(location: NSNotFound, length: 0), rightToLeft = false
        var brackets: [Int] = []
        s.enumerateAttribute(.typeHidden, in: range) { value, run, _ in
            guard value != nil else { return }
            for i in run.location..<NSMaxRange(run) where Self.mirroredBrackets.contains(ns.character(at: i)) {
                if !NSLocationInRange(i, paragraph) {
                    paragraph = ns.paragraphRange(for: NSRange(location: i, length: 0))
                    // As its letters may be laid out, or as the line is (an English item in a list that runs right to left).
                    let runs = config.direction == .rightToLeft
                        || (s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection == .rightToLeft
                    rightToLeft = runs || Self.containsRightToLeft(ns, paragraph)
                    if runs { keepTaskTextBesideItsBox(s, ns: ns, line: NSIntersectionRange(paragraph, range)) }
                }
                if rightToLeft { brackets.append(i) }
            }
        }
        for i in brackets {
            let outer = s.attribute(.writingDirection, at: i, effectiveRange: nil) as? [NSNumber] ?? []
            s.addAttribute(.writingDirection, value: outer + [ltr], range: NSRange(location: i, length: 1))
        }
    }

    /// The text of the task on `line` (one that runs right to left) embedded right to left.
    private func keepTaskTextBesideItsBox(_ s: NSTextStorage, ns: NSString, line: NSRange) {
        guard line.length > 0, let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)),
              m.range(at: 3).location != NSNotFound else { return }
        var end = NSMaxRange(line)
        while end > line.location, ns.character(at: end - 1) == 10 || ns.character(at: end - 1) == 13 { end -= 1 }
        let text = NSRange(location: line.location + m.range.length, length: max(0, end - line.location - m.range.length))
        guard text.length > 0 else { return }
        let rtl = NSNumber(value: NSWritingDirection.rightToLeft.rawValue | NSWritingDirectionFormatType.embedding.rawValue)
        s.enumerateAttribute(.writingDirection, in: text) { value, r, _ in
            s.addAttribute(.writingDirection, value: [rtl] + (value as? [NSNumber] ?? []), range: r)
        }
    }

    /// `( ) < > [ ] { }`: the syntax characters right-to-left text draws mirrored.
    static let mirroredBrackets: Set<unichar> = [40, 41, 60, 62, 91, 93, 123, 125]

    /// A character that may be laid out right to left, or move what is beside it there (the Hebrew,
    /// Arabic, Syriac, Thaana and N'Ko blocks and their presentation forms: letters, and their digits
    /// and punctuation too).
    static func isRightToLeftLetter(_ c: unichar) -> Bool {
        (0x0590...0x08FF).contains(c) || (0xFB1D...0xFDFF).contains(c) || (0xFE70...0xFEFF).contains(c)
    }

    /// Whether `range` has any character in it that may be laid out right to left.
    static func containsRightToLeft(_ ns: NSString, _ range: NSRange) -> Bool {
        for i in range.location..<NSMaxRange(range) where isRightToLeftLetter(ns.character(at: i)) { return true }
        return false
    }

    /// Whether the first strong letter in `line` is a right-to-left one, as the bidi algorithm takes a
    /// paragraph's direction (see `firstStrongRightToLeft`).
    static func startsRightToLeft(_ ns: NSString, _ line: NSRange) -> Bool {
        firstStrongRightToLeft(ns, line) == true
    }

    /// The direction of the first strong character in `range`, as the bidi algorithm finds a
    /// paragraph's (rule P2): true for one of class R or AL (Hebrew and Arabic letters…), false for a
    /// letter of class L (Latin, Greek, Han…), nil when there is none. Digits (Arabic-Indic ones too),
    /// marks, punctuation and spaces are weak or neutral and don't count, and neither do class L's few
    /// characters that aren't letters (Devanagari digits, Roman numerals): a letter decides.
    static func firstStrongRightToLeft(_ ns: NSString, _ range: NSRange) -> Bool? {
        var end = NSMaxRange(range)
        // The paragraph's own text only, up to a paragraph separator (rule P1).
        for j in range.location..<end where paragraphSeparators.contains(ns.character(at: j)) {
            end = j
            break
        }
        // Letters outside the right-to-left scripts are left to right: up to the first character that
        // may be laid out right to left (or set a direction), a letter decides, with no bidi pass.
        var i = range.location
        var pastASCII: Int?
        while i < end {
            let c = ns.character(at: i)
            if c < 0x80 {
                if (65...90).contains(c) || (97...122).contains(c) { return false }
                i += 1
                continue
            }
            if pastASCII == nil { pastASCII = i }
            var scalar = UInt32(c), width = 1
            if UTF16.isLeadSurrogate(c), i + 1 < end, UTF16.isTrailSurrogate(ns.character(at: i + 1)) {
                scalar = 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(ns.character(at: i + 1)) - 0xDC00)
                width = 2
            }
            if mayRunRightToLeft(scalar) { break }
            if let u = Unicode.Scalar(scalar), letters.contains(u) { return false }
            i += width
        }
        guard i < end, let from = pastASCII else { return nil }
        // The rest (from the first character past ASCII) by the bidi algorithm itself: the direction it
        // gives the text, and with a Hebrew letter put after it, whether it had a strong character at
        // all (else the letter decides).
        let rest = ns.substring(with: NSRange(location: from, length: end - from))
        if paragraphRunsRightToLeft(rest) { return true }
        return paragraphRunsRightToLeft(rest + "\u{05D0}") ? nil : false
    }

    /// A character the bidi algorithm may lay out right to left, or that sets a direction: the
    /// right-to-left scripts' blocks (with their digits and punctuation), and the direction marks,
    /// embeddings and isolates.
    static func mayRunRightToLeft(_ scalar: UInt32) -> Bool {
        (0x0590...0x08FF).contains(scalar) || (0xFB1D...0xFDFF).contains(scalar) || (0xFE70...0xFEFF).contains(scalar)
            || (0x200E...0x200F).contains(scalar) || (0x202A...0x202E).contains(scalar) || (0x2066...0x2069).contains(scalar)
            || (0x10800...0x10FFF).contains(scalar) || (0x1E800...0x1EFFF).contains(scalar)
    }

    /// Letters (Unicode's L classes, no marks): left to right, outside `mayRunRightToLeft`. Not the
    /// modifier letters the bidi algorithm takes as neutral (class ON), as it does punctuation (ˈ, ʹ…).
    private static let letters: CharacterSet = {
        var set = CharacterSet.letters.subtracting(.nonBaseCharacters)
        for (a, b) in [(0x02B9, 0x02BA), (0x02C6, 0x02CF), (0x02EC, 0x02EC), (0x0374, 0x0374), (0x2E2F, 0x2E2F),
                       (0xA67F, 0xA67F), (0xA717, 0xA71F), (0xA788, 0xA788)] as [(UInt32, UInt32)] {
            set.remove(charactersIn: Unicode.Scalar(a)!...Unicode.Scalar(b)!)
        }
        return set
    }()

    /// The characters that end a paragraph for the bidi algorithm (class B).
    private static let paragraphSeparators: Set<unichar> = [0x0A, 0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2029]

    /// Whether the bidi algorithm lays `text` (one paragraph's) out right to left: the level it gives a
    /// paragraph separator put after it, which is the paragraph's own (rules P2 and P3, left to right
    /// when no character is strong).
    private static func paragraphRunsRightToLeft(_ text: String) -> Bool {
        let probe = text + "\u{2029}"
        let length = (probe as NSString).length
        guard let attributed = CFAttributedStringCreate(nil, probe as CFString, nil) else { return false }
        var levels = [UInt8](repeating: 0, count: length)
        var directions = [UInt8](repeating: 0, count: length)
        _ = CFAttributedStringGetBidiLevelsAndResolvedDirections(attributed, CFRange(location: 0, length: length),
                                                                 Int8(NSWritingDirection.natural.rawValue), &levels, &directions)
        return levels[length - 1] & 1 == 1
    }

    /// Code and table lines sit flush against each other.
    var tightParagraphStyle: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = max(1.0, config.lineHeight * 0.9)
        p.baseWritingDirection = config.direction.nsDirection
        return p
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font(), .foregroundColor: textColor, .paragraphStyle: paragraphStyle()]
    }

    // MARK: Block scan

    private static let fenceRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*(`{3,}|~{3,})[^\n]*(?:\n(?:[\s\S]*?\n)?[ \t]*\1[ \t]*(?=\n|\z)|[\s\S]*\z)"#,
        options: [.anchorsMatchLines])
    private static let commentRegex = try! NSRegularExpression(pattern: #"(?<!\\)<!--[\s\S]*?(?:-->|\z)"#)

    static func scanBlocks(_ ns: NSString) -> BlockRanges {
        let all = NSRange(location: 0, length: ns.length)
        // Regex scans of a long document cost milliseconds per keystroke. One pass over
        // the characters rules out fences and comments, and finds table lines directly.
        var chars = [unichar](repeating: 0, count: ns.length)
        ns.getCharacters(&chars, range: all)
        var hasFence = false, hasComment = false
        for (i, c) in chars.enumerated() {
            if c == 0x60 || c == 0x7E { hasFence = true }  // ` ~
            else if c == 0x3C, i + 3 < chars.count, chars[i + 1] == 0x21, chars[i + 2] == 0x2D, chars[i + 3] == 0x2D { hasComment = true }
        }
        let code = hasFence ? fenceRegex.matches(in: ns as String, range: all).map(\.range) : []
        let comments = hasComment ? commentRegex.matches(in: ns as String, range: all).map(\.range)
            .filter { c in !code.contains { NSIntersectionRange($0, c).length > 0 } } : []
        let tables = pipeLineBlocks(chars).filter { t in
            guard !code.contains(where: { NSIntersectionRange($0, t).length > 0 }) else { return false }
            let lines = ns.substring(with: t).components(separatedBy: "\n")
            return lines.count >= 2 && MDPattern.tableDivider.firstMatch(in: lines[1], range: NSRange(location: 0, length: (lines[1] as NSString).length)) != nil
        }
        return BlockRanges(code: code, comments: comments, tables: tables)
    }

    /// Runs of consecutive lines whose first non-blank character is `|`
    /// (without the final newline): the candidates for tables.
    private static func pipeLineBlocks(_ chars: [unichar]) -> [NSRange] {
        var blocks: [NSRange] = []
        var start: Int?, end = 0
        var i = 0
        while i < chars.count {
            var j = i
            while j < chars.count, chars[j] == 0x20 || chars[j] == 0x09 { j += 1 }
            var lineEnd = j
            while lineEnd < chars.count, chars[lineEnd] != 0x0A { lineEnd += 1 }
            if j < chars.count, chars[j] == 0x7C {
                if start == nil { start = i }
                end = lineEnd
            } else if let s = start {
                blocks.append(NSRange(location: s, length: end - s))
                start = nil
            }
            i = lineEnd + 1
        }
        if let s = start { blocks.append(NSRange(location: s, length: end - s)) }
        return blocks
    }

    // MARK: Styling

    /// Restyle `range` (expanded to whole paragraphs) of `storage`.
    func style(_ storage: NSTextStorage, range requested: NSRange? = nil, blocks: BlockRanges) {
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        // Clamped by hand: NSIntersectionRange makes an empty range at the very end (a deletion there)
        // {0, 0}, which restyled the first line instead of the last and so laid the whole page out again.
        var range = requested.map { r -> NSRange in
            let location = min(max(0, r.location), full.length)
            return ns.paragraphRange(for: NSRange(location: location, length: min(max(0, r.length), full.length - location)))
        } ?? full
        if range.location == NSNotFound { range = full }
        // A Return splits a paragraph. The suffix inherits the old styling until restyled.
        if let requested, NSMaxRange(requested) <= ns.length,
           ns.rangeOfCharacter(from: .newlines, range: requested).location != NSNotFound {
            range = NSUnionRange(range, ns.paragraphRange(for: NSRange(location: NSMaxRange(requested), length: 0)))
        }
        // A list item's spacing depends on the line after it, so restyle the line above too.
        if range.location > 0 { range = NSUnionRange(range, ns.paragraphRange(for: NSRange(location: range.location - 1, length: 0))) }
        // A list item's continuation lines sit under its text, so they follow it (MarkdownStyler+Outline).
        activeListZoom = listZoom?()
        range = extendedOverContinuations(range, edited: requested, in: ns)
        // Column widths depend on every row, so a table is always restyled whole. So is a table the
        // edit broke up or shortened (found by its styling, which still covers what it was): none of
        // its old rows may keep a table's hidden pipes and grid once they aren't one.
        func probe(_ r: NSRange) -> NSRange {
            NSRange(location: max(0, r.location - 1), length: min(full.length - max(0, r.location - 1), r.length + 2))
        }
        if range.length < full.length {
            var former: [NSRange] = []
            storage.enumerateAttribute(.typeTable, in: probe(range)) { value, run, _ in
                guard value != nil else { return }
                var whole = run
                _ = storage.attribute(.typeTable, at: run.location, longestEffectiveRange: &whole, in: full)
                former.append(whole)
            }
            for t in former { range = NSUnionRange(range, ns.paragraphRange(for: t)) }
        }
        let tables = blocks.tables.filter { NSIntersectionRange($0, probe(range)).length > 0 || NSLocationInRange(range.location, $0) }
        for t in tables { range = NSUnionRange(range, ns.paragraphRange(for: t)) }
        tableMarkers = Dictionary(uniqueKeysWithValues: tables.map { ($0.location, TableMarker()) })
        tableDirections = [:]
        let boards = BoardScanner.blocks(in: ns, comments: blocks.comments)
        range = expandedOverBoards(range, boards: boards, in: ns)
        var directions = DirectionPass()
        range = extendedOverListDirection(range, storage: storage, in: ns, code: blocks.code, pass: &directions)
        range = extendedOverQuoteDirection(range, in: ns, code: blocks.code)

        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: range)

        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, line, enclosing, _ in
            let direction = self.lineDirection(ns, line: line, code: blocks.code, pass: &directions)
            self.lineRunsRightToLeft = direction.rightToLeft == true
            self.styleLine(storage, ns: ns, line: line, enclosing: enclosing, blocks: blocks)
            self.followParagraphDirection(storage, ns: ns, line: line, enclosing: enclosing,
                                          rightToLeft: direction.rightToLeft, inList: direction.inList)
        }
        for t in tables { alignTable(storage, ns: ns, table: t) }
        spaceAfterCodeBlocks(storage, ns: ns, range: range, blocks: blocks)

        for comment in blocks.comments where NSIntersectionRange(comment, range).length > 0 {
            let r = NSIntersectionRange(comment, range)
            storage.addAttributes([
                .foregroundColor: commentColor.dynamicBlend(0.25, with: textColor),
                .backgroundColor: commentColor.dynamicAlpha(0.12),
                .typeComment: true,
            ], range: r)
            addTraits(storage, r, italic: true)
            if NSLocationInRange(comment.location, range) { hideRange(storage, NSRange(location: comment.location, length: 4)) }
            let end = NSMaxRange(comment)
            if comment.length >= 7, ns.substring(with: NSRange(location: end - 3, length: 3)) == "-->", NSLocationInRange(end - 1, range) {
                hideRange(storage, NSRange(location: end - 3, length: 3))
            }
        }
        styleBoards(storage, ns: ns, range: range, boards: boards)
        keepHiddenBracketsUnmirrored(storage, ns: ns, range: range)
        storage.endEditing()
    }

    /// The line after a code block keeps the gap a paragraph leaves after itself: the block's
    /// hidden closing fence has none, so without this the next line sits right under the block.
    private func spaceAfterCodeBlocks(_ s: NSTextStorage, ns: NSString, range: NSRange, blocks: BlockRanges) {
        guard config.paragraphSpacing else { return }
        let gap = config.fontSize * 0.5
        for block in blocks.code where s.attribute(.typeCodeBlock, at: block.location, effectiveRange: nil) != nil {
            let end = NSMaxRange(block)
            let next = end + 1
            guard end < ns.length, ns.character(at: end) == 10, next < ns.length, NSLocationInRange(next, range) else { continue }
            let current = (s.attribute(.paragraphStyle, at: next, effectiveRange: nil) as? NSParagraphStyle) ?? paragraphStyle()
            guard current.paragraphSpacingBefore < gap, let p = current.mutableCopy() as? NSMutableParagraphStyle else { continue }
            p.paragraphSpacingBefore = gap
            s.addAttribute(.paragraphStyle, value: p, range: NSIntersectionRange(ns.paragraphRange(for: NSRange(location: next, length: 0)), range))
        }
    }

    private func styleLine(_ s: NSTextStorage, ns: NSString, line: NSRange, enclosing: NSRange, blocks: BlockRanges) {
        // Fenced code blocks
        if let block = blocks.code.first(where: { NSIntersectionRange($0, enclosing).length > 0 || NSLocationInRange(line.location, $0) }) {
            if styleDiagramLine(s, ns: ns, line: line, enclosing: enclosing, block: block) { return }
            // Nested under a list item, the block sits under the item's text, its background too.
            let nesting = nestedCodeIndent(s, ns: ns, block: block)
            func indented(_ style: NSParagraphStyle) -> NSParagraphStyle {
                guard let nesting, let p = style.mutableCopy() as? NSMutableParagraphStyle else { return style }
                p.headIndent = nesting.indent
                p.firstLineHeadIndent = nesting.indent
                return p
            }
            s.addAttributes([.font: font(mono: true), .backgroundColor: codeBackground, .typeCode: true,
                             .typeCodeBlock: true, .paragraphStyle: indented(tightParagraphStyle)], range: enclosing)
            let text = ns.substring(with: line)
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let isFence = line.location == block.location || ((trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")) && NSMaxRange(line) >= NSMaxRange(block) - 1)
            if isFence {
                s.addAttribute(.foregroundColor, value: syntaxColor, range: line)
                hideRange(s, line)
                if line.length > 0 { s.addAttribute(.typeAtomic, value: AtomicKind.fence.rawValue, range: line) }
                let p = NSMutableParagraphStyle()
                p.lineHeightMultiple = 0.45
                // The page's direction, as the block's other lines have (so its background is one box).
                p.baseWritingDirection = config.direction.nsDirection
                s.addAttribute(.paragraphStyle, value: indented(p), range: enclosing)
            }
            let nestingChars = nesting.map { Self.leadingBlankChars(ns, line, columns: $0.columns) } ?? 0
            hideRange(s, NSRange(location: line.location, length: max(zoomHiddenIndent(ns, line: line), nestingChars)), prefix: true)
            return
        }
        // A blank line is a full body line (base attributes), so the caret sits
        // exactly where the first character typed on it will appear.
        guard line.length > 0 else { return }
        let text = ns.substring(with: line)
        let textRange = NSRange(location: 0, length: (text as NSString).length)
        var contentStart = line.location

        // Block images
        if let m = MDPattern.blockImage.firstMatch(in: text, range: textRange), styleImageLine(s, text: text as NSString, match: m, line: line, enclosing: enclosing) {
            return
        }

        // Headings
        if let m = MDPattern.heading.firstMatch(in: text, range: textRange) {
            let level = m.range(at: 1).length
            let scales: [CGFloat] = [1.85, 1.5, 1.28, 1.14, 1.05, 1.0]
            let scale = scales[level - 1]
            s.addAttributes([
                .font: font(scale: scale, bold: true, heading: true),
                .paragraphStyle: paragraphStyle(spacingBefore: config.fontSize * (level <= 2 ? 0.9 : 0.5), scale: scale),
                .typeHeading: level,
            ], range: line)
            marker(s, NSRange(location: line.location, length: m.range.length), prefix: true)
            styleInline(s, ns: ns, range: NSRange(location: line.location + m.range.length, length: line.length - m.range.length))
            return
        }

        // Horizontal rule
        if MDPattern.rule.firstMatch(in: text, range: textRange) != nil {
            s.addAttributes([.foregroundColor: syntaxColor, .kern: config.fontSize * 0.4], range: line)
            hideRange(s, line)
            s.addAttributes([.typeRule: true, .typeAtomic: AtomicKind.rule.rawValue], range: line)
            // Nested under a list item, the rule runs from the item's text (its paragraph's indent and
            // direction say where), as the item's other lines do.
            if let nesting = nestedCodeIndent(s, ns: ns, block: line), nesting.indent > 0 {
                let p = paragraphStyle(headIndent: nesting.indent, firstLineIndent: nesting.indent).mutableCopy() as! NSMutableParagraphStyle
                p.baseWritingDirection = lineRunsRightToLeft ? .rightToLeft : .leftToRight
                s.addAttribute(.paragraphStyle, value: p, range: enclosing)
            }
            return
        }

        // Tables
        if let table = blocks.tables.first(where: { NSLocationInRange(line.location, $0) }) {
            styleTableRow(s, ns: ns, text: text, line: line, enclosing: enclosing, table: table)
            return
        }
        if text.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            s.addAttribute(.font, value: font(scale: 0.95, mono: true), range: line)
            s.addAttribute(.paragraphStyle, value: tightParagraphStyle, range: enclosing)
            for m in MDPattern.pipe.matches(in: text, range: textRange) {
                s.addAttribute(.foregroundColor, value: syntaxColor, range: NSRange(location: line.location + m.range.location, length: m.range.length))
            }
            if MDPattern.tableDivider.firstMatch(in: text, range: textRange) != nil {
                s.addAttribute(.foregroundColor, value: syntaxColor, range: line)
            }
            styleInline(s, ns: ns, range: line)
            return
        }

        // Block quotes
        if let m = MDPattern.quote.firstMatch(in: text, range: textRange) {
            let markerRange = NSRange(location: line.location, length: m.range.length)
            s.addAttribute(.foregroundColor, value: mutedColor, range: line)
            addTraits(s, line, italic: true)
            marker(s, markerRange, prefix: true)
            s.addAttribute(.typeQuoteBar, value: true, range: enclosing)
            let indent = config.fontSize * 1.1
            s.addAttribute(.paragraphStyle, value: paragraphStyle(headIndent: indent, firstLineIndent: indent), range: enclosing)
            contentStart = NSMaxRange(markerRange)
        }
        // Lists & tasks
        else if let m = MDPattern.list.firstMatch(in: text, range: textRange) {
            if activeListZoom?.title.location == line.location {
                return styleZoomTitle(s, ns: ns, line: line, enclosing: enclosing, match: m)
            }
            let hiddenIndent = zoomHiddenIndent(ns, line: line)
            let markerRange = NSRange(location: line.location, length: m.range.length)
            let bullet = NSRange(location: line.location + m.range(at: 2).location, length: m.range(at: 2).length)
            let isTask = m.range(at: 3).location != NSNotFound
            s.addAttribute(.foregroundColor, value: accentColor, range: bullet)
            var visiblePrefix = ns.substring(with: markerRange)

            if isTask {
                let box = NSRange(location: line.location + m.range(at: 3).location, length: m.range(at: 3).length)
                s.addAttribute(.foregroundColor, value: accentColor, range: box)
                let done = (text as NSString).substring(with: m.range(at: 3)).lowercased().contains("x")
                if done {
                    let rest = NSRange(location: NSMaxRange(markerRange), length: NSMaxRange(line) - NSMaxRange(markerRange))
                    s.addAttributes([.foregroundColor: mutedColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest)
                }
                // "- [ ] " → checkbox glyph: hide the bullet and brackets, draw the box over the middle char.
                let indentLen = m.range(at: 1).length
                hideRange(s, NSRange(location: line.location + indentLen, length: box.location - line.location - indentLen), prefix: true)
                hideRange(s, NSRange(location: box.location, length: 1), prefix: true)
                hideRange(s, NSRange(location: box.location + 2, length: 1), prefix: true)
                let mid = NSRange(location: box.location + 1, length: 1)
                let boxWidth = config.fontSize * 1.25
                let charWidth = (ns.substring(with: mid) as NSString).size(withAttributes: [.font: font()]).width
                s.addAttributes([.foregroundColor: NSColor.clear, .typeTaskBox: done, .kern: boxWidth - charWidth, .typeHiddenPrefix: true], range: mid)
                // The whitespace after "]" belongs to the prefix (caret never lands before it).
                let trailing = NSRange(location: box.location + 3, length: max(0, box.length - 3))
                s.addAttribute(.typeHiddenPrefix, value: true, range: trailing)
                let markerWidth = boxWidth + (ns.substring(with: trailing) as NSString).size(withAttributes: [.font: font()]).width
                indentList(s, indent: NSRange(location: line.location, length: m.range(at: 1).length), markerWidth: markerWidth, enclosing: enclosing, hidden: hiddenIndent)
                styleInline(s, ns: ns, range: NSRange(location: NSMaxRange(markerRange), length: NSMaxRange(line) - NSMaxRange(markerRange)))
                return
            } else if "-*+".contains(ns.substring(with: bullet)) {
                s.addAttribute(.typeGlyph, value: "•", range: bullet)
                visiblePrefix = visiblePrefix.replacingOccurrences(of: ns.substring(with: bullet), with: "•")
                // Give "• " the width of "1. " so bulleted and numbered text start together, a word-gap
                // from the bullet (the old checkbox-wide gap read as an extra space).
                let natural = ((visiblePrefix as NSString).substring(from: m.range(at: 1).length) as NSString).size(withAttributes: [.font: font()]).width
                let target = ("1. " as NSString).size(withAttributes: [.font: font()]).width
                if target > natural { s.addAttribute(.kern, value: target - natural, range: bullet) }
            }
            // The text sits a little further from its bullet or number than a word-gap, so the ring a
            // folded item shows (and the halo under the pointer) has room between them.
            let last = NSRange(location: NSMaxRange(bullet) - 1, length: 1)
            let kerned = (s.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat) ?? 0
            s.addAttribute(.kern, value: kerned + listMarkerGap, range: last)
            let indentLength = m.range(at: 1).length
            let markerText = (visiblePrefix as NSString).substring(from: indentLength)
            var markerWidth = (markerText as NSString).size(withAttributes: [.font: font()]).width
            for i in bullet.location..<NSMaxRange(bullet) {
                if let kern = s.attribute(.kern, at: i, effectiveRange: nil) as? CGFloat { markerWidth += kern }
            }
            // Right to left a glyph's kerning lands on its right, between the margin and the bullet:
            // there it goes on the space after the bullet instead, so the bullet keeps to the margin
            // and the gap faces the text, as left to right.
            let space = NSMaxRange(bullet)
            if space < NSMaxRange(markerRange), ns.character(at: space) == 32, lineRunsRightToLeft,
               let kern = s.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat {
                s.removeAttribute(.kern, range: last)
                s.addAttribute(.kern, value: kern, range: NSRange(location: space, length: 1))
            }
            indentList(s, indent: NSRange(location: line.location, length: indentLength), markerWidth: markerWidth, enclosing: enclosing, hidden: hiddenIndent)
            contentStart = NSMaxRange(markerRange)
        }
        // Lines indented under a list item
        else if let start = styleContinuationLine(s, ns: ns, line: line, enclosing: enclosing) {
            contentStart = start
        }

        styleInline(s, ns: ns, range: NSRange(location: contentStart, length: NSMaxRange(line) - contentStart))
    }

    /// Indents a list item: the item sits `listIndent` in from the margin, each
    /// nesting level (a tab or four spaces) steps in by `levelIndent`, and wrapped
    /// lines align with the text after the marker. The first `hidden` characters of the indentation
    /// are hidden (in a zoomed list item, what nests its lines under it).
    private func indentList(_ s: NSTextStorage, indent: NSRange, markerWidth: CGFloat, enclosing: NSRange, hidden: Int = 0) {
        let base = (config.fontSize * 1.2).rounded()
        let level = (config.fontSize * 1.5).rounded()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font()]).width
        let ns = s.string as NSString
        var leading: CGFloat = 0
        let hidden = min(hidden, indent.length)
        hideRange(s, NSRange(location: indent.location, length: hidden), prefix: true)
        for i in (indent.location + hidden)..<NSMaxRange(indent) {
            if ns.character(at: i) == 9 {
                leading = (leading / level).rounded(.down) * level + level
            } else {
                s.addAttribute(.kern, value: level / 4 - spaceWidth, range: NSRange(location: i, length: 1))
                leading += level / 4
            }
        }
        let p = paragraphStyle(headIndent: base + leading + markerWidth, firstLineIndent: base).mutableCopy() as! NSMutableParagraphStyle
        p.tabStops = (1...12).map { NSTextTab(textAlignment: .natural, location: base + CGFloat($0) * level) }
        p.defaultTabInterval = level
        // Items of one list sit close together, like Word and Notes; the gap comes after the list.
        if continuesList(after: enclosing, in: ns) { p.paragraphSpacing = (config.fontSize * 0.2).rounded() }
        s.addAttribute(.paragraphStyle, value: p, range: enclosing)
    }

    /// Renders an image line as a block (glyphs hidden, height reserved for the overlay view).
    private func styleImageLine(_ s: NSTextStorage, text: NSString, match m: NSTextCheckingResult, line: NSRange, enclosing: NSRange) -> Bool {
        let alt = text.substring(with: m.range(at: 1))
        let path = text.substring(with: m.range(at: 2))
        var width: CGFloat?
        if m.range(at: 3).location != NSNotFound {
            width = ImageSpec.width(fromTitle: text.substring(with: m.range(at: 3)))
        }
        guard let image = imageProvider?(path), image.size.width > 0 else { return false }
        // Nested under a list item it starts at the item's text and has the rest of the column; it
        // keeps to the side its list runs from (a top-level one to the page's).
        let nesting = nestedCodeIndent(s, ns: s.string as NSString, block: line)
        let inset = nesting?.indent ?? 0
        let rightToLeft = nesting != nil ? lineRunsRightToLeft : config.direction == .rightToLeft
        let maxWidth = max(80, columnWidth - inset)
        let w = min(width ?? image.size.width, maxWidth)
        let size = CGSize(width: w.rounded(), height: (w * image.size.height / image.size.width).rounded())
        let spec = ImageSpec(alt: alt, path: path, width: width, displaySize: size, inset: inset, rightToLeft: rightToLeft)

        s.addAttributes([.typeHidden: true, .typeImage: spec, .typeAtomic: AtomicKind.image.rawValue], range: line)
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = size.height + 16
        p.maximumLineHeight = size.height + 16
        p.paragraphSpacing = config.paragraphSpacing ? config.fontSize * 0.5 : 0
        p.baseWritingDirection = config.direction.nsDirection
        s.addAttribute(.paragraphStyle, value: p, range: enclosing)
        return true
    }

    // MARK: Tables

    /// Cell padding on each side of a table cell.
    var tableCellPadding: CGFloat { (config.fontSize * 0.6).rounded() }

    /// Vertical padding above and below the text of each table row.
    static func tableRowPadding(fontSize: CGFloat) -> CGFloat { (fontSize * 0.42).rounded() }

    private static func width(of text: String, in font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func tableFont(header: Bool) -> NSFont {
        font(bold: header)
    }

    /// A table row: an even grid (pipes become cell
    /// borders, the `---` row a hairline).
    private func styleTableRow(_ s: NSTextStorage, ns: NSString, text: String, line: NSRange, enclosing: NSRange, table: NSRange) {
        let isHeader = line.location == table.location
        let isDivider = !isHeader && MDPattern.tableDivider.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
        let marker = tableMarkers[table.location] ?? TableMarker()
        tableMarkers[table.location] = marker
        s.addAttributes([.font: tableFont(header: isHeader), .typeTable: marker], range: enclosing)
        let p = NSMutableParagraphStyle()
        // One direction for the whole table, so its rows line up (each row's own letters would turn
        // some of them); nested under a list item, it sits under the item's text.
        let nesting = nestedCodeIndent(s, ns: ns, block: table)
        let rightToLeft = tableRunsRightToLeft(ns, table: table, nested: nesting != nil)
        p.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        p.headIndent = nesting?.indent ?? 0
        p.firstLineHeadIndent = nesting?.indent ?? 0
        p.lineBreakMode = .byClipping
        if isDivider {
            p.minimumLineHeight = 1
            p.maximumLineHeight = 1
            s.addAttribute(.paragraphStyle, value: p, range: enclosing)
            hideRange(s, line)
            s.addAttribute(.typeAtomic, value: AtomicKind.tableDivider.rawValue, range: line)
            return
        }
        let pad = Self.tableRowPadding(fontSize: config.fontSize)
        p.paragraphSpacingBefore = pad
        p.paragraphSpacing = pad
        p.lineHeightMultiple = 1.05
        s.addAttribute(.paragraphStyle, value: p, range: enclosing)
        // Indentation before the first border takes no room, so every row starts at the margin (nested
        // under an item, at its text: the paragraph's indent), whichever way the table runs.
        let lead = Self.leadingBlanks(ns, line)
        if lead.chars > 0, !lead.blank { hideRange(s, NSRange(location: line.location, length: lead.chars), prefix: true) }
        let pipeFont = tableFont(header: false)
        // A hidden pipe is drawn as a space with the pipe's advance: the grid
        // owns the borders, and no temporary colour (focus dimming, typing
        // fades) can bring the glyph back.
        let pipeKern = Self.width(of: "|", in: pipeFont) - Self.width(of: " ", in: pipeFont)
        // A border is a strong character of the table's direction, so cells keep their order whatever
        // their letters are (a neutral pipe between two Hebrew cells would join them, swapped, in a
        // table laid out left to right, and digits in one laid out right to left).
        let border = NSNumber(value: (rightToLeft ? NSWritingDirection.rightToLeft : .leftToRight).rawValue | NSWritingDirectionFormatType.override.rawValue)
        for i in Self.pipes(in: text) {
            // Same pipe width in every row (a bold header pipe is wider), so borders line up.
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.clear, .font: pipeFont, .writingDirection: [border]]
            attributes[.typeGlyph] = " "; attributes[.kern] = pipeKern
            s.addAttributes(attributes, range: NSRange(location: line.location + i, length: 1))
        }
        if isDivider {
            s.addAttribute(.foregroundColor, value: syntaxColor, range: line)
            return
        }
        styleInline(s, ns: ns, range: line)
    }

    /// Whether `table` is laid out right to left: as the page is set; with Automatic, nested under a
    /// list item as the item's list runs (it is the item's), else as the first letter in it does.
    private func tableRunsRightToLeft(_ ns: NSString, table: NSRange, nested: Bool) -> Bool {
        switch config.direction {
        case .rightToLeft: return true
        case .leftToRight: return false
        case .natural: break
        }
        if nested { return lineRunsRightToLeft }
        if let known = tableDirections[table.location] { return known }
        var rightToLeft = false
        var at = table.location
        while at < NSMaxRange(table) {
            let row = ns.lineRange(for: NSRange(location: at, length: 0))
            if let strong = Self.firstStrongRightToLeft(ns, row) { rightToLeft = strong; break }
            at = NSMaxRange(row)
        }
        tableDirections[table.location] = rightToLeft
        return rightToLeft
    }

    /// Offsets of the cell-border pipes in a table row (escaped `\|` and pipes in code are skipped).
    static func pipes(in row: String) -> [Int] {
        let ns = row as NSString
        let (escapes, code) = MarkdownEscapes.scan(ns)
        let escaped = Set(escapes.map { $0 + 1 })
        return (0..<ns.length).filter { i in
            ns.character(at: i) == 124 && !escaped.contains(i) && !code.contains { NSLocationInRange(i, $0) }
        }
    }

    /// The cells of a table row (offsets into `row`). Whitespace after the last
    /// border is not a cell.
    static func tableCells(inRow row: NSString) -> [TableCell] {
        let pipes = pipes(in: row as String)
        var cells: [TableCell] = []
        for (n, p) in pipes.enumerated() {
            let closed = n + 1 < pipes.count
            let end = closed ? pipes[n + 1] : row.length
            var a = p + 1, b = end
            while a < b, isBlank(row.character(at: a)) { a += 1 }
            while b > a, isBlank(row.character(at: b - 1)) { b -= 1 }
            guard closed || a < b else { continue }
            let segment = NSRange(location: p + 1, length: end - p - 1)
            if a == b {
                // An empty cell: the caret goes after its first space, where typed text starts.
                let c = segment.location + min(1, segment.length)
                cells.append(TableCell(pipe: p, segment: segment, lead: NSRange(location: p + 1, length: c - p - 1),
                                       content: NSRange(location: c, length: 0), trail: NSRange(location: c, length: end - c), closed: closed))
            } else {
                cells.append(TableCell(pipe: p, segment: segment, lead: NSRange(location: p + 1, length: a - p - 1),
                                       content: NSRange(location: a, length: b - a), trail: NSRange(location: b, length: end - b), closed: closed))
            }
        }
        return cells
    }

    /// Pads every cell with kerning so the columns line up: text starts one
    /// padding after its left border, and the cell is filled out to its column
    /// width after the text (on its trailing whitespace when it has some).
    private func alignTable(_ s: NSTextStorage, ns: NSString, table: NSRange) {
        guard NSMaxRange(table) <= ns.length else { return }
        var rows: [(line: NSRange, cells: [TableCell])] = []
        var loc = table.location
        var divider = false
        while loc < NSMaxRange(table) {
            var line = ns.lineRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(line)
            if line.length > 0, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
            let text = ns.substring(with: line) as NSString
            if rows.count == 1, !divider, MDPattern.tableDivider.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) != nil {
                divider = true
                continue
            }
            rows.append((line, Self.tableCells(inRow: text).map { $0.offset(by: line.location) }))
        }
        let columns = rows.map { $0.cells.count }.max() ?? 0
        guard columns > 0 else { return }
        var widths = [CGFloat](repeating: (config.fontSize * 3).rounded(), count: columns)
        for row in rows {
            for (c, cell) in row.cells.enumerated() {
                widths[c] = max(widths[c], visibleWidth(s, cell.content).rounded(.up))
            }
        }
        let pad = tableCellPadding
        let style = s.attribute(.paragraphStyle, at: table.location, effectiveRange: nil) as? NSParagraphStyle
        let rightToLeft = style?.baseWritingDirection == .rightToLeft
        for row in rows {
            if rightToLeft {
                // Right to left a glyph's kerning lands on its right, the side the row starts from. So
                // every border carries it all: the padding before its cell's text, and the fill of the
                // cell before it (its own right), which then ends where that cell's column does.
                for (c, cell) in row.cells.enumerated() {
                    var kern = pad - visibleWidth(s, cell.lead)
                    if c > 0 { kern += widths[c - 1] + pad - visibleWidth(s, row.cells[c - 1].content) - visibleWidth(s, row.cells[c - 1].trail) }
                    addKern(s, at: cell.pipe, kern)
                }
                if let last = row.cells.last, last.closed, NSMaxRange(last.segment) < NSMaxRange(row.line) {
                    let c = row.cells.count - 1
                    addKern(s, at: NSMaxRange(last.segment), widths[c] + pad - visibleWidth(s, last.content) - visibleWidth(s, last.trail))
                }
                continue
            }
            for (c, cell) in row.cells.enumerated() {
                addKern(s, at: cell.pipe, pad - visibleWidth(s, cell.lead))
                guard cell.closed else { continue }
                let fill = widths[c] + pad - visibleWidth(s, cell.content) - visibleWidth(s, cell.trail)
                if let last = lastVisibleCharacter(s, in: cell.trail) {
                    addKern(s, at: last, fill)
                } else {
                    // Nothing between the text (or an empty cell's caret position) and the border: the
                    // character before carries the fill, and the caret after it is drawn without it.
                    let carrier = lastVisibleCharacter(s, in: cell.content) ?? lastVisibleCharacter(s, in: cell.lead) ?? cell.pipe
                    addKern(s, at: carrier, fill)
                    s.addAttribute(.typeTableFill, value: fill, range: NSRange(location: carrier, length: 1))
                }
            }
        }
        let pipeWidth = Self.width(of: "|", in: tableFont(header: false))
        var borders: [CGFloat] = [(pipeWidth / 2).rounded()]
        for w in widths { borders.append(borders[borders.count - 1] + pipeWidth + 2 * pad + w) }
        s.addAttribute(.typeTableLayout, value: TableLayout(borders: borders.map { $0.rounded() }, indent: style?.headIndent ?? 0, rightToLeft: rightToLeft), range: table)
    }

    private static func isBlank(_ c: unichar) -> Bool { c == 32 || c == 9 }

    private func addKern(_ s: NSTextStorage, at index: Int, _ amount: CGFloat) {
        let current = (s.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat) ?? 0
        s.addAttribute(.kern, value: current + amount, range: NSRange(location: index, length: 1))
    }

    private func lastVisibleCharacter(_ s: NSTextStorage, in range: NSRange) -> Int? {
        var i = NSMaxRange(range) - 1
        while i >= range.location {
            if s.attribute(.typeHidden, at: i, effectiveRange: nil) == nil { return i }
            i -= 1
        }
        return nil
    }

    /// Width of the characters in `range` that are actually drawn. Measured without the paragraph's
    /// style: in a paragraph laid out right to left, trailing blanks measure nothing (a cell's padding
    /// spaces among them), though they take their room in the row.
    private func visibleWidth(_ s: NSTextStorage, _ range: NSRange) -> CGFloat {
        guard range.length > 0 else { return 0 }
        var width: CGFloat = 0
        s.enumerateAttribute(.typeHidden, in: range) { hidden, run, _ in
            guard hidden == nil else { return }
            let piece = NSMutableAttributedString(attributedString: s.attributedSubstring(from: run))
            piece.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: piece.length))
            width += piece.size().width
        }
        return width
    }

    func styleInline(_ s: NSTextStorage, ns: NSString, range: NSRange) {
        guard range.length > 0 else { return }
        let source = ns.substring(with: range)
        // Escaped characters are hidden behind placeholders so no pattern can use them as syntax.
        // Page links too: they are styled on their own (MarkdownStyler+PageLinks).
        let pageLinks = PageLinks.links(inLine: source)
        let str = Self.masking(pageLinks, in: MarkdownEscapes.masked(source))
        let base = range.location
        let all = NSRange(location: 0, length: (str as NSString).length)
        func at(_ r: NSRange) -> NSRange { NSRange(location: r.location + base, length: r.length) }
        for e in MarkdownEscapes.scan(source as NSString).escapes {
            let r = NSRange(location: base + e, length: 1)
            hideRange(s, r)
            s.addAttribute(.typeEscape, value: true, range: r)
        }
        var codeSpans: [NSRange] = []

        for m in MDPattern.codeSpan.matches(in: str, range: all) {
            let r = at(m.range)
            codeSpans.append(r)
            s.addAttributes([.font: font(mono: true), .backgroundColor: codeBackground, .typeCode: true], range: r)
            let tick = m.range(at: 1).length
            marker(s, NSRange(location: r.location, length: tick))
            marker(s, NSRange(location: NSMaxRange(r) - tick, length: tick))
        }
        func outsideCode(_ r: NSRange) -> Bool { !codeSpans.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in MDPattern.boldItalic.matches(in: str, range: all) where outsideCode(at(m.range)) {
            let r = at(m.range)
            addTraits(s, r, bold: true, italic: true)
            marker(s, NSRange(location: r.location, length: 3))
            marker(s, NSRange(location: NSMaxRange(r) - 3, length: 3))
        }
        for regex in [MDPattern.boldStar, MDPattern.boldUnderscore] {
            for m in regex.matches(in: str, range: all) where outsideCode(at(m.range)) {
                let r = at(m.range)
                addTraits(s, r, bold: true)
                marker(s, NSRange(location: r.location, length: 2))
                marker(s, NSRange(location: NSMaxRange(r) - 2, length: 2))
            }
        }
        for regex in [MDPattern.italicStar, MDPattern.italicUnderscore] {
            for m in regex.matches(in: str, range: all) where outsideCode(at(m.range)) {
                let r = at(m.range)
                addTraits(s, r, italic: true)
                marker(s, NSRange(location: r.location, length: 1))
                marker(s, NSRange(location: NSMaxRange(r) - 1, length: 1))
            }
        }
        for m in MDPattern.strike.matches(in: str, range: all) where outsideCode(at(m.range)) {
            let r = at(m.range)
            s.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: mutedColor], range: r)
            marker(s, NSRange(location: r.location, length: 2))
            marker(s, NSRange(location: NSMaxRange(r) - 2, length: 2))
        }
        for m in MDPattern.highlight.matches(in: str, range: all) where outsideCode(at(m.range)) {
            let r = at(m.range)
            s.addAttribute(.backgroundColor, value: palette.highlight, range: r)
            marker(s, NSRange(location: r.location, length: 2))
            marker(s, NSRange(location: NSMaxRange(r) - 2, length: 2))
        }
        var linkRanges: [NSRange] = []
        // A link's syntax is outside code; code inside its label is fine.
        func linkOutsideCode(_ m: NSTextCheckingResult) -> Bool {
            let whole = at(m.range), label = at(m.range(at: 2))
            return !codeSpans.contains { NSIntersectionRange($0, whole).length > 0 && !($0.location >= label.location && NSMaxRange($0) <= NSMaxRange(label)) }
        }
        for m in MDPattern.link.matches(in: str, range: all) where linkOutsideCode(m) {
            let whole = at(m.range)
            linkRanges.append(whole)
            let isImage = m.range(at: 1).length > 0
            let label = at(m.range(at: 2))
            dim(s, whole)
            s.addAttribute(.foregroundColor, value: isImage ? mutedColor : accentColor, range: label)
            if !isImage {
                s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: label)
                s.addAttribute(.underlineColor, value: accentColor.dynamicAlpha(0.35), range: label)
            }
            let urlRange = at(m.range(at: 3))
            let url = MarkdownEscapes.unescaped(ns.substring(with: urlRange))
            let scheme = LinkDisplay.schemeLength(url)
            if label.length == 0, !isImage, scheme < urlRange.length {
                // No label: the address (without its scheme) stands in for it.
                let shown = NSRange(location: urlRange.location + scheme, length: urlRange.length - scheme)
                hideRange(s, NSRange(location: whole.location, length: shown.location - whole.location))
                hideRange(s, NSRange(location: NSMaxRange(shown), length: NSMaxRange(whole) - NSMaxRange(shown)))
                s.addAttributes([.foregroundColor: accentColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                 .underlineColor: accentColor.dynamicAlpha(0.35)], range: shown)
                s.addAttribute(.typeLink, value: url, range: whole)
                s.addAttribute(.toolTip, value: url, range: shown)
                continue
            }
            hideRange(s, NSRange(location: whole.location, length: label.location - whole.location))
            hideRange(s, NSRange(location: NSMaxRange(label), length: NSMaxRange(whole) - NSMaxRange(label)))
            s.addAttribute(.typeLink, value: url, range: whole)
            s.addAttribute(.toolTip, value: url, range: label)
        }
        for m in MDPattern.bareURL.matches(in: str, range: all) where outsideCode(at(m.range)) && !linkRanges.contains(where: { NSIntersectionRange($0, at(m.range)).length > 0 }) {
            s.addAttributes([.foregroundColor: accentColor, .typeLink: MarkdownEscapes.unescaped(ns.substring(with: at(m.range)))], range: at(m.range))
        }
        stylePageLinks(s, pageLinks, base: base)
    }

    /// A syntax marker: dimmed and hidden.
    func marker(_ s: NSTextStorage, _ r: NSRange, prefix: Bool = false) {
        dim(s, r)
        hideRange(s, r, prefix: prefix)
    }

    func hideRange(_ s: NSTextStorage, _ r: NSRange, prefix: Bool = false) {
        guard r.length > 0 else { return }
        s.addAttribute(.typeHidden, value: true, range: r)
        if prefix { s.addAttribute(.typeHiddenPrefix, value: true, range: r) }
    }

    func dim(_ s: NSTextStorage, _ r: NSRange) {
        s.addAttribute(.foregroundColor, value: syntaxColor, range: r)
    }

    /// Adds bold/italic traits to whatever fonts are already in `range`.
    func addTraits(_ s: NSTextStorage, _ range: NSRange, bold: Bool = false, italic: Bool = false) {
        s.enumerateAttribute(.font, in: range) { value, sub, _ in
            guard let f = value as? NSFont else { return }
            s.addAttribute(.font, value: FontResolver.adding(bold: bold, italic: italic, to: f), range: sub)
        }
    }
}

// MARK: - Patterns

enum MDPattern {
    static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})[ \t]+"#)
    static let rule = try! NSRegularExpression(pattern: #"^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    static let quote = try! NSRegularExpression(pattern: #"^[ \t]*(?:>[ \t]?)+"#)
    static let list = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d+[.)])[ \t]+(\[[ xX]\][ \t]+)?"#)
    static let pipe = try! NSRegularExpression(pattern: #"\|"#)
    static let tableDivider = try! NSRegularExpression(pattern: #"^[ \t]*\|?[ \t]*:?-{2,}:?[ \t]*(\|[ \t]*:?-{2,}:?[ \t]*)*\|?[ \t]*$"#)
    static let codeSpan = try! NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    static let boldItalic = try! NSRegularExpression(pattern: #"(\*\*\*|___)(?=\S)(.+?)(?<=\S)\1"#)
    static let boldStar = try! NSRegularExpression(pattern: #"(?<!\*)\*\*(?=\S)(.+?)(?<=\S)\*\*(?!\*)"#)
    static let boldUnderscore = try! NSRegularExpression(pattern: #"(?<![_\w])__(?=\S)(.+?)(?<=\S)__(?![_\w])"#)
    /// `*` emphasis may sit inside a word (`I*ncome/Expe*nses`), as in CommonMark; `_` may not.
    static let italicStar = try! NSRegularExpression(pattern: #"(?<!\*)\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?!\*)"#)
    static let italicUnderscore = try! NSRegularExpression(pattern: #"(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#)
    static let strike = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)
    static let highlight = try! NSRegularExpression(pattern: #"==(?=\S)(.+?)(?<=\S)=="#)
    static let link = try! NSRegularExpression(pattern: #"(!?)\[([^\]\n]*)\]\(([^)\s]+)(?:[ \t]+"[^"\n]*")?\)"#)
    static let blockImage = try! NSRegularExpression(pattern: #"^[ \t]*!\[([^\]\n]*)\]\(([^)\s]+)(?:[ \t]+"([^"\n]*)")?\)[ \t]*$"#)
    static let bareURL = try! NSRegularExpression(pattern: #"\bhttps?://[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]"#)
}

extension NSColor {
    /// Like `withAlphaComponent`, but stays dynamic: the base color is resolved
    /// against whichever appearance the text is drawn in.
    func dynamicAlpha(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = self
            appearance.performAsCurrentDrawingAppearance {
                resolved = (self.usingColorSpace(.sRGB) ?? self).withAlphaComponent(alpha)
            }
            return resolved
        }
    }

    /// Like `dynamicAlpha`, but scales the color's own alpha (dimmed syntax stays dimmer).
    func dynamicAlphaScaled(_ factor: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = self
            appearance.performAsCurrentDrawingAppearance {
                let c = self.usingColorSpace(.sRGB) ?? self
                resolved = c.withAlphaComponent(c.alphaComponent * factor)
            }
            return resolved
        }
    }

    /// Appearance-aware `blended(withFraction:of:)`.
    func dynamicBlend(_ fraction: CGFloat, with other: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = self
            appearance.performAsCurrentDrawingAppearance {
                let a = self.usingColorSpace(.sRGB) ?? self
                let b = other.usingColorSpace(.sRGB) ?? other
                resolved = a.blended(withFraction: fraction, of: b) ?? a
            }
            return resolved
        }
    }
}
