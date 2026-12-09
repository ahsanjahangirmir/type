import AppKit

protocol TypeTextViewEvents: AnyObject {
    func textViewDidType(_ textView: TypeTextView)
    func textViewMouseMoved(_ textView: TypeTextView)
    func textView(_ textView: TypeTextView, didBeginSlashAt location: Int)
    /// Return true to swallow the command (used for slash-menu navigation).
    func textView(_ textView: TypeTextView, handleSlashCommand selector: Selector) -> Bool
    /// Keyboard text typed over the selection: return true to swallow it (Format menu).
    func textView(_ textView: TypeTextView, handleTypedText typed: String) -> Bool
    func textViewWillMouseDown(_ textView: TypeTextView)
}

/// The writing surface: a TextKit 1 NSTextView tuned for distraction-free
/// Markdown writing.
final class TypeTextView: NSTextView, NSLayoutManagerDelegate {
    var config: EditorConfig? {
        didSet { if config != oldValue { applyChrome(); updateLayoutInsets() } }
    }
    weak var events: TypeTextViewEvents?
    private var trackingArea: NSTrackingArea?
    private var focusedParagraph: NSRange?

    /// Folder that relative image paths resolve against.
    var documentBaseURL: URL?
    /// Width of the text column (images are capped to it).
    private(set) var columnWidth: CGFloat = 700
    var onColumnWidthChange: ((CGFloat) -> Void)?
    /// Saves pasteboard images and returns the Markdown paths to insert; nil when not handled.
    var imagePasteHandler: ((NSPasteboard) -> [ImageStore.Saved]?)?
    private var imageViews: [ImageBlockView] = []
    private var imageLayoutScheduled = false
    /// Image runs of the current text; rescanned only after the text is restyled.
    private var imageRuns: [(range: NSRange, spec: ImageSpec)] = []
    private var imageRunsStale = true
    /// Boards drawn over their marker lines (see TypeTextView+Board).
    var boardViews: [BoardBlockView] = []
    var boardSpecs: [BoardSpec] = []
    var boardRunsStale = true
    /// The room each board asks for, by its place among the page's boards.
    var boardHeights: [Int: CGFloat] = [:]
    var boardHeightAnimations: [Int: Timer] = [:]
    /// Diagrams drawn over their hidden fences (see TypeTextView+Diagrams).
    var diagramViews: [DiagramBlockView] = []
    var diagramRuns: [(range: NSRange, spec: DiagramSpec)] = []
    /// Diagrams whose room is growing or shrinking to a new drawing, by code.
    var diagramSizeAnimations: [String: CGSize] = [:]
    /// The diagram shown as its code (its fence's location), until the caret leaves it.
    var diagramShowingCode: Int?
    /// Restyles the page (Show Code turned on or off).
    var onDiagramRestyle: (() -> Void)?
    /// Opens the diagram editor on the fence at this range.
    var onEditDiagram: ((NSRange) -> Void)?

    /// The caret (drawn by us so it keeps one height and can glide).
    let caretOverlay = CaretOverlay(frame: .zero)
    private var caretUpdateScheduled = false
    private var caretAnimates = false
    /// Where the page was scrolled when the pending caret update was scheduled.
    private var caretScrollAnchor: NSPoint?
    /// A key asked for the caret to be scrolled into view while its edit was still being made: the caret
    /// update does it once the edit, its restyle and its layout are done.
    private var caretScrollPending = false
    private var windowObservers: [NSObjectProtocol] = []
    private var lastClipHeight: CGFloat = 0
    /// Just-typed characters that are still fading in.
    private var fades: [(range: NSRange, start: CFTimeInterval)] = []
    private var fadeLink: CADisplayLink?
    static let fadeDuration: CFTimeInterval = 0.13
    /// Checklist strikethroughs drawing in or out (see `StrikeReveal`).
    var strikeReveals: [StrikeReveal] = []
    var strikeLink: CADisplayLink?
    /// Formats to turn on (true) or off (false) for the next typed character;
    /// set by ⌘B, ⌘I… when nothing is selected, like a word processor.
    var pendingFormats: [InlineFormat: Bool] = [:]
    var pendingFormatLocation = -1
    /// After a space typed at the end of a formatted span (stored outside the
    /// closing markers): the next character moves the markers behind itself.
    var rejoin: (closeStart: Int, markers: String, location: Int)?
    /// A selection made by Shift-Option-arrows, with the end it grows from.
    var wordSelection: (anchor: Int, range: NSRange)?
    /// The fixed end of the selection, however it was made (a caret's place when a selection grows from
    /// it, kept while the selection keeps it as one of its ends): its other end is the one that moves.
    var selectionAnchor: Int?
    /// Where a deletion just happened, to drop spans left empty.
    var emptySpanCheck: Int?
    /// Markers the edited line showed before the edit (an increase afterwards is healed).
    var strayBaseline: Int?
    var healingSuspended = false
    /// Programmatic edits (toolbar, slash menu, paste of Markdown) may create structure; typing and deleting may not.
    var programmaticDepth = 0
    /// Where the board starts whose edit undo or redo is taking back (see `commitBoard`), so the
    /// selection can be settled once it's done; and the selection and the text's length as it began.
    var boardEditUndone: Int?
    var selectionBeforeUndo: (range: NSRange, length: Int)?
    var userEditDepth = 0
    /// Set while paste, cut, Delete, a drop or an input method changes the text: like typing, they
    /// may not change part of what a fold, the zoom or a drawn block hides (see TypeTextView+Collapse).
    var hiddenTextGuardDepth = 0
    /// Whether the edited line began with block syntax before the edit.
    var blockBaseline: Bool?
    private var stepDepth = 0
    /// Set while ⌥-arrows move the caret a word (see TypeTextView+Navigation).
    var wordStepDepth = 0
    /// While an edit is processed the page never gets shorter (see `holdHeight`).
    private var holdsHeight = false
    private var heldHeightRequest: CGFloat?
    private var changeDepth = 0
    /// Find (see TypeTextView+Find), made on first use.
    var drawnFinderStorage: NSTextFinder?
    var drawnFinderClient: DrawnTextFinderClient?
    /// Words of the library search, highlighted wherever they appear on the page (see TypeTextView+SearchHighlights).
    var searchTerms: [String] = [] {
        didSet { if searchTerms != oldValue { refreshSearchHighlights() } }
    }
    /// Where `searchTerms` appear (source ranges), in order.
    var searchMatches: [NSRange] = []
    var onSearchMatchesChange: (([NSRange]) -> Void)?
    /// The area being drawn (decorations are drawn after the selection, from the layout manager).
    private var decorationRect: NSRect?
    /// Body text attributes (set by the editor). The empty last line is laid
    /// out with them, so typing its first character moves nothing.
    var bodyAttributes: [NSAttributedString.Key: Any] = [:]
    /// Whole lines that take no room on screen though they stay in the text: folded sections,
    /// the page outside a zoomed section (see TypeTextView+Collapse). Sorted, never overlapping.
    var collapsedSpans: [NSRange] = []
    var collapseObserver: NSObjectProtocol?
    /// Typing, clicking and hovering page links (see TypeTextView+PageLinks).
    weak var pageLinks: PageLinkHandling?
    /// Restyles the whole page (after pages were added or renamed, so links find them).
    var restyleAll: (() -> Void)?
    /// Folds, the zoom and their chevron (see TypeTextView+Outline).
    let outlining = Outlining()

    override var typingAttributes: [NSAttributedString.Key: Any] {
        get {
            guard !bodyAttributes.isEmpty, isCaretOnEmptyLastLine else { return super.typingAttributes }
            return bodyAttributes
        }
        set { super.typingAttributes = newValue }
    }

    /// After a restyle, typing continues in the styled attributes of the drawn text before the caret
    /// (AppKit keeps the ones it had before the restyle), so a typed character is laid out as it will
    /// be drawn: in a code block, never first as body text and then as code, which moved the page.
    func refreshTypingAttributes() {
        guard let s = textStorage, s.length > 0, !hasMarkedText(), !bodyAttributes.isEmpty else { return }
        let sel = selectedRange()
        guard sel.length == 0, sel.location <= s.length else { return }
        let ns = s.string as NSString
        var i = sel.location - 1
        while i >= 0, ns.character(at: i) != 10, isHidden(i) { i -= 1 }
        let source: Int
        if i >= 0, ns.character(at: i) != 10 {
            source = i
        } else if sel.location < ns.length {
            source = sel.location
        } else {
            return
        }
        var attributes = s.attributes(at: source, effectiveRange: nil)
        for key: NSAttributedString.Key in [.typeHidden, .typeCollapsed, .typeHiddenPrefix, .typeAtomic, .typeGlyph, .typeTaskBox, .typeTableFill,
                                            .kern, .link, .typeLink, .toolTip, .attachment, .spellingState] {
            attributes[key] = nil
        }
        super.typingAttributes = attributes
    }

    /// The caret sits on the empty line after the document's final newline (or in an empty document),
    /// which TextKit draws from the typing attributes rather than from any character.
    private var isCaretOnEmptyLastLine: Bool {
        let ns = string as NSString
        let len = ns.length
        guard selectedRange().location >= len else { return false }
        guard len > 0 else { return true }
        guard ns.character(at: len - 1) == 10 else { return false }
        return textStorage?.attribute(.typeCodeBlock, at: len - 1, effectiveRange: nil) == nil
    }

    /// The current theme's colors.
    var palette: ThemePalette { (config?.theme ?? .paper).palette }

