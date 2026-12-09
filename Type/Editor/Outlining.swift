import AppKit

/// A page's folds and zoom, kept per page while Type runs (never written to the file).
struct OutlineViewState: Equatable {
    /// Where each folded heading or list item starts.
    var folds: [Int] = []
    /// The lines each fold hides (a fold keeps to the lines it hid, see `Outlining.hidden`).
    var hidden: [Int: NSRange] = [:]
    /// The section or list item zoomed into.
    var zoom: NSRange?
    /// Where the page was scrolled before zooming in.
    var zoomScrollY: CGFloat?
}

/// The text view's outlining state (see TypeTextView+Outline): what is folded, what is zoomed into,
/// and the views that show it.
@MainActor
final class Outlining {
    /// Where each folded heading or list item starts. The lines they hide are worked out again from
    /// the text (BlockMap) after every edit.
    var folds: Set<Int> = []
    /// What each fold hides. A fold keeps to the lines it hid: lines written below it later (which
    /// the section or item takes in) stay in sight, and an edit that reaches into one drops it.
    var hidden: [Int: NSRange] = [:]
    /// The section or list item zoomed into: its heading or item line through its last line. It
    /// follows edits inside it.
    var zoom: NSRange?
    var zoomScrollY: CGFloat?
    /// Moves and undo apply their own mapping of the folds; edits made meanwhile leave them alone.
    var suspended = 0
    var refreshScheduled = false
    /// The edit being made and the text it takes away, so the folds can follow it (see `TypeTextView.foldsWillChange`).
    var pendingEdit: (range: NSRange, removed: NSString)?
    /// Set while lists are renumbered around a fold's move: a number changed in a hidden line keeps the fold.
    var keepsHiddenLineEdits = 0
    var observer: NSObjectProtocol?
    /// Counts edits, so the block map is worked out once per version of the text.
    var version = 0
    var cachedMap: (version: Int, map: BlockMap)?
    /// The page's name, so the breadcrumbs needn't repeat a title heading that says the same.
    var pageTitle: (() -> String?)?
    /// The list item zoom the text was last styled for (see TypeTextView+ListZoom): where its
    /// line starts and how far its lines are indented, and its lines then, kept through edits.
    var styledZoom: (anchor: Int, columns: Int, range: NSRange)?
    /// The list items whose threads a drawn stretch of a long page may show, for a version of the text
    /// (see `threadItems(around:)`).
    var threadCache: (version: Int, window: NSRange, items: [BlockMap.Item])?
    /// The list item zoom worked out for a version of the text, so each restyle needn't again.
    var listZoomCache: (version: Int, zoom: NSRange, value: MarkdownStyler.ListZoom?)?
    /// Restyles a range of the page (nil: all of it), so a list item zoomed into is drawn as the title.
    var restyle: ((NSRange?) -> Void)?
    /// What was edited while zoomed since the zoomed item's lines were last kept inside it.
    var zoomEdit: NSRange?
    var keepingZoomWhole = false
    /// Called when the zoom changes (the editor's breadcrumbs, outline and counts follow it).
    var onZoomChange: (() -> Void)?
    /// Called when lines fold or unfold (the scroll rail's heading marks move).
    var onLayoutChange: (() -> Void)?
    /// Called after the outline's own edits (a move, Tab on folded items, their undo) with where each line
    /// went: the outline card, the rail and the current heading follow the headings at once, rather than
    /// show them where they were until the page is read again.
    var onOutlineEdit: ((EditLineMap) -> Void)?

    /// The chevron beside a hovered heading or list item.
    let chevron = FoldChevronView()
    /// The heading or list item the chevron is for.
    var hoverAnchor: Int?
    var hoverTracking: NSTrackingArea?
    var hoverOwner: FoldHoverOwner?
    /// The halo around the bullet under the pointer, and the item it belongs to.
    let bulletHalo = BulletHaloView()
    var bulletHoverAnchor: Int?

    /// The snapshot animation running over the text, if any.
    var motion: OutlineMotionView?
    /// A move's slides while they run (see TypeTextView+MoveMotion), so the next press carries on from them.
    var moveMotion: MoveMotion? {
        didSet { if oldValue !== moveMotion { oldValue?.stopObserving() } }
    }

    var state: OutlineViewState {
        OutlineViewState(folds: folds.sorted(), hidden: hidden, zoom: zoom, zoomScrollY: zoomScrollY)
    }
}
