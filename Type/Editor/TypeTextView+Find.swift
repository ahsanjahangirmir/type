import AppKit

/// Find (⌘F) searches the text as it reads, not its Markdown: `snake_case` and
/// `a*b` match though they're stored escaped, and a phrase matches across bold,
/// italics and links. Replace writes literal text the way typing does, keeping
/// the formatting around it whole.
final class DrawnTextFinderClient: NSObject, NSTextFinderClient {
    private weak var textView: TypeTextView?
    /// The drawn text, and for each of its characters (plus its end) the source index.
    private var cached: (text: NSString, map: [Int])?

    init(textView: TypeTextView) {
        self.textView = textView
        super.init()
    }

    func invalidate() { cached = nil }

    private var drawn: (text: NSString, map: [Int]) {
        if let cached { return cached }
        guard let tv = textView, let s = tv.textStorage else { return ("", [0]) }
        let ns = s.string as NSString
        var chars: [unichar] = []
        var map: [Int] = []
        chars.reserveCapacity(ns.length)
        map.reserveCapacity(ns.length + 1)
        var afterBullet = false
        s.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, range, _ in
            if attrs[.typeHidden] != nil || attrs[.typeHiddenPrefix] != nil || attrs[.typeTaskBox] != nil { return }
            if let glyph = attrs[.typeGlyph] as? String {
                // A table's pipes keep cells apart (as tabs); bullets aren't text.
                afterBullet = glyph != " "
                guard glyph == " " else { return }
                for i in range.location..<NSMaxRange(range) { chars.append(9); map.append(i) }
                return
            }
            var i = range.location
            // Nor is the space after a bullet.
            while afterBullet, i < NSMaxRange(range), ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
            afterBullet = false
            while i < NSMaxRange(range) {
                chars.append(ns.character(at: i))
                map.append(i)
                i += 1
            }
        }
        map.append(ns.length)
        let result = (NSString(characters: chars, length: chars.count), map)
        cached = result
        return result
    }

    /// The source range drawn as `range` (with the escape of its first character).
    func sourceRange(for range: NSRange) -> NSRange {
        let map = drawn.map
        let count = map.count - 1
        let lo = min(max(range.location, 0), count)
        let hi = min(NSMaxRange(range), count)
        guard hi > lo else { return NSRange(location: map[lo], length: 0) }
        var start = map[lo]
        if let tv = textView, tv.isEscapeBackslash(start - 1) { start -= 1 }
        return NSRange(location: start, length: map[hi - 1] + 1 - start)
    }

    /// The drawn range for a source range.
    func drawnRange(for range: NSRange) -> NSRange {
        let map = drawn.map
        func index(_ source: Int) -> Int {
            var lo = 0, hi = map.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if map[mid] < source { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let start = index(range.location)
        return NSRange(location: start, length: max(0, index(NSMaxRange(range)) - start))
    }

    // MARK: NSTextFinderClient

    var isSelectable: Bool { true }
    var allowsMultipleSelection: Bool { false }
    var isEditable: Bool { textView?.isEditable ?? false }
    var string: String { drawn.text as String }

    var firstSelectedRange: NSRange { drawnRange(for: textView?.selectedRange() ?? NSRange(location: 0, length: 0)) }

    var selectedRanges: [NSValue] {
        get { [NSValue(range: firstSelectedRange)] }
        set {
            guard let r = newValue.first?.rangeValue, let tv = textView else { return }
            // A match in a fold or outside the zoomed section shows first. (Where it is in the text is
            // read first: zooming out of a list item changes what is drawn.)
            let source = sourceRange(for: r)
            tv.revealOutline(source)
            tv.setSelectedRange(source)
        }
    }

    func scrollRangeToVisible(_ range: NSRange) {
        let source = sourceRange(for: range)
        textView?.revealOutline(source)
        textView?.scrollRangeToVisible(source)
    }

    var visibleCharacterRanges: [NSValue] {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return [] }
        let rect = tv.visibleRect.offsetBy(dx: -tv.textContainerOrigin.x, dy: -tv.textContainerOrigin.y)
        let glyphs = lm.glyphRange(forBoundingRect: rect, in: tc)
        return [NSValue(range: drawnRange(for: lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))]
    }

    func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView {
        outRange.pointee = NSRange(location: 0, length: drawn.text.length)
        return textView ?? NSView()
    }

    func rects(forCharacterRange range: NSRange) -> [NSValue]? {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: sourceRange(for: range), actualCharacterRange: nil)
        let origin = tv.textContainerOrigin
        var rects: [NSValue] = []
        lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
            if r.width > 0 { rects.append(NSValue(rect: r.offsetBy(dx: origin.x, dy: origin.y))) }
        }
        return rects
    }

    func drawCharacters(in range: NSRange, forContentView view: NSView) {
        guard let tv = textView, let lm = tv.layoutManager else { return }
        lm.drawGlyphs(forGlyphRange: lm.glyphRange(forCharacterRange: sourceRange(for: range), actualCharacterRange: nil), at: tv.textContainerOrigin)
    }

    /// Only matches within one line (and one table cell) are replaced, so the drawn text
    /// changes exactly as the finder expects whatever order it replaces in.
    func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool {
        guard let tv = textView, tv.isEditable else { return false }
        let text = drawn.text
        return ranges.allSatisfy { value in
            let r = value.rangeValue
            guard NSMaxRange(r) <= text.length else { return false }
            return text.substring(with: r).rangeOfCharacter(from: CharacterSet(charactersIn: "\n\t")) == nil
        } && strings.allSatisfy { !$0.contains("\n") }
    }

    /// True while the finder itself is replacing (it knows the text changes).
    private(set) var isReplacing = false

    func replaceCharacters(in range: NSRange, with string: String) {
        guard let tv = textView else { return }
        isReplacing = true
        defer { isReplacing = false }
        tv.replaceDrawnText(sourceRange(for: range), with: string)
        invalidate()
    }

    func didReplaceCharacters() { invalidate() }
}

extension TypeTextView {
    /// Replaces the text drawn in source `range` by `text` (literal), keeping spans and links around it whole.
    func replaceDrawnText(_ range: NSRange, with text: String) {
        let literal = text.isEmpty ? "" : literalText(text, replacing: range)
        if range.length > 0, needsVisibleDeletion(range) {
            // Never a plain replace here: it would cut the syntax around the match.
            deleteVisible(range, inserting: literal)
            return
        }
        replace(range, with: literal, caret: range.location + (literal as NSString).length)
    }

    var drawnFinder: NSTextFinder {
        if let finder = drawnFinderStorage { return finder }
        let client = DrawnTextFinderClient(textView: self)
        let finder = NSTextFinder()
        finder.client = client
        finder.findBarContainer = enclosingScrollView
        finder.isIncrementalSearchingEnabled = true
        drawnFinderClient = client
        drawnFinderStorage = finder
        return finder
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, let action = NSTextFinder.Action(rawValue: tag) else {
            return super.performTextFinderAction(sender)
        }
        drawnFinder.performAction(action)
    }

    override func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)) || item.action == #selector(performFindPanelAction(_:)),
           let action = NSTextFinder.Action(rawValue: item.tag) {
            return drawnFinder.validateAction(action)
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Tells an open Find bar the text is about to change.
    func noteFindClientWillChange() {
        guard let finder = drawnFinderStorage, let client = drawnFinderClient else { return }
        client.invalidate()
        if !client.isReplacing { finder.noteClientStringWillChange() }
    }
}