    var smoothTyping: Bool {
        config?.smoothTyping == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Tests: handle edits and selection changes as if a key had been pressed (the caret glides,
    /// typed characters fade in), since tests never send real key events.
    var simulatesKeyboard = false

    /// The change being handled comes from a key press.
    var isKeyboardEvent: Bool { simulatesKeyboard || NSApp.currentEvent?.type == .keyDown }

    /// The caret shows (and blinks) only while the text view takes the keys.
    var isCaretActive: Bool { (window?.isKeyWindow == true || simulatesKeyboard) && window?.firstResponder === self }

    // MARK: Setup

    func applyChrome() {
        guard let config else { return }
        // The system caret stays invisible; `caretOverlay` draws ours.
        insertionPointColor = .clear
        caretOverlay.color = config.caretColor.nsColor(theme: config.theme)
        selectedTextAttributes = [.backgroundColor: config.selectionColor.nsColor(custom: config.selectionCustomHex, theme: config.theme)]
        baseWritingDirection = config.direction.nsDirection
        refreshFocusDimming(force: true)
        imageViews.forEach { $0.updateChrome() }
        needsDisplay = true
        scheduleCaretUpdate(animated: false)
    }

    func installLayoutDelegate() {
        if !(layoutManager is TypeLayoutManager), let container = textContainer {
            container.replaceLayoutManager(TypeLayoutManager())
            layoutManager?.allowsNonContiguousLayout = true
        }
        layoutManager?.delegate = self
        installCaretOverlay()
        installFoldGutter()
        // Inline predictions show grey suggested text inside the word being
        // typed, which fights the live Markdown styling (headings, emphasis).
        inlinePredictionType = .no
    }

    private func installCaretOverlay() {
        if caretOverlay.superview !== self { addSubview(caretOverlay) }
        caretOverlay.frame = bounds
    }

    override func setFrameSize(_ newSize: NSSize) {
        var newSize = newSize
        if holdsHeight {
            heldHeightRequest = newSize.height
            newSize.height = max(newSize.height, frame.height)
        }
        // A new width rewraps the text, moving the bullet a halo is around.
        let widthChanged = newSize.width != frame.width
        if widthChanged { dropBulletHover() }
        super.setFrameSize(newSize)
        caretOverlay.frame = bounds
        updateLayoutInsets()
        if widthChanged, outlining.hoverAnchor != nil { columnMovedUnderFoldHover() }
        scheduleImageLayout(textChanged: false)
        scheduleCaretUpdate(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        guard let window else { return }
        installCaretOverlay()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleCaretUpdate(animated: false)
                    // Pointer moves stop reaching the text while the window isn't key.
                    if name == NSWindow.didResignKeyNotification { self?.setBulletHover(nil) }
                }
            })
        }
        for name in [NSNotification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let undo = note.object as? UndoManager, undo === self.undoManager else { return }
                    self.boardEditUndone = nil
                    self.selectionBeforeUndo = (self.selectedRange(), (self.string as NSString).length)
                }
            })
        }
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            // Undo and Redo put the caret where the text changed, which in a table can be after a row's
            // last border: bring it into a cell so what's typed next lands in the table.
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let undo = note.object as? UndoManager, undo === self.undoManager else { return }
                    self.snapCaretIntoTableCell()
                    self.settleSelectionAfterBoardUndo()
                }
            })
        }
        if let clip = enclosingScrollView?.contentView {
            // Scrolling carries a bullet's halo away from the pointer.
            clip.postsBoundsChangedNotifications = true
            windowObservers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dropBulletHover() }
            })
            // Typewriter padding depends on the visible height, which the text view's own size doesn't reflect.
            lastClipHeight = clip.bounds.height
            windowObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let clip = self.enclosingScrollView?.contentView, clip.bounds.height != self.lastClipHeight else { return }
                    self.lastClipHeight = clip.bounds.height
                    self.updateLayoutInsets()
                }
            })
        }
        scheduleCaretUpdate(animated: false)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        scheduleCaretUpdate(animated: false)
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        scheduleCaretUpdate(animated: false)
        return ok
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        // Drawn by `caretOverlay`.
    }

    /// Centers the text column and, in typewriter mode, pads top/bottom so the
    /// first and last lines can sit in the middle of the window.
    func updateLayoutInsets() {
        guard let config else { return }
        let width = bounds.width
        let side = Self.columnLayout(width: width, textWidth: config.textWidth.points).side
        let visibleHeight = enclosingScrollView?.contentView.bounds.height ?? 600
        let vertical: CGFloat = config.typewriterScrolling ? max(80, (visibleHeight / 2 - config.fontSize).rounded()) : 72
        let inset = NSSize(width: side, height: vertical)
        if textContainerInset != inset { textContainerInset = inset }
        let newColumn = max(80, width - 2 * side)
        if abs(newColumn - columnWidth) >= 1 {
            columnWidth = newColumn
            onColumnWidthChange?(newColumn)
        }
    }

    /// The margin each side of the text column, and the column's width, for a page `width` wide.
    static func columnLayout(width: CGFloat, textWidth: CGFloat?) -> (side: CGFloat, column: CGFloat) {
        let column = textWidth.map { min($0, width - 64) } ?? (width - 96)
        let side = max(32, ((width - column) / 2).rounded())
        return (side, max(80, width - 2 * side))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        // The chrome decides on screen coordinates, so forward every move.
        events?.textViewMouseMoved(self)
        let point = convert(event.locationInWindow, from: nil)
        // Under something drawn over the text (the format bar, a popover, the heading rail, a
        // board or a block's own view), that sets the pointer: the text's I-beam would fight it.
        guard ownsPointer(atWindowPoint: event.locationInWindow) else {
            pageLinks?.hoverPageLink(nil)
            setBulletHover(nil)
            return
        }
        pageLinkMouseMoved(event)
        setBulletHover(bulletAnchor(at: point))
        // The hand over what a click acts on; setting the I-beam first, then the hand, made it flicker.
        if wantsPointingHand(at: point, modifiers: event.modifierFlags) {
            NSCursor.pointingHand.set()
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard ownsPointer(atWindowPoint: event.locationInWindow) else { return }
        if wantsPointingHand(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags) {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    /// Pressing or letting go of ⌘ over a link changes the pointer at once, not on the next move.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window, window.isKeyWindow else { return }
        let inWindow = window.mouseLocationOutsideOfEventStream
        let point = convert(inWindow, from: nil)
        guard visibleRect.contains(point), ownsPointer(atWindowPoint: inWindow) else { return }
        (wantsPointingHand(at: point, modifiers: event.modifierFlags) ? NSCursor.pointingHand : .iBeam).set()
    }

    /// The text's own tracking area's entering and leaving stay here: passed up the responder
    /// chain they'd reach the SwiftUI view hosting the editor, which tracks its own hover.
    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea !== trackingArea else { return }
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === trackingArea else { return super.mouseExited(with: event) }
        setBulletHover(nil)
        pageLinks?.hoverPageLink(nil)
    }

    /// Whether the text sets the pointer at `point` (window coordinates): false where a view drawn
    /// over it is under the pointer instead (SwiftUI chrome above the editor, the fold chevron, an
    /// image, diagram or board, the window's toolbar), since each of those shows its own.
    func ownsPointer(atWindowPoint point: NSPoint) -> Bool {
        guard let window, let content = window.contentView else { return true }
        let local = convert(point, from: nil)
        if isOverBoard(local) { return false }
        // From the window's frame view, so the toolbar and title bar (above the content, which the
        // page scrolls under) count as covering it.
        let root = content.superview ?? content
        guard let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point) else { return false }
        return hit === self
    }

    /// The hand over what a click acts on rather than places the caret: a checkbox, a bullet, a
    /// folded line's capsule, and a link or page link with ⌘ held.
    func wantsPointingHand(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        if taskBox(at: point) != nil || bulletAnchor(at: point) != nil || isOverFoldCapsule(point) { return true }
        guard modifiers.contains(.command) else { return false }
        return link(at: point) != nil || pageLink(atPoint: point) != nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for (range, _) in attributeRuns(.typeTaskBox, in: visibleCharacterRange()) where !isCollapsed(range.location) {
            addCursorRect(checkboxRect(forCharacterAt: range.location).insetBy(dx: -4, dy: -4), cursor: .pointingHand)
        }
        addFoldCursorRects()
        addBulletCursorRects()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control])
        if flags.isEmpty {
            if config?.typingSounds == true {
                switch event.keyCode {
                case 36, 76: TypingSounds.shared.play(.returnKey)
                case 49: TypingSounds.shared.play(.space)
                case 51, 117: TypingSounds.shared.play(.delete)
                case 123...126, 53: break // arrows, escape
                default: TypingSounds.shared.play(.key)
                }
            }
            events?.textViewDidType(self)
        }
        super.keyDown(with: event)
        // The key's edit, restyle and scroll are done: the caret moves with them, in the same frame.
        flushCaretUpdate()
    }

    override func doCommand(by selector: Selector) {
        if events?.textView(self, handleSlashCommand: selector) == true { return }
        if pageLinks?.handlePageLinkKey(selector) == true { return }
        if selector == #selector(cancelOperation(_:)), stepOutOfZoom() { return }
        if selector == #selector(insertNewline(_:)), newlineAfterFold() { return }
        if selector == #selector(insertNewline(_:)), newlineAfterSelectedDiagram() { return }
        if selector == #selector(insertNewline(_:)), newlineAfterSelectedAtomicLine() { return }
        if selector == #selector(insertNewline(_:)), newlineBeforeAtomicLine() { return }
        if selector == #selector(insertNewline(_:)), insertTableRowOnNewline() { return }
        if selector == #selector(insertNewline(_:)), newlineBeforeHeading() { return }
        if selector == #selector(insertNewline(_:)), newlineInLinkLabel() { return }
        if selector == #selector(insertNewline(_:)), newlineInComment() { return }
        if selector == #selector(insertNewline(_:)), newlineInNestedCode() { return }
        if selector == #selector(insertTab(_:)), moveToTableCell(forward: true) { return }
        if selector == #selector(insertBacktab(_:)), moveToTableCell(forward: false) { return }
        if selector == #selector(insertTab(_:)), indentInZoomedItem(outdent: false) { return }
        if selector == #selector(insertBacktab(_:)), indentInZoomedItem(outdent: true) { return }
        if selector == #selector(insertNewline(_:)), breakLineOutsideSpans(continuingList: { [self] closers, openers in
            newlineInZoomedItem(openers: openers)
                || config?.continueLists == true && continueListOnNewline(closers: closers, openers: openers) || continueNoteOnNewline(openers: openers)
        }) { return }
        if selector == #selector(insertNewline(_:)), newlineInZoomedItem() { return }
        if selector == #selector(insertNewline(_:)), config?.continueLists == true, continueListOnNewline() { return }
        if selector == #selector(insertNewline(_:)), continueNoteOnNewline() { return }
        if selector == #selector(insertTab(_:)) || selector == #selector(insertBacktab(_:)),
           indentFoldedItems(outdent: selector == #selector(insertBacktab(_:))) { return }
        if selector == #selector(insertTab(_:)), indentListItem(outdent: false) { openFoldsTakingInSelectedLines(); return }
        if selector == #selector(insertBacktab(_:)), indentListItem(outdent: true) { return }
        super.doCommand(by: selector)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if interceptsFormatMenuInput(typed, replacementRange: replacementRange) { return }
        if config != nil, replacementRange.location == NSNotFound, !hasMarkedText() { snapCaretIntoTableCell() }
        if config != nil, !typed.isEmpty, hasMarkedText() {
            // A dead key or input method commits here: its punctuation is literal like any typed character.
            let marked = markedRange()
            super.insertText(isInsideCode(at: marked.location) ? typed : literalText(typed, replacing: marked), replacementRange: replacementRange)
            return
        }
        if config != nil, replacementRange.location == NSNotFound || replacementRange == selectedRange(), lengthenFencesBeforeTyping(typed) {
            insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        guard config != nil, !typed.isEmpty, !hasMarkedText() else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        if replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           typeAfterSelectedDiagram(literalText(typed, replacing: NSRange(location: NSMaxRange(selectedRange()), length: 0))) { return }
        // Typing over a selection that crosses table cells clears their text and keeps the table.
        let target = replacementRange.location != NSNotFound ? replacementRange : selectedRange()
        // Each types again only once the selection has gone: a deletion that was refused (it would
        // break a fold's hidden lines; the fold opens instead) leaves it, and trying again would never end.
        let before = (self.string as NSString).length, selected = selectedRange()
        if target.length > 0, deleteKeepingTables(target) {
            // Only where the deletion went, or the selection it replaced.
            if selectedRange().length == 0, (self.string as NSString).length != before || target == selected {
                insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            return
        }
        // Typing over a selection that cuts through formatting or a line prefix keeps the Markdown whole.
        if target.length > 0, needsVisibleDeletion(target) {
            // Over only hidden syntax (a code block's closing fence, say) nothing can go: typing there would break it.
            guard deleteVisible(target) else { return NSSound.beep() }
            if (self.string as NSString).length < before, selectedRange().length == 0 {
                insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            return
        }
        // Typed characters are literal: Markdown punctuation is stored escaped.
        let literal = literalText(typed, replacing: replacementRange.location != NSNotFound ? replacementRange : selectedRange())
        guard typed.count == 1 else {
            super.insertText(literal, replacementRange: replacementRange)
            return
        }
        let fromKeyboard = isKeyboardEvent
        let plain = replacementRange.location == NSNotFound || replacementRange == selectedRange()
        if plain, typed == " ", pendingFormats.isEmpty, convertListShortcut() { return }
        if plain, handlePageLinkTyping(typed) { return }
        if !(plain && (typeBesideAtomicLine(literal) || insertWithPendingFormats(literal, typed: typed))) {
            insertSmart(typed: typed, literal: literal, replacementRange: replacementRange)
        }
        if fromKeyboard { fadeInCharacterBeforeCaret() }
    }

    /// Inserts `text` over `range`, keeping formatted spans valid at their edges.
    func commit(_ text: String, replacing range: NSRange) {
        let wasRejoining = rejoin != nil
        if range.length == 0, insertAtSpanEdge(text, at: range.location) { return }
        let saved = rejoin
        super.insertText(text, replacementRange: range)
        if wasRejoining, let saved, text.first == " " || text.first == "\t" {
            rejoin = (saved.closeStart, saved.markers, selectedRange().location)
        }
    }

    /// Smart quotes, dashes, arrows, ellipses and auto-capitalization.
    private func insertSmart(typed: String, literal: String, replacementRange: NSRange) {
        guard let config else { return }
        let ns = self.string as NSString
        let sel = replacementRange.location != NSNotFound ? replacementRange : selectedRange()
        let loc = sel.location
        // NSString's composed sequences and Swift's grapheme clusters can disagree
        // (ZWJ, some Indic sequences), so never force one into a single Character.
        let prev: Character? = loc > 0 ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: loc - 1)).last : nil
        let prev2: Character? = loc > 1 ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: loc - 2)).last : nil
        let inCode = loc > 0 && (textStorage?.attribute(.typeCode, at: loc - 1, effectiveRange: nil) != nil)
        let inComment = loc > 0 && (textStorage?.attribute(.typeComment, at: loc - 1, effectiveRange: nil) != nil)
        let linePrefix = ns.substring(with: NSRange(location: ns.lineRange(for: NSRange(location: loc, length: 0)).location, length: loc - ns.lineRange(for: NSRange(location: loc, length: 0)).location))

        let unescapedPrefix = MarkdownEscapes.unescaped(linePrefix)
        func replacePrevious(_ count: Int, with text: String) {
            // An escaped character goes together with its backslash.
            let n = isEscapeBackslash(loc - count - 1) ? count + 1 : count
            commit(text, replacing: NSRange(location: loc - n, length: n + sel.length))
        }

        if !inCode {
            switch typed {
            case "\"" where config.smartQuotes:
                commit(Self.opens(prev) ? "\u{201C}" : "\u{201D}", replacing: sel); return
            case "'" where config.smartQuotes:
                commit(Self.opens(prev) ? "\u{2018}" : "\u{2019}", replacing: sel); return
            case "." where config.smartEllipses && prev == "." && prev2 == ".":
                replacePrevious(2, with: "\u{2026}"); return
            case "-" where config.smartDashes && prev == "-" && !inComment && prev2 != "!" && prev2 != "<"
                && !unescapedPrefix.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == "-" }):
                replacePrevious(1, with: "\u{2014}"); return
            case ">" where config.smartArrows && !inComment && prev == "-" && prev2 != "-" && !unescapedPrefix.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == "-" }):
                replacePrevious(1, with: "\u{2192}"); return
            case ">" where config.smartArrows && prev == "=" && prev2 != "=":
                replacePrevious(1, with: "\u{21D2}"); return
            case "-" where config.smartArrows && prev == "<" && !inComment:
                replacePrevious(1, with: "\u{2190}"); return
            default: break
            }
            if config.autoCapitalize, let c = typed.first, c.isLowercase, isSentenceStart(at: loc, linePrefix: unescapedPrefix) {
                commit(typed.uppercased(), replacing: sel); return
            }
        }

        commit(literal, replacing: replacementRange.location != NSNotFound ? replacementRange : selectedRange())

        // The slash menu opens at a line's start, or at the start of a list item's text (its blocks then go under the item).
        let prefixLength = (linePrefix as NSString).length
        let atItemText = MDPattern.list.firstMatch(in: linePrefix, range: NSRange(location: 0, length: prefixLength))?.range.length == prefixLength
        if typed == "/" && (linePrefix.trimmingCharacters(in: .whitespaces).isEmpty || atItemText) && !inCode {
            events?.textView(self, didBeginSlashAt: loc)
        }
    }

    private static func opens(_ prev: Character?) -> Bool {
        guard let prev else { return true }
        return prev.isWhitespace || "([{<\u{2014}\u{2013}-/\u{201C}\u{2018}".contains(prev)
    }

    private func isSentenceStart(at loc: Int, linePrefix: String) -> Bool {
        if linePrefix.range(of: #"^\s*(#{1,6}|>|[-*+]|\d+[.)])?\s*(\[[ xX]\]\s*)?$"#, options: .regularExpression) != nil { return true }
        let trimmed = linePrefix.reversed().drop { $0 == " " }
        guard trimmed.count < linePrefix.count, let last = trimmed.first else { return false }
        return ".!?\u{2026}".contains(last)
    }

    // MARK: Lists

    /// Continues Markdown lists / quotes on Return, or ends the list when the item is empty.
    /// `closers` / `openers` close and reopen the inline spans the break cuts through.
    func continueListOnNewline(closers: String = "", openers: String = "") -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        var line = ns.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        if textStorage?.attribute(.typeCode, at: max(0, min(sel.location, ns.length) - 1), effectiveRange: nil) != nil, sel.location > 0 { return false }

        let lineNS = line as NSString
        let lineLen = lineNS.length
        var prefix: String?
        var markerLength = 0
        if let m = MDPattern.list.firstMatch(in: line, range: NSRange(location: 0, length: lineLen)) {
            markerLength = m.range.length
            let indent = lineNS.substring(with: m.range(at: 1))
            var marker = lineNS.substring(with: m.range(at: 2))
            if let n = Int(marker.dropLast()) { marker = "\(n + 1)\(marker.last!)" }
            let task = m.range(at: 3).location != NSNotFound ? "[ ] " : ""
            prefix = indent + marker + " " + task
        } else if let m = MDPattern.quote.firstMatch(in: line, range: NSRange(location: 0, length: lineLen)) {
            markerLength = m.range.length
            prefix = lineNS.substring(with: m.range)
        }
        guard let prefix else { return false }

        // Caret must be after the marker.
        guard sel.location - lineRange.location >= markerLength else { return false }

        if lineNS.substring(from: markerLength).trimmingCharacters(in: .whitespaces).isEmpty {
            // Empty item: remove the marker and end the list.
            replace(NSRange(location: lineRange.location, length: lineLen), with: "", caret: lineRange.location)
            return true
        }
        let head = (closers as NSString).length
        replace(sel, with: closers + "\n" + prefix + openers, caret: sel.location + head + 1 + (prefix as NSString).length + (openers as NSString).length)
        renumberList(after: sel.location + head + 1)
        return true
    }

    /// A line Tab or Shift-Tab moves: its leading blanks, and the blanks that take their place.
    struct LineIndent {
        var blanks: NSRange
        var new: String
    }

    /// What Tab / Shift-Tab does to the selected lines (see `indentListItem`), and the stretch it
    /// reaches over: the selected lines through all the items in them carry (`carried` says where an
    /// item's carried lines end, given where its line starts).
    ///
    /// A list item moves a level out to its parent's column, never further out than the lines under
    /// the item zoomed into; or a level in, under the item before it at the same level, at the column
    /// that item's children have, or with none, one level deeper than it, nested as the list already
    /// nests (four spaces when it doesn't yet). With nothing before it, it goes a level deeper where
    /// it is. A selected item whose previous sibling moves too stays that item's sibling. What an
    /// item carries moves with it by as much, so its children keep their depth under it. A line
    /// written under an item moves from the start of its text or in a selection: in by four spaces,
    /// or out by four (a tab, two), no further out than the item it is under.
    ///
    /// Nil when a selected line is neither an item nor a line written under one.
    func listIndentPlan(outdent: Bool, carried: (Int) -> Int?) -> (span: NSRange, lines: [LineIndent])? {
        let ns = string as NSString
        let sel = selectedRange()
        let selected = ns.lineRange(for: sel)
        guard selected.length > 0 else { return nil }
        let map = blockMap
        let zoom = listZoomStyle()
        func blanks(of line: NSRange) -> String {
            ns.substring(with: NSRange(location: line.location, length: MarkdownStyler.leadingBlanks(ns, line).chars))
        }
        /// The blanks of the least indented line under item `j`, if it has any.
        func childBlanks(of j: Int) -> String? {
            let children = map.items[j].children
            var least: (columns: Int, blanks: String)?
            var at = children.location
            while at < NSMaxRange(children) {
                let line = ns.lineRange(for: NSRange(location: at, length: 0))
                at = NSMaxRange(line)
                let lead = MarkdownStyler.leadingBlanks(ns, line)
                guard !lead.blank, lead.columns < (least?.columns ?? .max) else { continue }
                least = (lead.columns, ns.substring(with: NSRange(location: line.location, length: lead.chars)))
            }
            return least?.blanks
        }
        /// What nests `inner` (blanks) a level deeper than `outer`.
        func step(from outer: String, to inner: String) -> String {
            inner.hasPrefix(outer) && inner.count > outer.count ? String(inner.dropFirst(outer.count))
                : String(repeating: " ", count: max(1, Self.columns(of: inner) - Self.columns(of: outer)))
        }
        /// How the list of item `j` nests a level: as `j` is nested in its parent, or its children in it,
        /// or the nearest item of its list nested in another; four spaces when nothing there is nested.
        func nesting(_ j: Int) -> String {
            let own = blanks(of: map.items[j].line)
            if let p = map.items[j].parent { return step(from: blanks(of: map.items[p].line), to: own) }
            if let child = childBlanks(of: j) { return step(from: own, to: child) }
            let list = map.items[j].list
            if let k = map.items.indices.filter({ map.items[$0].list == list && map.items[$0].parent != nil }).min(by: { abs($0 - j) < abs($1 - j) }),
               let p = map.items[k].parent {
                return step(from: blanks(of: map.items[p].line), to: blanks(of: map.items[k].line))
            }
            return "    "
        }
        var plan: [LineIndent] = []
        var indented: [Int: String] = [:]   // the blanks each item Tab moves takes, by its index
        var end = NSMaxRange(selected)
        var carrying: (end: Int, old: String, new: String)?
        var location = selected.location
        while location < end {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            let lead = MarkdownStyler.leadingBlanks(ns, line)
            let old = ns.substring(with: NSRange(location: line.location, length: lead.chars))
            if let c = carrying, line.location < c.end {
                // Under an item that moves: by as much, a blank line left as it is.
                guard !lead.blank else { continue }
                let new = Self.blanks(old, carriedFrom: c.old, to: c.new)
                if new != old { plan.append(LineIndent(blanks: NSRange(location: line.location, length: lead.chars), new: new)) }
                continue
            }
            carrying = nil
            // An empty line in a selection stays as it is.
            if line.length == 0 || ns.character(at: line.location) == 10 { continue }
            let raw = ns.substring(with: line)
            let isItem = MDPattern.list.firstMatch(in: raw, range: NSRange(location: 0, length: line.length)) != nil
            // A line under an item: from the start of its text (further in, Tab is a tab), or selected.
            guard isItem || isNoteLine(line) && (sel.length > 0 || sel.location <= line.location + lead.chars) else { return nil }
            var new: String
            if isItem, let i = map.itemIndex(at: line.location) {
                if outdent {
                    new = map.items[i].parent.map { blanks(of: map.items[$0].line) } ?? ""
                } else {
                    let siblings = map.siblings(of: i)
                    if let k = siblings.firstIndex(of: i), k > 0 {
                        let before = siblings[k - 1]
                        new = indented[before] ?? childBlanks(of: before) ?? blanks(of: map.items[before].line) + nesting(before)
                    } else {
                        new = old + nesting(i)
                    }
                    indented[i] = new
                }
            } else if outdent {
                // A line under an item (or a list line in code): out a level, no further than the item it is under.
                let cut = old.hasPrefix("    ") || old.hasPrefix("\t") ? 4 : old.hasPrefix("  ") ? 2 : 0
                new = Self.dropping(cut, columnsFrom: old)
                if let i = map.itemIndex(containing: line.location), map.items[i].line.location != line.location,
                   Self.columns(of: new) <= map.items[i].indent {
                    new = blanks(of: map.items[i].line)
                }
            } else {
                new = old + "    "
            }
            // Never out of the item zoomed into.
            if outdent, let z = zoom, z.holds(line.location), Self.columns(of: new) < z.columns {
                new = lead.columns <= z.columns ? old : zoomIndent(z, in: ns)
            }
            if new != old { plan.append(LineIndent(blanks: NSRange(location: line.location, length: lead.chars), new: new)) }
            if isItem, let stop = carried(line.location) {
                carrying = (stop, old, new)
                end = max(end, stop)
            }
        }
        return (NSRange(location: selected.location, length: end - selected.location), plan)
    }

    /// The blanks `blanks` of a line an item carries become, when the item's own go from `old` to `new`:
    /// the same change, so the line keeps its depth under the item.
    static func blanks(_ blanks: String, carriedFrom old: String, to new: String) -> String {
        if blanks.hasPrefix(old) { return new + blanks.dropFirst(old.count) }
        let delta = columns(of: new) - columns(of: old)
        return delta >= 0 ? String(repeating: " ", count: delta) + blanks : dropping(-delta, columnsFrom: blanks)
    }

    /// `blanks` without its first `columns` columns (a tab counts four; one cut through keeps the rest as spaces).
    static func dropping(_ columns: Int, columnsFrom blanks: String) -> String {
        var left = columns
        var rest = Substring(blanks)
        while left > 0, let c = rest.first {
            left -= c == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        return String(repeating: " ", count: max(0, -left)) + rest
    }

    /// Tab / Shift-Tab on list items: each moves a level in or out and takes the lines nested under
    /// it along (its children and the lines written under it), so the outline keeps its shape; with
    /// several items selected each line still moves once. A line written under an item (its
    /// indentation hidden) moves a level too, from the start of its text or in a selection. False
    /// when a selected line is neither. (See `listIndentPlan` for where each goes.)
    private func indentListItem(outdent: Bool) -> Bool {
        let ns = string as NSString
        let sel = selectedRange()
        let lineRange = ns.lineRange(for: sel)
        guard lineRange.length > 0 else { return false }
        let map = blockMap
        guard let plan = listIndentPlan(outdent: outdent, carried: { start in
            map.itemIndex(at: start).flatMap { map.items[$0].children.length > 0 ? NSMaxRange(map.items[$0].range) : nil }
        }) else { return false }
        // Each changed line's leading blanks: where they are and what replaces them.
        let edits = plan.lines.map { (range: $0.blanks, text: $0.new) }
        guard !edits.isEmpty else { return true }
        let span = plan.span
        let result = NSMutableString(string: ns.substring(with: span))
        for edit in edits.reversed() {
            result.replaceCharacters(in: NSRange(location: edit.range.location - span.location, length: edit.range.length), with: edit.text)
        }
        /// Where `p` goes: with its line's text (in its blanks, to the start of what's left of them).
        /// The end of the selected lines is the start of the next: it moves only with the lines before it.
        func moved(_ p: Int, end: Bool = false) -> Int {
            var shift = 0
            for edit in edits where edit.range.location < p || !end && edit.range.location == p {
                if p < NSMaxRange(edit.range) { return edit.range.location + shift }
                shift += (edit.text as NSString).length - edit.range.length
            }
            return p + shift
        }
        replace(span, with: result as String, caret: nil)
        let selected = NSRange(location: lineRange.location, length: moved(NSMaxRange(lineRange), end: true) - lineRange.location)
        setSelectedRange(sel.length == 0 ? NSRange(location: max(lineRange.location, moved(sel.location)), length: 0) : selected)
        renumberListLevels(around: lineRange.location, moved: selected)
        return true
    }

    /// Renumbers every ordered level of the list around `location` so each counts on from its first
    /// item. An item in `moved` (just indented or outdented) that starts a level counts from 1.
    func renumberListLevels(around location: Int, moved: NSRange) {
        let ns = string as NSString
        func item(_ r: NSRange) -> NSTextCheckingResult? {
            let text = ns.substring(with: r)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return MDPattern.list.firstMatch(in: text, range: NSRange(location: 0, length: r.length))
        }
        var first = ns.lineRange(for: NSRange(location: location, length: 0))
        guard item(first) != nil else { return }
        while first.location > 0 {
            let prev = ns.lineRange(for: NSRange(location: first.location - 1, length: 0))
            guard item(prev) != nil else { break }
            first = prev
        }
        var edits: [(range: NSRange, text: String)] = []
        var levels: [(indent: Int, next: Int?)] = []
        var line = first
        while line.length > 0, let m = item(line) {
            let text = ns.substring(with: line) as NSString
            let indent = text.substring(with: m.range(at: 1)).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            while let last = levels.last, last.indent > indent { levels.removeLast() }
            if levels.last?.indent != indent { levels.append((indent, nil)) }
            let marker = m.range(at: 2)
            if let n = Int(text.substring(with: marker).dropLast()) {
                let wasMoved = NSIntersectionRange(line, moved).length > 0
                let number = levels[levels.count - 1].next ?? (wasMoved ? 1 : n)
                if number != n { edits.append((NSRange(location: line.location + marker.location, length: marker.length - 1), String(number))) }
                levels[levels.count - 1].next = number + 1
            } else {
                levels[levels.count - 1].next = nil
            }
            guard NSMaxRange(line) < ns.length else { break }
            line = ns.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
        }
        guard !edits.isEmpty else { return }
        var sel = selectedRange()
        for edit in edits.reversed() {
            replace(edit.range, with: edit.text, caret: nil)
            let delta = (edit.text as NSString).length - edit.range.length
            if edit.range.location < sel.location { sel.location += delta } else if edit.range.location < NSMaxRange(sel) { sel.length += delta }
        }
        setSelectedRange(sel)
    }

    /// Renumbers a contiguous ordered list starting at the line containing `location`.
    private func renumberList(after location: Int) {
        let ns = string as NSString
        var lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        guard let first = MDPattern.list.firstMatch(in: ns.substring(with: lineRange), range: NSRange(location: 0, length: lineRange.length)),
              let start = Int((ns.substring(with: lineRange) as NSString).substring(with: first.range(at: 2)).dropLast()) else { return }
        let indent = (ns.substring(with: lineRange) as NSString).substring(with: first.range(at: 1))
        var expected = start + 1
        var loc = NSMaxRange(lineRange)
        while loc < (string as NSString).length {
            let current = string as NSString
            lineRange = current.lineRange(for: NSRange(location: loc, length: 0))
            let text = current.substring(with: lineRange)
            guard let m = MDPattern.list.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
                  (text as NSString).substring(with: m.range(at: 1)) == indent else { break }
            let markerRange = m.range(at: 2)
            let marker = (text as NSString).substring(with: markerRange)
            guard let n = Int(marker.dropLast()) else { break }
            if n != expected {
                let caret = selectedRange()
                let new = "\(expected)\(marker.last!)"
                replace(NSRange(location: lineRange.location + markerRange.location, length: markerRange.length), with: new, caret: nil)
                setSelectedRange(caret)
            }
            expected += 1
            loc = NSMaxRange((string as NSString).lineRange(for: NSRange(location: loc, length: 0)))
        }
    }

    // MARK: Editing helpers (undoable)

    func replace(_ range: NSRange, with text: String, caret: Int?, select: NSRange? = nil) {
        programmaticDepth += 1
        defer { programmaticDepth -= 1 }
        // Only the part that changes is replaced, so undo selects just that (not a whole line).
        let (range, text) = Self.trimmedEdit(old: (string as NSString).substring(with: range) as NSString, new: text as NSString, at: range)
        if range.length > 0 || !text.isEmpty {
            guard shouldChangeText(in: range, replacementString: text) else { return }
            textStorage?.replaceCharacters(in: range, with: text)
            didChangeText()
        }
        if let select { setSelectedRange(select) } else if let caret { setSelectedRange(NSRange(location: caret, length: 0)) }
        // A key's edit keeps the caret in view, as AppKit's own edits do (a list's next item, a slash command).
        if isKeyboardEvent, window?.firstResponder === self, selectedRange().length == 0 { scrollRangeToVisible(selectedRange()) }
    }

    /// `old` → `new` at `range`, narrowed to the part that differs (never splitting a surrogate pair).
    static func trimmedEdit(old: NSString, new: NSString, at range: NSRange) -> (NSRange, String) {
        var head = 0
        while head < old.length, head < new.length, old.character(at: head) == new.character(at: head) { head += 1 }
        if head > 0, CFStringIsSurrogateHighCharacter(old.character(at: head - 1)) { head -= 1 }
        var tail = 0
        while tail < old.length - head, tail < new.length - head,
              old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) { tail += 1 }
        if tail > 0, CFStringIsSurrogateLowCharacter(old.character(at: old.length - tail)) { tail -= 1 }
        let changed = NSRange(location: range.location + head, length: old.length - head - tail)
        return (changed, new.substring(with: NSRange(location: head, length: new.length - head - tail)))
    }

    /// Backspace at the start of a line's text removes its prefix: a heading, list or checklist
    /// item, or quote becomes a plain line (indentation and all, so it never turns into code).
    func removeLinePrefix(at location: Int) -> Bool {
        let line = contentLineRange(at: location)
        let textStart = blockPrefixEnd(of: line)
        guard textStart > line.location, location == textStart, tableCell(at: location) == nil else { return false }
        replace(NSRange(location: line.location, length: textStart - line.location), with: "", caret: line.location)
        return true
    }

    /// Toggles an inline format on the selection (each line and table cell
    /// separately, never over a line prefix). With no selection it applies to
    /// the word around the caret, or to the next typed text between words.
    func toggleFormat(_ format: InlineFormat) {
        let ns = string as NSString
        var sel = selectedRange()
        if sel.length == 0 {
            let word = wordRange(at: sel.location)
            if word.length > 0, sel.location > word.location, sel.location < NSMaxRange(word) {
                sel = word
            } else {
                togglePendingFormat(format, at: sel.location)
                return
            }
        }
        let block = ns.lineRange(for: sel)
        var lines: [(range: NSRange, text: String, segments: [NSRange])] = []
        var loc = block.location
        while loc < NSMaxRange(block) {
            let line = contentLineRange(at: loc)
            loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0)))
            let local = NSIntersectionRange(sel, line)
            guard local.length > 0, isFormattableLine(line) else { continue }
            let text = ns.substring(with: line)
            let segments = InlineFormatter.segments(of: text, selection: NSRange(location: local.location - line.location, length: local.length))
            if !segments.isEmpty { lines.append((line, text, segments)) }
        }
        guard !lines.isEmpty else { NSSound.beep(); return }
        let turnOn = !lines.allSatisfy { l in l.segments.allSatisfy { InlineFormatter.isActive(format, in: l.text, segment: $0) } }

        // Rebuild each affected line, last segment first so earlier offsets hold.
        var newLines: [(range: NSRange, text: String, selection: NSRange?)] = []
        for l in lines {
            var text = l.text
            var selections: [NSRange] = []
            for seg in l.segments.reversed() {
                if turnOn == InlineFormatter.isActive(format, in: text, segment: seg) { continue }
                guard let edit = InlineFormatter.edit(format, on: turnOn, in: text, segment: seg) else { continue }
                text = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
                let delta = (edit.text as NSString).length - edit.range.length
                selections = selections.map { NSRange(location: $0.location + delta, length: $0.length) }
                selections.append(edit.selection)
            }
            let union = selections.reduce(NSRange?.none) { acc, r in acc.map { NSUnionRange($0, r) } ?? r }
            newLines.append((l.range, text, union))
        }
        guard newLines.contains(where: { $0.text != ns.substring(with: $0.range) }) else { NSSound.beep(); return }
        let span = NSRange(location: newLines.first!.range.location, length: NSMaxRange(newLines.last!.range) - newLines.first!.range.location)
        var result = ns.substring(with: span) as NSString
        var newSelection: NSRange?
        var offsetShift = 0
        for l in newLines {
            let local = NSRange(location: l.range.location - span.location + offsetShift, length: l.range.length)
            result = result.replacingCharacters(in: local, with: l.text) as NSString
            if let r = l.selection {
                let abs = NSRange(location: span.location + local.location + r.location, length: r.length)
                newSelection = newSelection.map { NSUnionRange($0, abs) } ?? abs
            }
            offsetShift += (l.text as NSString).length - l.range.length
        }
        replace(span, with: result as String, caret: nil, select: newSelection ?? NSRange(location: span.location, length: result.length))
    }

    /// Compatibility shim for callers that think in markers.
    func toggleWrap(_ marker: String) {
        switch marker {
        case "**", "__": toggleFormat(.bold)
        case "*", "_": toggleFormat(.italic)
        case "~~": toggleFormat(.strike)
        case "==": toggleFormat(.highlight)
        default: toggleFormat(.code)
        }
    }

    /// A line's range without its newline.
    func contentLineRange(at location: Int) -> NSRange {
        let ns = string as NSString
        var line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        if line.length > 0, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        return line
    }

    /// Lines inside fenced code, images, dividers and table dividers take no inline formatting.
    func isFormattableLine(_ line: NSRange) -> Bool {
        guard let s = textStorage, line.length > 0 else { return false }
        if s.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil { return false }
        if s.attribute(.typeAtomic, at: line.location, effectiveRange: nil) != nil { return false }
        let text = (string as NSString).substring(with: line)
        if MDPattern.blockImage.firstMatch(in: text, range: NSRange(location: 0, length: line.length)) != nil { return false }
        return true
    }

    private func togglePendingFormat(_ format: InlineFormat, at location: Int) {
        if pendingFormatLocation != location { pendingFormats = [:]; pendingFormatLocation = location }
        if pendingFormats[format] != nil { pendingFormats[format] = nil; return }
        let line = contentLineRange(at: location)
        guard isFormattableLine(line) || line.length == 0 else { NSSound.beep(); return }
        let text = (string as NSString).substring(with: line)
        let probe = closingRun(at: location)?.inner ?? location
        let active = InlineFormatter.isActive(format, in: text, segment: NSRange(location: probe - line.location, length: 0))
        pendingFormats[format] = !active
    }

    /// Types `typed` with the pending formats: wrapped in new markers, or
    /// stepped outside the closing markers of a format being turned off.
    private func insertWithPendingFormats(_ text: String, typed: String) -> Bool {
        let sel = selectedRange()
        guard !pendingFormats.isEmpty else { return false }
        guard sel.length == 0, sel.location == pendingFormatLocation, !text.contains("\n") else { pendingFormats = [:]; return false }
        var loc = sel.location
        var on = Set(pendingFormats.filter { $0.value }.keys)
        let off = Set(pendingFormats.filter { !$0.value }.keys)
        pendingFormats = [:]
        var exited = false
        for format in off {
            if let exit = exitPoint(of: format, at: closingRun(at: loc)?.inner ?? loc) { loc = exit.location; exited = true; on.formUnion(exit.reopen) }
        }
        on.subtract(off)
        let ns = string as NSString
        let typedLength = (text as NSString).length
        if (typed == " " || typed == "\t") && !on.isEmpty {
            // Markers can't hug a space: it goes in plain and the formats wait for the next character.
            replace(NSRange(location: loc, length: 0), with: typed, caret: loc + 1)
            pendingFormats = Dictionary(uniqueKeysWithValues: on.map { ($0, true) })
            pendingFormatLocation = loc + 1
            return true
        }
        if on.isEmpty {
            guard exited else { return false }
            replace(NSRange(location: loc, length: 0), with: text, caret: loc + typedLength)
            return true
        }
        insertWrapped(text, formats: on, at: loc)
        return true
    }

    /// Puts the caret exactly at `location`, even in the middle of a run of hidden markers
    /// (used to break a line between two touching spans).
    func placeCaretExactly(_ location: Int) {
        super.setSelectedRanges([NSValue(range: NSRange(location: location, length: 0))], affinity: .downstream, stillSelecting: false)
        selectionAnchor = location
    }

    /// Where to type so new text falls outside `format`'s span around the caret.
    private func exitPoint(of format: InlineFormat, at location: Int) -> (location: Int, reopen: Set<InlineFormat>)? {
        let ns = string as NSString
        let lineRange = contentLineRange(at: location)
        let line = ns.substring(with: lineRange) as NSString
        let local = location - lineRange.location
        let spans = InlineFormatter.spans(in: line as String)
        guard let span = spans.filter({ $0.formats.contains(format) && $0.content.location <= local && local <= NSMaxRange($0.content) })
            .min(by: { $0.content.length < $1.content.length }) else { return nil }
        func onlyMarkers(_ from: Int, _ to: Int) -> Bool {
            (from..<max(from, to)).allSatisfy { "*_~=`".utf16.contains(line.character(at: $0)) }
        }
        var reopen = span.formats.subtracting([format])
        if onlyMarkers(local, NSMaxRange(span.content)) {
            for s in spans where s != span && s.close.location >= local && NSMaxRange(s.close) <= span.close.location { reopen.formUnion(s.formats) }
            return (lineRange.location + NSMaxRange(span.close), reopen)
        }
        if onlyMarkers(span.content.location, local) {
            for s in spans where s != span && s.open.location >= NSMaxRange(span.open) && NSMaxRange(s.open) <= local { reopen.formUnion(s.formats) }
            return (lineRange.location + span.open.location, reopen)
        }
        return nil
    }

    /// Sets (or toggles off) a line prefix such as "## " on every selected line.
    func setLinePrefix(_ newPrefix: String, kind: LinePrefixKind) {
        let ns = string as NSString
        let sel = selectedRange()
        let lineRange = ns.lineRange(for: sel)
        let block = ns.substring(with: lineRange)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        // A table's rows keep no heading, list or quote prefix (one would break the table up): they stay as they are.
        var tableRows = Set<Int>()
        var at = lineRange.location
        for (i, line) in lines.enumerated() {
            if let s = textStorage, at < s.length, s.attribute(.typeTable, at: at, effectiveRange: nil) != nil { tableRows.insert(i) }
            at += (line as NSString).length + 1
        }
        guard tableRows.count < lines.count else { NSSound.beep(); return }

        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
        func leading(_ s: String) -> String { String(s.prefix { $0 == " " || $0 == "\t" }) }
        func width(_ s: String) -> Int { s.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
        func isItem(_ s: String) -> Bool { MDPattern.list.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
        let pattern: NSRegularExpression = switch kind {
        case .heading: MDPattern.heading
        case .quote: MDPattern.quote
        case .list, .task, .numbered: MDPattern.list
        }
        // Every line has the style (blank lines among others aside): it comes off. A quote is a quote at any depth.
        let allHave = lines.enumerated().allSatisfy { i, line in
            guard !tableRows.contains(i), !(lines.count > 1 && blank(line)) else { return true }
            guard let m = pattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return false }
            return kind == .quote || (line as NSString).substring(with: m.range).trimmingCharacters(in: .whitespaces) == newPrefix.trimmingCharacters(in: .whitespaces) || kind == .numbered && (line as NSString).substring(with: m.range(at: 2)).last == "."
        }
        // The selected lines so far that a later one could sit under (each less deep than the next, as
        // they were), with what each is now: its indent and whether it's a list item.
        var above: [(width: Int, indent: String, item: Bool)] = []
        // Numbers count per level: a nested numbered item starts its own list.
        var levels: [(width: Int, next: Int)] = []
        // Fenced code (a diagram's too) keeps its own indentation: its opening fence takes part as any
        // line, and the lines in it move with it (the style's mark at the fence's depth, the code's own
        // indentation after the mark), nothing in them read as a mark to take off. Code the style is on
        // (its fence no longer reads as one) is found with the style's own mark off each line, once.
        var starts: [Int] = []
        var p = lineRange.location
        for l in lines { starts.append(p); p += (l as NSString).length + 1 }
        let code = MarkdownStyler.scanBlocks(ns).code.filter { NSIntersectionRange($0, lineRange).length > 0 }
        var unmarked = lines
        var styledCode = [Int?](repeating: nil, count: lines.count)
        if allHave {
            let (own, template): (String, String) = switch kind {
            case .heading: (#"^#{1,6}[ \t]?"#, "")
            case .quote: (#"^([ \t]*)>[ \t]?"#, "$1")
            case .task: (#"^([ \t]*)[-*+][ \t]+\[[ xX]\][ \t]?"#, "$1")
            case .list, .numbered: (#"^([ \t]*)(?:[-*+]|\d+[.)])[ \t]?"#, "$1")
            }
            let mark = try! NSRegularExpression(pattern: own)
            unmarked = lines.map { mark.stringByReplacingMatches(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length), withTemplate: template) }
            var open: (index: Int, run: String)?
            for (i, u) in unmarked.enumerated() where !tableRows.contains(i) {
                let t = u.trimmingCharacters(in: .whitespaces)
                if let o = open {
                    styledCode[i] = o.index
                    if t == o.run { open = nil }
                } else if let r = t.range(of: #"^(`{3,}|~{3,})"#, options: .regularExpression) {
                    open = (i, String(t[r]))
                }
            }
        }
        var fences: [Int: (old: String, new: String)] = [:]
        func fence(_ at: Int) -> (old: String, new: String) {
            if let f = fences[at] { return f }
            let f = leading(ns.substring(with: ns.lineRange(for: NSRange(location: at, length: 0))))
            return (f, f)
        }
        var touchesCode = false
        var updated: [String] = []
        for (i, line) in lines.enumerated() {
            if blank(line) && lines.count > 1 { updated.append(line); continue }
            let indent = leading(line)
            var keep = indent
            var body: String
            var depth: Int?
            let pageCode = code.first { NSLocationInRange(starts[i], $0) && $0.location != starts[i] }
            if styledCode[i] != nil || pageCode != nil {
                let base = styledCode[i].map { fence(starts[$0]) } ?? fence(pageCode!.location)
                keep = base.new
                // Taking a style off takes off its own mark, once, and nothing else of the code's.
                body = Self.dropColumns(width(base.old), from: allHave ? unmarked[i] : line)
                touchesCode = true
            } else {
                let w = width(indent)
                while let last = above.last, last.width >= w { above.removeLast() }
                let owner = above.last
                if tableRows.contains(i) {
                    updated.append(line)
                    above.append((w, indent, false))
                    continue
                }
                // A nested line keeps its place (a list item or quote under its parent, or the text under
                // it the style is taken off), unless what it sits under, styled along with it, is no longer
                // a list item: then it goes to that line's depth. A heading, which can't be nested, goes
                // to the margin.
                body = String(line.dropFirst(indent.count))
                for r in [MDPattern.heading, MDPattern.quote, MDPattern.list] {
                    body = r.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: "")
                }
                if kind == .heading && !newPrefix.isEmpty && !allHave {
                    keep = ""
                } else if let owner, !owner.item {
                    keep = owner.indent
                }
                fences[starts[i]] = (indent, keep)
                depth = w
            }
            var prefix = allHave ? "" : newPrefix
            if kind == .numbered && !allHave {
                let k = width(keep)
                while let last = levels.last, last.width > k { levels.removeLast() }
                if levels.last?.width != k { levels.append((k, 1)) }
                prefix = "\(levels[levels.count - 1].next). "
                levels[levels.count - 1].next += 1
            }
            let new = keep + prefix + body
            updated.append(new)
            if let depth { above.append((depth, keep, isItem(new))) }
        }
        let result = updated.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        // Nothing to do (code, whose marks aren't styles, asked to lose one): say so.
        if touchesCode && result == block { NSSound.beep(); return }
        let caretDelta = (result as NSString).length - lineRange.length
        replace(lineRange, with: result, caret: nil)
        if sel.length == 0 {
            setSelectedRange(NSRange(location: min(max(lineRange.location, sel.location + caretDelta), lineRange.location + (result as NSString).length - (trailingNewline ? 1 : 0)), length: 0))
        } else {
            setSelectedRange(NSRange(location: lineRange.location, length: (result as NSString).length - (trailingNewline ? 1 : 0)))
        }
    }

    enum LinePrefixKind { case heading, quote, list, numbered, task }

    func insertSnippet(_ snippet: String, caretOffset: Int? = nil, at range: NSRange? = nil) {
        let r = range ?? selectedRange()
        if snippet.contains("\n") {
            // A block can't go in a table (it would split the row, so the table): it goes after it.
            if insertBlockAfterTable(snippet, caret: caretOffset, for: r) { return }
            // Nor in a list item's line (it would end the item there): it goes under the item, nested.
            if insertBlockUnderItem(snippet, caret: caretOffset, replacing: r) { return }
        }
        let ns = string as NSString
        var text = snippet
        var offset = caretOffset ?? (snippet as NSString).length
        // Block snippets start on their own line (as drawn: after indentation that is hidden is the start).
        if snippet.hasPrefix("\n") == false, snippet.contains("\n"), r.location > 0,
           ns.character(at: r.location - 1) != 10, !startsDrawnLine(r.location) { text = "\n" + text; offset += 1 }
        // Where the line's indentation is hidden (in a zoomed item, under an item), the block stays there whole.
        (text, offset) = indentedTemplate(text, at: r.location, caret: offset)
        replace(r, with: text, caret: r.location + offset)
    }

    // MARK: Links

    func link(at point: NSPoint) -> URL? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p) else { return nil }
        let idx = lm.characterIndexForGlyph(at: glyph)
        guard idx < storage.length, let raw = storage.attribute(.typeLink, at: idx, effectiveRange: nil) as? String else { return nil }
        if let url = URL(string: raw), url.scheme != nil { return url }
        if raw.hasPrefix("/") || raw.hasPrefix("~") { return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath) }
        return URL(string: "https://" + raw)
    }

    override func mouseDown(with event: NSEvent) {
        events?.textViewWillMouseDown(self)
        let point = convert(event.locationInWindow, from: nil)
        if followPageLinkOnClick(event) { return }
        if event.modifierFlags.contains(.command), let url = link(at: point) {
            NSWorkspace.shared.open(url)
            return
        }
        if let box = taskBox(at: point) {
            toggleTask(at: box)
            return
        }
        if foldCapsuleClick(at: point) { return }
        // A click on a bullet zooms into its item, the way a section is zoomed into; a drag from it
        // selects as usual.
        if let anchor = bulletZoomAnchor(for: event) {
            if outlining.bulletHoverAnchor != anchor { setBulletHover(anchor) }
            pressBullet(true)
            guard mouseStaysPut(after: event) else {
                setBulletHover(nil)
                return super.mouseDown(with: event)
            }
            pressBullet(false)
            window?.makeFirstResponder(self)
            if !zoom(into: anchor) { setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0)) }
            return
        }
        super.mouseDown(with: event)
    }

    /// Location of the checklist box character under `point`, if any.
    private func taskBox(at point: NSPoint) -> Int? {
        guard let storage = textStorage else { return nil }
        // Not a box folded away: its rect sits over the folded line.
        for (range, _) in attributeRuns(.typeTaskBox, in: visibleCharacterRange()) where !isCollapsed(range.location) {
            let rect = checkboxRect(forCharacterAt: range.location).insetBy(dx: -4, dy: -4)
            if rect.contains(point), range.location < storage.length { return range.location }
        }
        return nil
    }

    private func toggleTask(at boxMid: Int) {
        let ns = string as NSString
        guard boxMid > 0, boxMid + 1 < ns.length else { return }
        let current = ns.substring(with: NSRange(location: boxMid, length: 1))
        let caret = selectedRange()
        let ticking = current.lowercased() != "x"
        replace(NSRange(location: boxMid, length: 1), with: ticking ? "x" : " ", caret: nil)
        setSelectedRange(caret)
        revealStrike(forTaskAt: boxMid, striking: ticking)
    }

    // MARK: Hidden syntax (glyph generation)

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        let count = glyphRange.length
        var newProps: [NSLayoutManager.GlyphProperty]?
        var newGlyphs: [CGGlyph]?
        for i in 0..<count {
            let ci = charIndexes[i]
            guard ci < storage.length else { continue }
            if storage.attribute(.typeHidden, at: ci, effectiveRange: nil) != nil || isCollapsed(ci) {
                // Zero-width control glyphs (not .null) so leading hidden syntax stays on its own line.
                if newProps == nil { newProps = Array(UnsafeBufferPointer(start: props, count: count)) }
                newProps![i] = .controlCharacter
            } else if let sub = storage.attribute(.typeGlyph, at: ci, effectiveRange: nil) as? String,
                      let unit = sub.utf16.first {
                var chars = [unit]
                var g: CGGlyph = 0
                if CTFontGetGlyphsForCharacters(aFont as CTFont, &chars, &g, 1) {
                    if newGlyphs == nil { newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count)) }
                    newGlyphs![i] = g
                }
            }
        }
        guard newProps != nil || newGlyphs != nil else { return 0 }
        let finalGlyphs = newGlyphs ?? Array(UnsafeBufferPointer(start: glyphs, count: count))
        let finalProps = newProps ?? Array(UnsafeBufferPointer(start: props, count: count))
        layoutManager.setGlyphs(finalGlyphs, properties: finalProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return count
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        if let s = layoutManager.textStorage, charIndex < s.length,
           s.attribute(.typeHidden, at: charIndex, effectiveRange: nil) != nil || isCollapsed(charIndex),
           (s.string as NSString).character(at: charIndex) != 10 {
            return .zeroAdvancement
        }
        return action
    }

    /// A collapsed line (see TypeTextView+Collapse) takes no room; the first line a zoom shows has none above it.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0 else { return false }
        let chars = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        if chars.location == outlining.zoom?.location, chars.location > 0 {
            // The first line a zoom shows tops the page: no paragraph spacing above it. (TextKit leaves
            // it out after the collapsed lines at first, but adds it when it lays the page out again, as
            // when the window is resized, and the title would drop.)
            let above = lineFragmentUsedRect.pointee.minY - lineFragmentRect.pointee.minY
            guard above > 0 else { return false }
            lineFragmentRect.pointee.size.height -= above
            lineFragmentUsedRect.pointee.origin.y -= above
            baselineOffset.pointee -= above
            return true
        }
        guard chars.length > 0, isCollapsed(chars.location), isCollapsed(NSMaxRange(chars) - 1) else { return false }
        lineFragmentRect.pointee.size.height = 0
        lineFragmentUsedRect.pointee.size.height = 0
        lineFragmentUsedRect.pointee.size.width = 0
        baselineOffset.pointee = 0
        return true
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        scheduleImageLayout(textChanged: false)
        scheduleCaretUpdate(animated: false)
    }

    func isHidden(_ i: Int) -> Bool {
        guard let s = textStorage, i >= 0, i < s.length else { return false }
        return s.attribute(.typeHidden, at: i, effectiveRange: nil) != nil
    }

    private func isHiddenPrefix(_ i: Int) -> Bool {
        guard let s = textStorage, i >= 0, i < s.length else { return false }
        return s.attribute(.typeHiddenPrefix, at: i, effectiveRange: nil) != nil
    }

    /// Keeps the caret out of the middle of hidden syntax, and after hidden line prefixes.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        var ranges = ranges
        if let zoom = outlining.zoom {
            // Zoomed in, nothing outside the section can be selected (and so deleted or overtyped).
            ranges = ranges.map { NSValue(range: keptInZoom($0.rangeValue, zoom)) }
        }
        if ranges.count == 1, let r = ranges.first?.rangeValue, r.length > 0 {
            let whole = expandedOverAtomicLines(r)
            if whole != r { ranges = [NSValue(range: whole)] }
        }
        if isNavigating, isKeyboardEvent, !outlining.hidden.isEmpty, let whole = selectionOverFolds(ranges.map(\.rangeValue), from: selectedRange()) {
            ranges = [NSValue(range: whole)]
        }
        if ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0, r.location <= (string as NSString).length {
            let old = selectedRange().location
            // Staying put at the very start keeps the caret above a top image (Left or Up there).
            let forward = r.location > old || (r.location == old && r.location > 0)
            // Never on a collapsed line (a fold, a zoom, a drawn block's source): past it, or to the line above.
            func snapped(forward: Bool) -> Int {
                var loc = snapOutOfAtomicLines(r.location, forward: forward)
                for _ in 0..<8 {
                    let next = snapOutOfAtomicLines(snapOutOfCollapsedLines(loc, forward: forward), forward: forward)
                    if next == loc { break }
                    loc = next
                }
                return loc
            }
            var loc = snapped(forward: forward)
            // Nothing shows below (a fold or a drawn block ends the page): the line above it.
            if forward, caretRestsOnCollapsedLine(loc) { loc = snapped(forward: false) }
            if loc != r.location { ranges = [NSValue(range: NSRange(location: loc, length: 0))] }
        }
        if ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0 {
            let old = selectedRange().location
            var loc = r.location
            let ns = string as NSString
            let lineStart = ns.lineRange(for: NSRange(location: min(loc, ns.length), length: 0)).location
            // (Left onto a one-character prefix, as a tab nesting a line under a list item, goes on
            // to the line above, below.)
            if isHiddenPrefix(loc) && (loc == lineStart || !isHiddenPrefix(loc - 1)) && !(steppingByCharacter && loc < old) {
                // Never type in front of a hidden heading / quote / checklist prefix.
                while isHiddenPrefix(loc) { loc += 1 }
            } else if isHidden(loc) && isHidden(loc - 1) {
                if loc >= old { while isHidden(loc) { loc += 1 } } else { while isHidden(loc - 1) { loc -= 1 } }
            }
            if isNavigating, loc <= ns.length {
                // Never in front of a bullet, number, checkbox or heading mark: the caret starts at the text.
                // Stepping back from there (a character or a word) goes on to the end of the line above;
                // anything else (Home, ⌘←, a click) stays at the text.
                let line = contentLineRange(at: loc)
                let textStart = blockPrefixEnd(of: line)
                if loc >= line.location, loc < textStart {
                    let steppingBack = steppingByCharacter || wordStepDepth > 0
                    loc = old == textStart && loc < old && line.location > 0 && steppingBack ? line.location - 1 : textStart
                    // The line above may be folded away: the end of the line shown above it.
                    for _ in 0..<8 where loc < line.location && isCollapsed(loc) { loc = snapOutOfCollapsedLines(loc, forward: false) }
                }
            }
            if loc != r.location { ranges = [NSValue(range: NSRange(location: loc, length: 0))] }
        }
        if ranges.count == 1, let r = ranges.first?.rangeValue, isNavigating {
            // In a table the caret keeps to a cell's text (edits place it themselves).
            let old = selectedRange()
            if r.length == 0, let loc = tableCaret(for: r.location, from: old.location), loc != r.location {
                ranges = [NSValue(range: NSRange(location: loc, length: 0))]
            } else if let fixed = tableSelection(for: r, from: old) {
                ranges = [NSValue(range: fixed)]
            }
        }
        if ranges.count == 1, let r = ranges.first?.rangeValue, let fixed = keepingEscapesWhole(r, movingForward: r.location >= selectedRange().location), fixed != r {
            ranges = [NSValue(range: fixed)]
        }
        let before = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        let now = selectedRange()
        if now.length == 0 {
            selectionAnchor = now.location
        } else if let a = selectionAnchor, a == now.location || a == NSMaxRange(now) {
            // Still one of its ends: grown or shrunk from the other.
        } else {
            // Otherwise the end it shares with what it was (a word or line selection dragged, a
            // Shift-click before it): from a caret, the caret's place; neither, its start.
            let end = NSMaxRange(now)
            let endStayed = before.length == 0 ? end == before.location : end == NSMaxRange(before) && now.location != before.location
            selectionAnchor = endStayed ? end : now.location
        }
        // Type in the styling of the drawn text before the caret (AppKit may use the hidden marker's, or the body's).
        if !stillSelecting, ranges.count == 1, ranges[0].rangeValue.length == 0 { refreshTypingAttributes() }
        if let r = ranges.first?.rangeValue, r.length > 0 || r.location != pendingFormatLocation { pendingFormats = [:] }
        if let r = ranges.first?.rangeValue, r.length > 0 || r.location != rejoin?.location { rejoin = nil }
        updateImageSelection()
        scheduleCaretUpdate(animated: !stillSelecting && isKeyboardEvent)
    }

    /// Set while the arrow keys move the caret one character (a step out of a table cell's text goes to the next cell).
    private(set) var steppingByCharacter: Bool {
        get { stepDepth > 0 }
        set { stepDepth += newValue ? 1 : -1 }
    }

    private func stepping(_ move: () -> Void) {
        steppingByCharacter = true
        defer { steppingByCharacter = false }
        let start = selectedRange()
        move()
        // A press that only crossed hidden syntax (a span's closing **, a link's target) goes on
        // to the next drawn character, so every press visibly moves the caret.
        var last = start
        for _ in 0..<1024 {
            let now = selectedRange()
            guard now != last, crossedOnlyHidden(from: start, to: now) else { return }
            last = now
            move()
        }
    }

    override func moveLeft(_ sender: Any?) { stepping { super.moveLeft(sender) } }
    override func moveRight(_ sender: Any?) { stepping { super.moveRight(sender) } }
    override func moveBackward(_ sender: Any?) { stepping { super.moveBackward(sender) } }
    override func moveForward(_ sender: Any?) { stepping { super.moveForward(sender) } }
    override func moveLeftAndModifySelection(_ sender: Any?) { stepping { super.moveLeftAndModifySelection(sender) } }
    override func moveRightAndModifySelection(_ sender: Any?) { stepping { super.moveRightAndModifySelection(sender) } }
    override func moveBackwardAndModifySelection(_ sender: Any?) { stepping { super.moveBackwardAndModifySelection(sender) } }
    override func moveForwardAndModifySelection(_ sender: Any?) { stepping { super.moveForwardAndModifySelection(sender) } }

    /// A selection change made by moving (keys, clicks), not by an edit placing the caret.
    var isNavigating: Bool {
        userEditDepth == 0 && programmaticDepth == 0 && undoManager?.isUndoing != true && undoManager?.isRedoing != true
    }

    // MARK: Atomic lines (images, dividers, hidden code fences)

    /// The atomic line at `location` (its range without the newline), if any.
    func atomicLine(at location: Int) -> (range: NSRange, kind: AtomicKind)? {
        guard let s = textStorage, s.length > 0, location <= s.length else { return nil }
        let line = contentLineRange(at: location)
        guard line.length > 0, NSLocationInRange(location, NSRange(location: line.location, length: line.length + 1)),
              let raw = s.attribute(.typeAtomic, at: line.location, effectiveRange: nil) as? String,
              let kind = AtomicKind(rawValue: raw) else { return nil }
        return (line, kind)
    }

    /// `range` grown to cover every atomic line it only partly covers, so a
    /// delete, cut or overtype never leaves half an image, rule, fence or divider.
    /// A range that merely touches a line's boundary is left alone.
    func expandedOverAtomicLines(_ range: NSRange) -> NSRange {
        var start = range.location, end = NSMaxRange(range)
        if let a = atomicLine(at: start), start > a.range.location, start < NSMaxRange(a.range) { start = a.range.location }
        if let a = atomicLine(at: end), end > a.range.location, end < NSMaxRange(a.range) { end = NSMaxRange(a.range) }
        return expandedOverBoards(NSRange(location: start, length: end - start))
    }

    /// Moves a caret position off atomic lines: to the next line when moving
    /// forward, to the end of the previous line when moving back.
    func snapOutOfAtomicLines(_ location: Int, forward: Bool) -> Int {
        let length = (string as NSString).length
        var loc = location
        for _ in 0..<64 {
            guard let a = atomicLine(at: loc) else { return loc }
            let end = NSMaxRange(a.range)
            if forward {
                guard end < length else { return end }
                loc = end + 1
            } else if a.range.location > 0 {
                loc = a.range.location - 1
            } else {
                // Above an image (or divider, or code) that starts the document: where text above it goes.
                return a.range.location
            }
        }
        return loc
    }

    /// Return just before an image, divider or code block (at the top of the document)
    /// opens an empty line above it, with the caret on it.
    private func newlineBeforeAtomicLine() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, let a = atomicLine(at: sel.location), sel.location == a.range.location else { return false }
        replace(NSRange(location: sel.location, length: 0), with: "\n", caret: sel.location)
        return true
    }

    /// Typing next to (or over) an image or divider puts the text on its own line.
    private func typeBesideAtomicLine(_ typed: String) -> Bool {
        if typeBesideSelectedBoard(typed) { return true }
        let sel = selectedRange()
        guard let a = atomicLine(at: sel.location) else { return false }
        let typedLength = (typed as NSString).length
        let end = NSMaxRange(a.range)
        if sel.length > 0 {
            guard NSMaxRange(sel) <= end, a.kind == .image || a.kind == .rule else { return false }
            replace(NSRange(location: end, length: 0), with: "\n" + typed, caret: end + 1 + typedLength)
            return true
        }
        if sel.location == end {
            replace(NSRange(location: end, length: 0), with: "\n" + typed, caret: end + 1 + typedLength)
            return true
        }
        if sel.location == a.range.location {
            replace(NSRange(location: sel.location, length: 0), with: typed + "\n", caret: sel.location + typedLength)
            return true
        }
        return false
    }

    /// Return with an image selected opens a new line below it.
    private func newlineAfterSelectedAtomicLine() -> Bool {
        if newlineAfterSelectedBoard() { return true }
        let sel = selectedRange()
        guard sel.length > 0, let a = atomicLine(at: sel.location), NSMaxRange(sel) <= NSMaxRange(a.range) else { return false }
        let end = NSMaxRange(a.range)
        replace(NSRange(location: end, length: 0), with: "\n", caret: end + 1)
        return true
    }

    /// Deletes a selected image or divider, line and all.
    private func deleteSelectedAtomicLine(_ sel: NSRange) -> Bool {
        guard sel.length > 0, let a = atomicLine(at: sel.location), NSMaxRange(sel) <= NSMaxRange(a.range),
              a.kind == .image || a.kind == .rule else { return false }
        deleteLine(containing: a.range)
        return true
    }

    /// Backspace at the start of the line after an image or divider selects
    /// it (a second Backspace deletes it); after a hidden code fence or table
    /// divider it steps over it instead of merging lines.
    private func backspaceAfterAtomicLine(at loc: Int) -> Bool {
        let ns = string as NSString
        guard loc > 0, ns.character(at: loc - 1) == 10, let a = atomicLine(at: loc - 1), NSMaxRange(a.range) == loc - 1 else { return false }
        if a.kind == .fence, let block = codeBlock(containing: a.range.location) {
            if block.location == a.range.location {
                if backspaceAtCodeBlockStart(block, at: loc) { return true }
            } else if codeBlockBody(block).length == 0 {
                // After a block with no line inside: there's nowhere to step to, so select it.
                setSelectedRange(block)
                return true
            }
        }
        let current = contentLineRange(at: loc)
        if current.length == 0, NSMaxRange(current) < ns.length {
            // An empty line below an image: remove the empty line, keep the image.
            replace(NSRange(location: loc, length: 1), with: "", caret: loc)
            return true
        }
        switch a.kind {
        case .image, .rule, .diagram:
            setSelectedRange(a.range)
        case .board:
            selectBoard(at: a.range.location)
        case .fence, .tableDivider:
            if a.range.location > 0 { super.setSelectedRanges([NSValue(range: NSRange(location: a.range.location - 1, length: 0))], affinity: .downstream, stillSelecting: false) }
        }
        return true
    }

    /// The end of the hidden indentation that nests a code line under a list item (or in a zoomed
    /// item), or nil for a code line without one (or a line that isn't code).
    private func nestedCodeTextStart(_ line: NSRange) -> Int? {
        guard let s = textStorage, line.length > 0, line.location < s.length,
              s.attribute(.typeCodeBlock, at: line.location, effectiveRange: nil) != nil,
              s.attribute(.typeAtomic, at: line.location, effectiveRange: nil) == nil else { return nil }
        let ns = string as NSString
        var end = line.location
        while end < NSMaxRange(line), isHiddenPrefix(end), ns.character(at: end) == 32 || ns.character(at: end) == 9 { end += 1 }
        return end > line.location ? end : nil
    }

    /// Backspace just after the hidden indentation of a nested code line: as at the start of a code
    /// line on the page. The line joins the one above (the indentation goes with the line break),
    /// or, after the opening fence, the block's own rules apply.
    private func backspaceInNestedCode(at location: Int) -> Bool {
        let line = contentLineRange(at: location)
        guard line.location > 0, nestedCodeTextStart(line) == location else { return false }
        if backspaceAfterAtomicLine(at: line.location) { return true }
        replace(NSRange(location: line.location - 1, length: location - line.location + 1), with: "", caret: line.location - 1)
        return true
    }

    /// Return on a nested code line: the new line takes the hidden indentation that nests it, so it
    /// stays in the block, under the item.
    func newlineInNestedCode() -> Bool {
        guard !hasMarkedText() else { return false }
        let sel = selectedRange()
        let line = contentLineRange(at: sel.location)
        guard NSMaxRange(sel) <= NSMaxRange(line), let textStart = nestedCodeTextStart(line), sel.location >= textStart else { return false }
        let indent = (string as NSString).substring(with: NSRange(location: line.location, length: textStart - line.location))
        replace(sel, with: "\n" + indent, caret: sel.location + 1 + (indent as NSString).length)
        return true
    }

    /// Backspace at the start of a code block's first line: an empty block goes, leaving an empty
    /// line in its place; otherwise the whole block is selected, so a second Backspace deletes it.
    /// (An empty first line with more code below just goes, as usual.)
    private func backspaceAtCodeBlockStart(_ block: NSRange, at loc: Int) -> Bool {
        let ns = string as NSString
        guard loc <= NSMaxRange(block) else { return false }
        if ns.substring(with: codeBlockBody(block)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            replace(block, with: "", caret: block.location)
            return true
        }
        guard contentLineRange(at: loc).length > 0 else { return false }
        setSelectedRange(block)
        return true
    }

    /// The fenced code block (fences included, final newline not) holding `location`.
    func codeBlock(containing location: Int) -> NSRange? {
        let ns = string as NSString
        guard ns.range(of: "```").location != NSNotFound || ns.range(of: "~~~").location != NSNotFound else { return nil }
        return MarkdownStyler.scanBlocks(ns).code.first { location >= $0.location && location <= NSMaxRange($0) }
    }

    /// The code inside `block`, between its fences.
    func codeBlockBody(_ block: NSRange) -> NSRange {
        let ns = string as NSString
        let open = contentLineRange(at: block.location)
        let start = min(NSMaxRange(open) + 1, NSMaxRange(block))
        var end = NSMaxRange(block)
        let last = contentLineRange(at: max(block.location, end - 1))
        if last.location > open.location {
            let fence = ns.substring(with: last).trimmingCharacters(in: .whitespaces)
            if fence.hasPrefix("```") || fence.hasPrefix("~~~") { end = last.location - 1 }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    /// Removes the code block holding `location`, fences and all (the context menu's Delete Code Block).
    func deleteCodeBlock(at location: Int) {
        guard let block = codeBlock(containing: location) else { return }
        deleteLine(containing: block)
    }

    /// Copies the code inside the block holding `location`, without its fences.
    func copyCodeBlock(at location: Int, to pb: NSPasteboard = .general) {
        guard let block = codeBlock(containing: location) else { return }
        pb.clearContents()
        pb.setString((string as NSString).substring(with: codeBlockBody(block)), forType: .string)
    }

    /// Forward Delete at the end of the line before an image or divider selects it.
    private func deleteForwardBeforeAtomicLine(at loc: Int) -> Bool {
        let ns = string as NSString
        guard loc < ns.length, ns.character(at: loc) == 10, let a = atomicLine(at: loc + 1), a.range.location == loc + 1 else { return false }
        switch a.kind {
        case .image, .rule, .diagram:
            setSelectedRange(a.range)
        case .board:
            selectBoard(at: a.range.location)
        case .fence, .tableDivider:
            if NSMaxRange(a.range) < ns.length { setSelectedRange(NSRange(location: NSMaxRange(a.range) + 1, length: 0)) }
        }
        return true
    }

    /// Removes the whole line containing `range`, newline included.
    func deleteLine(containing range: NSRange) {
        let ns = string as NSString
        var line = ns.lineRange(for: range)
        if NSMaxRange(line) == ns.length, line.location > 0, line.length > 0, ns.character(at: NSMaxRange(line) - 1) != 10 {
            line = NSRange(location: line.location - 1, length: line.length + 1)
        }
        replace(line, with: "", caret: line.location)
    }

    /// Backspace that respects hidden markers: never silently deletes syntax.
    override func deleteBackward(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        if deleteSelectedBoard(sel) { return }
        if deleteSelectedDiagram() { return }
        if deleteSelectedAtomicLine(sel) { return }
        if deleteKeepingTables(sel) { return }
        if sel.length > 0, needsVisibleDeletion(sel) { deleteVisible(sel); return }
        if sel.length == 0, backspaceInNestedCode(at: sel.location) { return }
        if sel.length == 0, backspaceInZoom(at: sel.location) { return }
        if sel.length == 0, removeLinePrefix(at: sel.location) { return }
        if sel.length == 0, backspaceInComment(at: sel.location) { return }
        if sel.length == 0, backspaceAfterBoard(at: sel.location) { return }
        if sel.length == 0, backspaceAfterDiagram(at: sel.location) { return }
        if sel.length == 0, backspaceOnBlankLineBelowHiddenLines(at: sel.location) { return }
        if sel.length == 0, backspaceAfterAtomicLine(at: sel.location) { return }
        if sel.length == 0, backspaceAtTableStart(sel.location) { return }
        if sel.length == 0, backspaceAtTableCellStart(sel.location) { return }
        if sel.length == 0, backspaceAfterTable(at: sel.location) { return }
        if sel.length == 0, stepOverTablePipe(backward: true, at: sel.location) { return }
        if sel.length == 0, sel.location >= 2, isEscapeBackslash(sel.location - 2) {
            replace(NSRange(location: sel.location - 2, length: 2), with: "", caret: sel.location - 2)
            return
        }
        guard sel.length == 0, sel.location > 0 else {
            let ghost = sel.length == 0 && sel.location > 0 ? captureGhost(of: (string as NSString).rangeOfComposedCharacterSequence(at: sel.location - 1)) : nil
            super.deleteBackward(sender)
            if let ghost { caretOverlay.fadeOutGhost(ghost.image, frame: ghost.frame) }
            return
        }
        let ns = string as NSString
        var loc = sel.location
        if isHiddenPrefix(loc - 1) {
            // Remove the whole line prefix (heading → body text, quote/task → plain line).
            var start = loc - 1
            while start > 0 && isHiddenPrefix(start - 1) && ns.character(at: start - 1) != 10 { start -= 1 }
            replace(NSRange(location: start, length: loc - start), with: "", caret: start)
            return
        }
        if isHidden(loc - 1) {
            while loc > 0 && isHidden(loc - 1) { loc -= 1 }
            guard loc > 0 else { return }
            if isHiddenPrefix(loc - 1) { super.setSelectedRanges([NSValue(range: NSRange(location: loc, length: 0))], affinity: .downstream, stillSelecting: false); deleteBackward(sender); return }
            let target = isEscapeBackslash(loc - 2) ? NSRange(location: loc - 2, length: 2) : ns.rangeOfComposedCharacterSequence(at: loc - 1)
            let ghost = captureGhost(of: target)
            replace(target, with: "", caret: target.location)
            if let ghost { caretOverlay.fadeOutGhost(ghost.image, frame: ghost.frame) }
            return
        }
        let previous = ns.rangeOfComposedCharacterSequence(at: loc - 1)
        // The last character of a link label or span takes its syntax with it.
        if needsVisibleDeletion(previous) { deleteVisible(previous); return }
        let ghost = captureGhost(of: previous)
        super.deleteBackward(sender)
        if let ghost { caretOverlay.fadeOutGhost(ghost.image, frame: ghost.frame) }
    }

    override func deleteForward(_ sender: Any?) {
        userEditDepth += 1
        defer { userEditDepth -= 1 }
        let sel = selectedRange()
        if deleteSelectedBoard(sel) { return }
        if deleteSelectedDiagram() { return }
        if deleteSelectedAtomicLine(sel) { return }
        if deleteKeepingTables(sel) { return }
        if sel.length == 0, deleteForwardBeforeDiagram(at: sel.location) { return }
        if sel.length == 0, deleteForwardBeforeAtomicLine(at: sel.location) { return }
        if sel.length == 0, isAtTableCellEdge(sel.location, backward: false) { return }
        if sel.length == 0, stepOverTablePipe(backward: false, at: sel.location) { return }
        if sel.length > 0, needsVisibleDeletion(sel) { deleteVisible(sel); return }
        if sel.length == 0, sel.location < (string as NSString).length, (string as NSString).character(at: sel.location) == 10 {
            // Joining the next line: it takes this line's kind (its prefix goes), and nothing drawn as a unit is cut.
            deleteVisible(NSRange(location: sel.location, length: 1))
            return
        }
        if sel.length == 0, isEscapeBackslash(sel.location) {
            replace(NSRange(location: sel.location, length: 2), with: "", caret: sel.location)
            return
        }
        if sel.length == 0, isHidden(sel.location) {
            // Forward-delete never eats half a marker: it removes the first drawn character after the hidden run.
            let ns = string as NSString
            var end = sel.location
            while isHidden(end), !isEscapeBackslash(end) { end += 1 }
            guard end < ns.length else { return }
            replace(isEscapeBackslash(end) ? NSRange(location: end, length: 2) : ns.rangeOfComposedCharacterSequence(at: end), with: "", caret: sel.location)
            return
        }
        if sel.length == 0, sel.location < (string as NSString).length {
            let next = (string as NSString).rangeOfComposedCharacterSequence(at: sel.location)
            if needsVisibleDeletion(next) { deleteVisible(next); return }
        }
        super.deleteForward(sender)
    }

    // MARK: Decorations (quote bars, rules, checkboxes)

    func visibleCharacterRange() -> NSRange {
        guard let lm = layoutManager, let tc = textContainer else { return NSRange(location: 0, length: 0) }
        var rect = visibleRect
        rect.origin.x -= textContainerOrigin.x
        rect.origin.y -= textContainerOrigin.y
        let glyphs = lm.glyphRange(forBoundingRect: rect, in: tc)
        return lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// The runs of `key` in `range`; with `whole`, each run is extended to its full extent.
    func attributeRuns(_ key: NSAttributedString.Key, in range: NSRange, whole: Bool = false) -> [(NSRange, Any)] {
        guard let s = textStorage, range.length > 0 else { return [] }
        let all = NSRange(location: 0, length: s.length)
        var runs: [(NSRange, Any)] = []
        s.enumerateAttribute(key, in: NSIntersectionRange(range, all)) { v, r, _ in
            guard let v else { return }
            var run = r
            if whole { _ = s.attribute(key, at: r.location, longestEffectiveRange: &run, in: all) }
            runs.append((run, v))
        }
        return runs
    }

    /// The checkbox square drawn over a task's hidden "[ ]", centered on the
    /// line's text (midway between baseline and cap height).
    func checkboxRect(forCharacterAt index: Int) -> NSRect {
        guard let lm = layoutManager, let config else { return .zero }
        let g = lm.glyphIndexForCharacter(at: index)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let loc = lm.location(forGlyphAt: g)
        let font = (textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: config.fontSize)
        let size = MarkdownStyler.taskBoxSide(bodySize: config.fontSize, font: font)
        let baseline = frag.minY + loc.y
        let midY = baseline - font.capHeight / 2
        var x = frag.minX + loc.x + textContainerOrigin.x
        if lineRunsRightToLeft(index), let s = textStorage {
            // Right to left the box's room (the character it is drawn over, kerned) runs from the box
            // on the bullet's side to the text: the box takes its right end, the gap faces the text.
            let ns = s.string as NSString
            let kern = (s.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat) ?? 0
            x += (ns.substring(with: NSRange(location: index, length: 1)) as NSString).size(withAttributes: [.font: font]).width + kern - size
        }
        let rect = NSRect(x: x, y: midY - size / 2 + textContainerOrigin.y, width: size, height: size)
        return backingAlignedRect(rect, options: .alignAllEdgesNearest)
    }

    private func drawCheckbox(in r: NSRect, checked: Bool) {
        let box = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: r.width * 0.26, yRadius: r.width * 0.26)
        if checked {
            palette.accent.setFill()
            box.fill()
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: r.minX + r.width * 0.27, y: r.minY + r.height * 0.52))
            mark.line(to: NSPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.69))
            mark.line(to: NSPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.33))
            mark.lineWidth = max(1.5, r.width * 0.12)
            mark.lineCapStyle = .round
            mark.lineJoinStyle = .round
            palette.onAccent.setStroke()
            mark.stroke()
        } else {
            box.lineWidth = 1.5
            palette.muted.setStroke()
            box.stroke()
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        decorationRect = rect
    }

    /// Quote bars, rules, table grids and checkboxes, drawn over the selection and under the text.
    /// `glyphs` is what is being drawn, which can reach past the visible rect
    /// (AppKit draws ahead while scrolling); runs that start or end outside it are taken whole.
    func drawDecorations(glyphs: NSRange) {
        guard let lm = layoutManager else { return }
        let rect = decorationRect ?? visibleRect
        let visible = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        // Quote bars
        palette.accent.dynamicAlpha(0.55).setFill()
        for (range, _) in attributeRuns(.typeQuoteBar, in: visible, whole: true) where !isCollapsed(range.location) {
            for (part, rightToLeft) in quoteBarParts(range) {
                let glyphs = lm.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
                var union = NSRect.null
                lm.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in union = union.union(used) }
                guard !union.isNull else { continue }
                NSBezierPath(roundedRect: quoteBarRect(union, rightToLeft: rightToLeft), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Horizontal rules (accent-colored while selected, before Backspace deletes them)
        let selection = selectedRange()
        for (range, _) in attributeRuns(.typeRule, in: visible) where !isCollapsed(range.location) {
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let y = frag.midY + textContainerOrigin.y
            let selected = selection.length > 0 && NSIntersectionRange(selection, range).length > 0
            (selected ? palette.accent : palette.rule).setFill()
            // Nested under a list item: from the item's text to the column's other edge.
            let indent = (textStorage?.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
            let x = textContainerOrigin.x + (indent > 0 && !lineRunsRightToLeft(range.location) ? indent : 0)
            NSRect(x: x, y: y.rounded() - (selected ? 0.5 : 0), width: columnWidth - indent, height: selected ? 2 : 1).fill()
        }

        // Tables
        var drawnTables = Set<Int>()
        for (run, _) in attributeRuns(.typeTable, in: visible) {
            guard let table = tableBlock(at: run.location), !isCollapsed(table.location), drawnTables.insert(table.location).inserted else { continue }
            drawTableGrid(table)
        }

        // The threads from list items down to what is nested under them
        drawListThreads(in: visible, rect: rect)

        // Checkboxes
        for (range, value) in attributeRuns(.typeTaskBox, in: visible) where !isCollapsed(range.location) {
            let checked = (value as? Bool) == true
            let r = checkboxRect(forCharacterAt: range.location)
            guard r.intersects(rect) else { continue }
            drawCheckbox(in: r, checked: checked)
        }

        // Folded lines' capsules and rings
        drawFoldDecorations(in: visible)
    }

    /// A quote's lines in runs that keep one direction, each with whether it runs right to left: its
    /// bar is drawn on the side its lines start, so each run has its own.
    func quoteBarParts(_ quote: NSRange) -> [(range: NSRange, rightToLeft: Bool)] {
        let ns = string as NSString
        var parts: [(range: NSRange, rightToLeft: Bool)] = []
        var location = quote.location
        while location < NSMaxRange(quote) {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            let part = NSIntersectionRange(line, quote)
            location = NSMaxRange(line)
            let rightToLeft = lineRunsRightToLeft(line.location)
            if let last = parts.last, last.rightToLeft == rightToLeft {
                parts[parts.count - 1].range = NSUnionRange(last.range, part)
            } else {
                parts.append((part, rightToLeft))
            }
        }
        return parts
    }

    /// A quote's bar beside lines whose used rectangles are `union` (container coordinates): a little in
    /// from the column's left edge, or right to left, mirrored, as far in from its right.
    func quoteBarRect(_ union: NSRect, rightToLeft: Bool) -> NSRect {
        let width: CGFloat = 3, inset: CGFloat = 1
        let column = textContainer?.size.width ?? columnWidth
        let x = rightToLeft ? textContainerOrigin.x + column - inset - width : textContainerOrigin.x + inset
        return NSRect(x: x, y: union.minY + textContainerOrigin.y + 2, width: width, height: union.height - 4)
    }

    // MARK: Images

    func resolveImageURL(_ path: String) -> URL? {
        ImageStore.resolve(path, baseURL: documentBaseURL)
    }

    func image(for path: String) -> NSImage? {
        resolveImageURL(path).flatMap { ImageCache.shared.image(at: $0) }
    }

    /// Repositions the image views after the current event (coalesced).
    /// `textChanged` rescans the document for images; layout- and scroll-driven
    /// calls pass false and only reposition the known ones.
    func scheduleImageLayout(textChanged: Bool = true) {
        imageRunsStale = imageRunsStale || textChanged
        boardRunsStale = boardRunsStale || textChanged
        guard !imageLayoutScheduled else { return }
        imageLayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.imageLayoutScheduled = false
            self?.layoutImageViews()
        }
    }

    func layoutImageViews() {
        guard let storage = textStorage, let lm = layoutManager else { return }
        layoutDiagramViews(rescan: imageRunsStale)
        if imageRunsStale {
            imageRunsStale = false
            imageRuns = attributeRuns(.typeImage, in: NSRange(location: 0, length: storage.length)).compactMap { range, value in
                (value as? ImageSpec).map { (range, $0) }
            }
            for v in imageViews { v.invalidateConfiguration() }
        }
        let runs = imageRuns
        while imageViews.count < runs.count {
            let v = ImageBlockView(frame: .zero)
            v.textView = self
            // Under the caret, like boards and diagrams: the outline's motion (above the caret) covers it
            // while its picture slides, and the caret and the fold chevron show over it.
            addSubview(v, positioned: .below, relativeTo: caretOverlay)
            imageViews.append(v)
        }
        while imageViews.count > runs.count { imageViews.removeLast().removeFromSuperview() }
        for (i, (range, spec)) in runs.enumerated() {
            let view = imageViews[i]
            if !view.isConfigured { view.configure(image: image(for: spec.path), spec: spec, range: range) }
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let size = spec.displaySize
            // From the column's edge, or nested under a list item from the item's text; on the right
            // when its page or list runs right to left (the view's own direction is the page's whole).
            let x = spec.rightToLeft
                ? textContainerOrigin.x + columnWidth - spec.inset - size.width
                : textContainerOrigin.x + frag.minX + spec.inset
            let frame = NSRect(x: x.rounded(), y: (textContainerOrigin.y + frag.minY + 8).rounded(), width: size.width, height: size.height)
            if view.frame != frame { view.frame = frame }
            let collapsed = isCollapsed(range.location)
            if view.isHidden != collapsed { view.isHidden = collapsed }
        }
        updateImageSelection()
        layoutBoardViews()
    }

    private func updateImageSelection() {
        let sel = selectedRange()
        for v in imageViews {
            v.isSelected = sel.length > 0 && NSIntersectionRange(sel, v.sourceRange).length > 0
        }
        updateBoardSelection()
    }

    func selectImage(_ view: ImageBlockView) {
        window?.makeFirstResponder(self)
        setSelectedRange(view.sourceRange)
    }

    func commitImageWidth(_ width: Int?, spec: ImageSpec, range: NSRange) {
        let ns = string as NSString
        guard NSMaxRange(range) <= ns.length else { return }
        let markdown = ImageSpec.markdown(alt: spec.alt, path: spec.path, width: width)
        replace(range, with: markdown, caret: nil, select: NSRange(location: range.location, length: (markdown as NSString).length))
    }

    func deleteImage(range: NSRange) {
        guard NSMaxRange(range) <= (string as NSString).length else { return }
        deleteLine(containing: range)
    }

    /// Inserts saved images, each on its own line, at `location`.
    func insertImages(_ saved: [ImageStore.Saved], at location: Int? = nil) {
        guard !saved.isEmpty else { return }
        let ns = string as NSString
        var range = location.map { NSRange(location: $0, length: 0) } ?? selectedRange()
        range.location = min(range.location, ns.length)
        // Where the line's indentation is hidden (a line written under a list item, a zoomed item's), the
        // images are nested with it and get the room from there to the column's edge. In a table they
        // go after it, in an item's line under the item (nested), as any block does.
        let table = blockPlaceAfterTable(for: range)
        let item = table == nil ? blockPlaceUnderItem(for: range) : nil
        var room = columnWidth
        func roomLess(indentOf line: Int) {
            guard let s = textStorage, line < s.length,
                  let style = s.attribute(.paragraphStyle, at: contentLineRange(at: line).location, effectiveRange: nil) as? NSParagraphStyle else { return }
            room -= style.headIndent
        }
        if let table, !table.indent.isEmpty { roomLess(indentOf: table.location) }
        else if let item { roomLess(indentOf: item.line.location) }   // the item's line: indented to its text
        else if table == nil, hiddenIndent(forInsertionAt: range.location) != nil { roomLess(indentOf: range.location) }
        let lines = saved.map { s in
            let width = ImageStore.defaultWidth(for: s.size, column: max(80, room))
            let alt = s.fileURL.deletingPathExtension().lastPathComponent
            return ImageSpec.markdown(alt: alt, path: s.markdownPath, width: width)
        }
        var text = lines.joined(separator: "\n")
        if table != nil, insertBlockAfterTable(text, caret: nil, for: range) { return }
        if item != nil, insertBlockUnderItem(text, caret: nil, replacing: range) { return }
        if range.location > 0, ns.character(at: range.location - 1) != 10, !startsDrawnLine(range.location) { text = "\n" + text }
        text = indentedTemplate(text, at: range.location, caret: 0).text
        let end = NSMaxRange(range)
        if end >= ns.length || ns.character(at: end) != 10 { text += "\n" }
        replace(range, with: text, caret: range.location + (text as NSString).length)
    }

    override func paste(_ sender: Any?) {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        let pb = NSPasteboard.general
        if ImageStore.hasImage(pb), let saved = imagePasteHandler?(pb), !saved.isEmpty {
            insertImages(saved)
            return
        }
        super.paste(sender)
    }

    override func cut(_ sender: Any?) {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        let sel = selectedRange()
        if tableSafeDeletion(of: sel) != nil {
            copy(sender)
            _ = deleteKeepingTables(sel)
        } else if sel.length > 0, needsVisibleDeletion(sel) {
            copy(sender)
            userEditDepth += 1
            deleteVisible(sel)
            userEditDepth -= 1
        } else {
            super.cut(sender)
        }
    }

    /// Edit ▸ Delete.
    override func delete(_ sender: Any?) {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        super.delete(sender)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, Self.markdownType] }

    /// Copies the Markdown as written (for pasting back into Type) and, as plain text, what is shown.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        pboard.declareTypes([.string, Self.markdownType], owner: nil)
        pboard.setString(visibleText(in: range), forType: .string)
        pboard.setString(portableMarkdown(for: range), forType: Self.markdownType)
        return true
    }

    /// Text from other apps is literal; text copied in Type keeps its formatting.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        let raw = pboard.string(forType: Self.markdownType)
        guard config != nil, let text = raw ?? pboard.string(forType: .string) else {
            return super.readSelection(from: pboard, type: type)
        }
        _ = deleteKeepingTables(selectedRange())
        if selectedRange().length > 0, needsVisibleDeletion(selectedRange()) { deleteVisible(selectedRange()) }
        let range = selectedRange()
        // Into code goes the text as shown (no Markdown, no escapes).
        let intoCode = isInsideCode(at: range.location)
        let source = intoCode ? (pboard.string(forType: .string) ?? text) : text
        var normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let inCell = tableCell(at: range.location) != nil
        // A table cell holds one line of text.
        if inCell { normalized = normalized.replacingOccurrences(of: "\n", with: " ") }
        if raw != nil, !intoCode, !inCell {
            // Pasted into the middle of a line, the first line can't bring its heading or list prefix.
            let line = contentLineRange(at: range.location)
            if range.location > blockPrefixEnd(of: line) || (range.location > line.location && blockPrefixEnd(of: line) == line.location) {
                let first = (normalized as NSString).lineRange(for: NSRange(location: 0, length: 0))
                let prefix = InlineFormatter.contentStart(of: (normalized as NSString).substring(with: first))
                if prefix > 0 { normalized = (normalized as NSString).substring(from: prefix) }
            }
        }
        var inserted = raw != nil && !inCell && !intoCode ? normalized
            : intoCode || inCell ? literalText(normalized, replacing: range) : literalKeepingDiagrams(normalized, replacing: range)
        if !inCell { inserted = pastedIntoZoomedItem(inserted, at: range.location) }
        replace(range, with: inserted, caret: range.location + (inserted as NSString).length)
        return true
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.png, .tiff, .fileURL]
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.png, .tiff, .fileURL]
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hiddenTextGuardDepth += 1
        defer { hiddenTextGuardDepth -= 1 }
        let pb = sender.draggingPasteboard
        if ImageStore.hasImage(pb), let saved = imagePasteHandler?(pb), !saved.isEmpty {
            let point = convert(sender.draggingLocation, from: nil)
            let index = characterIndexForInsertion(at: point)
            let ns = string as NSString
            let lineEnd = NSMaxRange(ns.lineRange(for: NSRange(location: min(index, ns.length), length: 0)))
            let at = lineEnd > 0 && lineEnd <= ns.length && ns.length > 0 && ns.character(at: lineEnd - 1) == 10 ? lineEnd - 1 : lineEnd
            insertImages(saved, at: at)
            window?.makeFirstResponder(self)
            return true
        }
        return super.performDragOperation(sender)
    }

    // MARK: Geometry

    /// Caret rectangle in this view's coordinates.
    func caretRect(at location: Int) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        let ns = string as NSString
        let len = ns.length
        var rect: NSRect
        if len == 0 || (location >= len && ns.character(at: len - 1) == 10) {
            rect = lm.extraLineFragmentRect
            rect.size.width = 1
        } else if location >= len {
            let g = lm.glyphIndexForCharacter(at: len - 1)
            rect = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
            rect.origin.x = rect.maxX
            rect.size.width = 1
        } else {
            let g = lm.glyphIndexForCharacter(at: location)
            rect = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
            rect.size.width = 1
        }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    // MARK: Caret & smooth typing

    /// Repositions the caret after the current event (coalesced): at the end of a key press, before the
    /// page is next drawn, or when the event loop comes round, whichever is first — never mid-edit, so it
    /// never shows a place the caret only passes through while an edit and its restyle are made.
    func scheduleCaretUpdate(animated: Bool) {
        caretAnimates = caretAnimates || animated
        guard !caretUpdateScheduled else { return }
        caretUpdateScheduled = true
        // Where the page was when the caret was last drawn: the glide starts there on screen.
        caretScrollAnchor = scrollOrigin
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushCaretUpdate() }
        }
    }

    /// The top-left of the visible part of the page, in this view's coordinates.
    private var scrollOrigin: NSPoint {
        guard let clip = enclosingScrollView?.contentView else { return visibleRect.origin }
        return convert(clip.bounds.origin, from: clip)
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        // The caret moves in the same frame as the text it follows.
        flushCaretUpdate()
    }

    /// Applies a scheduled caret update now (nothing when none is waiting).
    func flushCaretUpdate() {
        guard caretUpdateScheduled else { return }
        caretUpdateScheduled = false
        let animate = caretAnimates && smoothTyping
        caretAnimates = false
        if caretScrollPending {
            caretScrollPending = false
            if !scrollCaretIntoView() { super.scrollRangeToVisible(selectedRange()) }
        }
        let origin = scrollOrigin
        let anchor = caretScrollAnchor ?? origin
        caretScrollAnchor = nil
        guard caretOverlay.superview === self else { return }
        let active = isCaretActive
        guard let frame = caretFrame() else { caretOverlay.isCaretVisible = false; return }
        caretOverlay.move(to: frame, animated: animate && caretOverlay.isCaretVisible && active,
                          scrolled: NSSize(width: origin.x - anchor.x, height: origin.y - anchor.y))
        caretOverlay.isCaretVisible = active
    }

    // MARK: Keeping the caret in view

    /// As keys move the caret, the page scrolls no more than it takes to keep the caret, and the page's margin
    /// beyond it, in view: holding Return or ↓ at the bottom moves the page a line at a time under a caret that
    /// stays put. (AppKit waits until the caret's line is out of view and then centres it, or at the end of the
    /// page shows the whole bottom margin: the page leapt several lines at once and the caret bobbed up and down.)
    /// A caret far out of view is still centred. While a key's edit is being made the layout isn't final, so its
    /// scroll waits for the caret update at the end of the key.
    override func scrollRangeToVisible(_ range: NSRange) {
        guard range.length == 0, range == selectedRange(), isKeyboardEvent, config?.typewriterScrolling != true,
              enclosingScrollView != nil else { return super.scrollRangeToVisible(range) }
        if holdsHeight {
            caretScrollPending = true
            scheduleCaretUpdate(animated: false)
            return
        }
        caretScrollPending = false
        if !scrollCaretIntoView() { super.scrollRangeToVisible(range) }
    }

    /// Scrolls the least that shows the caret with the page's margin beyond it; false when the caret is too far
    /// out of view for a step. The caret comes no nearer an edge than the margin, or than it was already seen:
    /// typing along a line near the edge leaves the page alone, and moving on from there scrolls the page by
    /// just as far as the caret moved. Asking again changes nothing.
    private func scrollCaretIntoView() -> Bool {
        guard let scroll = enclosingScrollView, let caret = caretFrame() else { return false }
        let clip = scroll.contentView
        let visible = convert(clip.bounds, from: clip)
        let top = visible.minY + scroll.contentInsets.top, bottom = visible.maxY - scroll.contentInsets.bottom
        let margin = max(0, min(textContainerInset.height, (bottom - top - caret.height) / 2))
        // Where the caret was seen: its last place, moved by any scroll since (the caret is drawn on the page).
        var lowest = bottom - margin, highest = top + margin
        if !caretOverlay.target.isNull {
            let scrolled = scrollOrigin.y - (caretScrollAnchor ?? scrollOrigin).y
            lowest = min(bottom, max(lowest, caretOverlay.target.maxY + scrolled))
            highest = max(top, min(highest, caretOverlay.target.minY + scrolled))
        }
        let dy = caret.maxY > lowest ? caret.maxY - lowest : caret.minY < highest ? caret.minY - highest : 0
        guard abs(dy) > 0.25 else { return true }
        guard abs(dy) <= (bottom - top) / 2 else { return false }
        var bounds = clip.bounds
        bounds.origin.y += dy
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// The caret: as tall as the text being typed (not the line, so blank
    /// lines, headings' spacing and images don't stretch or squash it), sitting
    /// on the line's baseline.
    func caretFrame() -> NSRect? {
        guard let config, !config.hideCaret, let lm = layoutManager, let tc = textContainer else { return nil }
        let sel = selectedRange()
        guard sel.length == 0 else { return nil }
        let ns = string as NSString
        let len = ns.length
        let loc = min(sel.location, len)
        if let a = atomicLine(at: loc), loc > a.range.location || loc == NSMaxRange(a.range) {
            return loc == len && loc == NSMaxRange(a.range) ? caretBelow(a.range) : nil
        }
        if let a = atomicLine(at: loc), loc == a.range.location { return caretBeside(a.range, above: true) }
        if let wrapped = caretAtSoftWrapEnd(loc) { return wrapped }
        let font = caretFont(at: loc)
        let ascent = font.ascender, descent = -font.descender
        var count = 0
        guard let rects = lm.rectArray(forCharacterRange: NSRange(location: loc, length: 0),
                                       withinSelectedCharacterRange: NSRange(location: loc, length: 0), in: tc, rectCount: &count),
              count > 0 else { return nil }
        let native = rects[0]
        var x = native.minX
        var baseline: CGFloat
        // TextKit puts an empty line's newline at the bottom of the line, not on its baseline; the caret
        // goes where the first character typed there will sit (the font's baseline in a full line).
        let belowBaseline = lm.defaultLineHeight(for: font) - lm.defaultBaselineOffset(for: font)
        if len == 0 || (loc == len && ns.character(at: len - 1) == 10) {
            // The empty last line, without the spacing it borrows from the paragraph above it.
            let frag = lm.extraLineFragmentRect, used = lm.extraLineFragmentUsedRect
            baseline = used.height <= 0 ? native.maxY - descent : frag.minY + used.height - belowBaseline
        } else {
            let g = lm.glyphIndexForCharacter(at: loc < len ? loc : len - 1)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let used = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
            let emptyLine = loc < len && ns.character(at: loc) == 10 && (loc == 0 || ns.character(at: loc - 1) == 10)
            baseline = emptyLine ? used.maxY - belowBaseline : frag.minY + lm.location(forGlyphAt: g).y
            if used.height < ascent + descent {
                // Short lines: center the caret on the line.
                baseline = used.midY + (ascent - descent) / 2
            }
            // A line of nothing but hidden characters (an empty heading, a blank line under a list
            // item): TextKit gives them a point of width and ends the line after it. The caret goes
            // where typing starts.
            if loc < len, ns.character(at: loc) == 10, used.width <= 1, native.minX > used.minX,
               (contentLineRange(at: loc).location..<loc).allSatisfy({ isHidden($0) }) {
                x = used.minX
            }
        }
        let width: CGFloat = 2
        return NSRect(x: x - tableFill(before: loc) - width / 2 + textContainerOrigin.x, y: baseline - ascent + textContainerOrigin.y,
                      width: width, height: ascent + descent)
    }

    /// The caret after a document that ends with an image, divider or code block: at the start of
    /// the line below it, where typing there puts the text.
    private func caretBelow(_ line: NSRange) -> NSRect? { caretBeside(line, above: false) }

    /// The caret on the (not yet written) line just above or below an atomic line, where typing puts the text.
    private func caretBeside(_ line: NSRange, above: Bool) -> NSRect? {
        guard let lm = layoutManager, let config, line.length > 0 else { return nil }
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: above ? line.location : NSMaxRange(line) - 1), effectiveRange: nil)
        let font = MarkdownStyler.baseFont(choice: config.fontChoice, family: config.customFontFamily, weight: config.bodyWeight, size: config.fontSize)
        let ascent = font.ascender, descent = -font.descender
        let lineHeight = lm.defaultLineHeight(for: font) * max(1, config.lineHeight)
        let top = (above ? frag.minY - lineHeight : frag.maxY) + (lineHeight - ascent - descent) / 2
        let width: CGFloat = 2
        // At the start of the line typing there makes: the side the block keeps to (an image's or a
        // diagram's own, nested under a list item at the item's text), else the line's direction.
        let s = textStorage
        let image = s?.attribute(.typeImage, at: line.location, effectiveRange: nil) as? ImageSpec
        let diagram = s?.attribute(.typeDiagram, at: line.location, effectiveRange: nil) as? DiagramSpec
        let inset = image?.inset ?? diagram?.inset ?? 0
        let rightToLeft = image?.rightToLeft ?? diagram?.rightToLeft ?? lineRunsRightToLeft(line.location)
        let x = rightToLeft ? frag.maxX - inset - width / 2 : frag.minX + inset - width / 2
        return NSRect(x: x + textContainerOrigin.x, y: top + textContainerOrigin.y, width: width, height: ascent + descent)
    }

    /// After Cmd-Right (or a click past the end) of a soft-wrapped line the caret belongs at the end
    /// of that visual line, not the start of the next, though both are the same character index.
    private func caretAtSoftWrapEnd(_ loc: Int) -> NSRect? {
        guard selectionAffinity == .upstream, loc > 0, let lm = layoutManager, let tc = textContainer else { return nil }
        let ns = string as NSString
        guard loc <= ns.length, ns.character(at: loc - 1) != 10, loc < ns.length, ns.character(at: loc) != 10 else { return nil }
        let prev = lm.glyphIndexForCharacter(at: loc - 1)
        var prevLine = NSRange()
        let frag = lm.lineFragmentRect(forGlyphAt: prev, effectiveRange: &prevLine)
        guard lm.glyphIndexForCharacter(at: loc) >= NSMaxRange(prevLine) else { return nil }
        let used = lm.lineFragmentUsedRect(forGlyphAt: prev, effectiveRange: nil)
        let font = caretFont(at: loc)
        let ascent = font.ascender, descent = -font.descender
        let x = min(lm.boundingRect(forGlyphRange: NSRange(location: prev, length: 1), in: tc).maxX, max(used.maxX, frag.minX))
        let baseline = frag.minY + lm.location(forGlyphAt: prev).y
        let width: CGFloat = 2
        return NSRect(x: x - width / 2 + textContainerOrigin.x, y: baseline - ascent + textContainerOrigin.y, width: width, height: ascent + descent)
    }

    private func caretFont(at loc: Int) -> NSFont {
        let ns = string as NSString
        if let s = textStorage {
            if loc > 0, ns.character(at: loc - 1) != 10, let f = s.attribute(.font, at: loc - 1, effectiveRange: nil) as? NSFont { return f }
            if loc < ns.length, ns.character(at: loc) != 10, let f = s.attribute(.font, at: loc, effectiveRange: nil) as? NSFont { return f }
            // An empty line: its own newline carries the font typing there will get.
            if loc < ns.length, let f = s.attribute(.font, at: loc, effectiveRange: nil) as? NSFont { return f }
        }
        return (typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: config?.fontSize ?? 17)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard userEditKeepsCollapsedTextWhole(affectedCharRange, replacement: replacementString) else { return false }
        foldsWillChange(in: [affectedCharRange], replacements: replacementString.map { [$0] })
        let ok = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if ok { noteFindClientWillChange(); holdHeight() }
        if ok, undoManager?.isUndoing != true, undoManager?.isRedoing != true, !hasMarkedText() {
            strayBaseline = strayMarkersOfLine(at: affectedCharRange.location)
            blockBaseline = blockBaselineBefore(affectedCharRange)
            if replacementString?.isEmpty ?? true { emptySpanCheck = affectedCharRange.location }
        }
        if ok, let replacementString, !fades.isEmpty { shiftFades(for: affectedCharRange, newLength: (replacementString as NSString).length) }
        return ok
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard affectedRanges.enumerated().allSatisfy({ i, range in
            let replacement = replacementStrings.flatMap { i < $0.count ? $0[i] : nil }
            return userEditKeepsCollapsedTextWhole(range.rangeValue, replacement: replacement)
        }) else { return false }
        foldsWillChange(in: affectedRanges.map(\.rangeValue), replacements: replacementStrings)
        let ok = super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        if ok { noteFindClientWillChange(); holdHeight() }
        if ok, affectedRanges.count == 1, undoManager?.isUndoing != true, undoManager?.isRedoing != true, !hasMarkedText() {
            strayBaseline = strayMarkersOfLine(at: affectedRanges[0].rangeValue.location)
            blockBaseline = blockBaselineBefore(affectedRanges[0].rangeValue)
            if replacementStrings?.allSatisfy({ $0.isEmpty }) ?? true { emptySpanCheck = affectedRanges[0].rangeValue.location }
        }
        return ok
    }

    override func didChangeText() {
        changeDepth += 1
        defer {
            changeDepth -= 1
            if changeDepth == 0 { releaseHeight() }
        }
        super.didChangeText()
        dropBulletHover()
        finishStrikeReveals()
        let baseline = strayBaseline
        strayBaseline = nil
        let blockBefore = blockBaseline
        blockBaseline = nil
        if let at = emptySpanCheck {
            emptySpanCheck = nil
            repairSpans(near: at)
        }
        if let baseline, !healingSuspended { healLine(afterEditWithStrays: baseline) }
        if let blockBefore, programmaticDepth == 0 || userEditDepth > 0 { keepNewBlockSyntaxLiteral(wasBlock: blockBefore) }
        keepWritingInZoomedItem()

    }

    /// Keeps the page from getting shorter until the edit (and its restyle) is done. TextKit drops
    /// the layout of edited lines and sizes the page to what is still laid out before laying them
    /// out again; near the end of the document that briefly cuts the page short, which scrolls it
    /// up (the page jumps on every keystroke).
    private func holdHeight() {
        guard !holdsHeight else { return }
        holdsHeight = true
        // In case the edit never reports back.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.releaseHeight() }
        }
    }

    /// Lays out what's visible again and lets the page take its real height, shorter if it is.
    private func releaseHeight() {
        guard holdsHeight else { return }
        if let lm = layoutManager, let container = textContainer {
            let origin = textContainerOrigin
            lm.ensureLayout(forBoundingRect: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        }
        holdsHeight = false
        // TextKit asked for a shorter page while held: size it again now the visible lines are laid out.
        if let height = heldHeightRequest, height < frame.height { sizeToFit() }
        heldHeightRequest = nil
    }

    /// Keeps in-flight fades on their characters as text before them changes.
    private func shiftFades(for edited: NSRange, newLength: Int) {
        let delta = newLength - edited.length
        let length = (string as NSString).length
        fades = fades.compactMap { fade in
            if NSMaxRange(fade.range) <= edited.location { return fade }
            if fade.range.location >= NSMaxRange(edited) {
                return (NSRange(location: fade.range.location + delta, length: fade.range.length), fade.start)
            }
            let r = NSIntersectionRange(fade.range, NSRange(location: 0, length: length))
            if r.length > 0 { layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r) }
            return nil
        }
    }

    /// Fades the character just typed in, like Word's animated typing.
    private func fadeInCharacterBeforeCaret() {
        guard smoothTyping else { return }
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.length == 0, sel.location > 0, sel.location <= ns.length else { return }
        let r = ns.rangeOfComposedCharacterSequence(at: sel.location - 1)
        guard !isHidden(r.location), let u = UnicodeScalar(ns.character(at: r.location)),
              !CharacterSet.whitespacesAndNewlines.contains(u) else { return }
        fades.append((r, CACurrentMediaTime()))
        applyFades()
        if fadeLink == nil {
            let link = displayLink(target: self, selector: #selector(fadeTick(_:)))
            link.add(to: .main, forMode: .common)
            fadeLink = link
        }
    }

    @objc private func fadeTick(_ link: CADisplayLink) {
        applyFades()
        if fades.isEmpty {
            link.invalidate()
            fadeLink = nil
        }
    }

    /// Paints each fading character at its current opacity (as a temporary
    /// attribute, so the document's own colors are untouched).
    func applyFades() {
        guard !fades.isEmpty, let lm = layoutManager, let s = textStorage else { return }
        let now = CACurrentMediaTime()
        let all = NSRange(location: 0, length: s.length)
        var remaining: [(range: NSRange, start: CFTimeInterval)] = []
        for fade in fades {
            let r = NSIntersectionRange(fade.range, all)
            guard r.length > 0 else { continue }
            let t = min(1, max(0, (now - fade.start) / Self.fadeDuration))
            if t >= 1 {
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
                if let config, config.focusMode, let focused = focusedParagraph, NSIntersectionRange(focused, r).length == 0 {
                    lm.addTemporaryAttribute(.foregroundColor, value: config.theme.palette.ink.dynamicAlpha(max(0.05, config.focusOpacity)), forCharacterRange: r)
                }
                continue
            }
            let eased = CGFloat(1 - pow(1 - t, 2.4))
            s.enumerateAttribute(.foregroundColor, in: r) { value, run, _ in
                let base = (value as? NSColor) ?? palette.ink
                lm.addTemporaryAttribute(.foregroundColor, value: base.dynamicAlphaScaled(0.1 + 0.9 * eased), forCharacterRange: run)
            }
            remaining.append(fade)
        }
        fades = remaining
    }

    /// Drops in-flight effects (used when the whole text is replaced).
    func resetTypingEffects() {
        if !fades.isEmpty, let lm = layoutManager {
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: (string as NSString).length))
        }
        fades = []
        pendingFormats = [:]
        rejoin = nil
    }

    /// An image of the glyphs in `range`, for fading out after they're
    /// deleted. Only when nothing visible follows on the line (text closing up
    /// over a ghost would look muddled).
    func captureGhost(of range: NSRange) -> (image: CGImage, frame: NSRect)? {
        guard smoothTyping, isKeyboardEvent, let lm = layoutManager, let tc = textContainer else { return nil }
        let ns = string as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, !isHidden(range.location),
              !ns.substring(with: range).contains("\n") else { return nil }
        let lineEnd = NSMaxRange(contentLineRange(at: range.location))
        var i = NSMaxRange(range)
        while i < lineEnd { if !isHidden(i) { return nil }; i += 1 }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            .insetBy(dx: -2, dy: -1).integral
        guard rect.width > 0, rect.height > 0, rect.width < 600 else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: rect.height * scale)
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            lm.drawGlyphs(forGlyphRange: glyphs, at: NSPoint(x: textContainerOrigin.x - rect.minX, y: textContainerOrigin.y - rect.minY))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return (image, rect)
    }

    // MARK: Typewriter & focus

    func centerCaretIfNeeded(animated: Bool = true) {
        guard config?.typewriterScrolling == true, let clip = enclosingScrollView?.contentView else { return }
        let caret = caretRect(at: selectedRange().location)
        var origin = clip.bounds.origin
        origin.y = max(0, caret.midY - clip.bounds.height / 2)
        guard abs(origin.y - clip.bounds.origin.y) > 1 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(origin)
            }
        } else {
            clip.setBoundsOrigin(origin)
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Dims everything except the paragraph containing the caret.
    func refreshFocusDimming(force: Bool = false) {
        guard let lm = layoutManager else { return }
        let ns = string as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let config, config.focusMode, ns.length > 0 else {
            if focusedParagraph != nil || force {
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
                focusedParagraph = nil
                applyFades()
            }
            return
        }
        var current = ns.paragraphRange(for: NSRange(location: min(selectedRange().location, ns.length), length: selectedRange().length))
        // A table is one block: its other rows stay readable while a cell is edited.
        if let table = tableContext(at: min(selectedRange().location, ns.length)) { current = NSUnionRange(current, ns.paragraphRange(for: table.block)) }
        guard force || current != focusedParagraph else { return }
        focusedParagraph = current
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        let dim = config.theme.palette.ink.dynamicAlpha(max(0.05, config.focusOpacity))
        if current.location > 0 {
            lm.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: NSRange(location: 0, length: current.location))
        }
        if NSMaxRange(current) < ns.length {
            lm.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: NSRange(location: NSMaxRange(current), length: ns.length - NSMaxRange(current)))
        }
        applyFades()
    }
}
