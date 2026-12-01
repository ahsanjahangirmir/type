import SwiftUI

/// The page's headings as a column of short dashes at the right edge, one per heading; the sections
/// on screen are darker. Hovering magnifies the dashes around the pointer, like the Dock, and names
/// the heading under it in a label beside the column. Click a dash to go to its heading, or press and
/// drag along the column to run through the page.
struct HeadingRail: View {
    @ObservedObject var rail: EditorScrollRail
    var ink: Color
    /// Height the column may take.
    var availableHeight: CGFloat
    /// How far below the scroll view's top the page shows (under the toolbar).
    var topInset: CGFloat = 52
    /// Go to a heading (a click, or letting go after dragging).
    let onSelect: (RailMark) -> Void
    /// While dragging: bring a heading into view without moving the caret.
    let onScrub: (RailMark) -> Void
    /// ⌥-click: zoom into the heading's section.
    var onZoom: ((RailMark) -> Void)? = nil

    @State private var hoverY: CGFloat?
    @State private var press: Press?

    private struct Press: Equatable {
        var index: Int
        var dragged = false
    }

    static let labelWidth: CGFloat = 280
    static let restWidth: CGFloat = 9
    static let maxWidth: CGFloat = 30
    static let thickness: CGFloat = 2.5
    static let padding: CGFloat = 10
    /// How many dashes either side of the pointer grow with it.
    static let reach: CGFloat = 3.5

    var body: some View {
        let (marks, pitch) = Self.layout(rail.headings, height: availableHeight - 2 * Self.padding)
        if marks.count >= 2 {
            let inView = Self.sectionsInView(marks, metrics: rail.metrics, topInset: topInset)
            let focus = hoverY ?? press.map { Self.padding + pitch * (CGFloat($0.index) + 0.5) }
            let pointed = focus.map { Self.index(at: $0, count: marks.count, pitch: pitch) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(marks.enumerated()), id: \.element.id) { i, mark in
                    Capsule()
                        .fill(ink.opacity(i == pointed ? 0.92 : inView.contains(i) ? 0.55 : focus == nil ? 0.18 : 0.24))
                        .frame(width: Self.width(row: i, focus: focus, pitch: pitch), height: Self.thickness)
                        .frame(width: Self.maxWidth, height: pitch, alignment: .leading)
                }
            }
            .padding(.vertical, Self.padding)
            .contentShape(.rect)
            .overlay(alignment: .topLeading) {
                if let pointed, pointed < marks.count {
                    label(marks[pointed], y: Self.padding + pitch * (CGFloat(pointed) + 0.5))
                }
            }
            .animation(Motion.animation(.spring(response: 0.24, dampingFraction: 0.84)), value: focus)
            .animation(Motion.animation(.easeOut(duration: 0.25)), value: inView)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverY = point.y
                case .ended: hoverY = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let i = Self.index(at: value.location.y, count: marks.count, pitch: pitch)
                        hoverY = value.location.y
                        guard var p = press else { press = Press(index: i); return }
                        let moved = p.dragged || abs(value.translation.height) > 3
                        if moved && (i != p.index || !p.dragged) { onScrub(marks[i]) }
                        p.dragged = moved
                        p.index = i
                        if p != press { press = p }
                    }
                    .onEnded { value in
                        let i = Self.index(at: value.location.y, count: marks.count, pitch: pitch)
                        let dragged = press?.dragged == true
                        press = nil
                        if !dragged, NSEvent.modifierFlags.contains(.option), let onZoom { onZoom(marks[i]) } else { onSelect(marks[i]) }
                    }
            )
            .pointerStyle(.default)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Headings")
            .accessibilityValue(inView.min().map { marks[$0].title } ?? "")
            .accessibilityHint("Swipe up or down to go to the next or previous heading.")
            .accessibilityAdjustableAction { direction in
                let current = inView.min() ?? 0
                switch direction {
                case .increment: onSelect(marks[min(current + 1, marks.count - 1)])
                case .decrement: onSelect(marks[max(current - 1, 0)])
                @unknown default: break
                }
            }
            #if DEBUG
            .onAppear {
                if let i = UserDefaults.standard.string(forKey: "TypeRailHover").flatMap(Int.init), i < marks.count {
                    hoverY = Self.padding + pitch * (CGFloat(i) + 0.5)
                }
            }
            #endif
        }
    }

    /// The heading's name, to the left of the column, level with its dash. Its right edge is pinned
    /// beside the column and it grows leftward, so it never runs off the window.
    private func label(_ mark: RailMark, y: CGFloat) -> some View {
        Text(mark.title.isEmpty ? "Untitled" : mark.title)
            .font(mark.level == 1 ? .callout.weight(.semibold) : .callout)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
            .frame(width: Self.labelWidth, height: 30, alignment: .trailing)
            .offset(x: -(Self.labelWidth + 8), y: y - 15)
            .allowsHitTesting(false)
            .transition(.opacity)
            .animation(nil, value: y)
    }

    // MARK: Layout

    /// The headings that fit, and the distance between their dashes. With too many for the room,
    /// the deepest levels are dropped first.
    static func layout(_ headings: [RailMark], height: CGFloat) -> ([RailMark], CGFloat) {
        guard headings.count >= 2, height > 0 else { return (headings, 10) }
        var marks = headings
        let minPitch: CGFloat = 5
        for level in [3, 2, 1] where CGFloat(marks.count) * minPitch > height {
            let fewer = headings.filter { $0.level <= level }
            if fewer.count >= 2 { marks = fewer }
        }
        if CGFloat(marks.count) * minPitch > height {
            // Still too many: an even sample.
            let keep = max(2, Int(height / minPitch))
            marks = (0..<keep).map { marks[$0 * (marks.count - 1) / (keep - 1)] }
        }
        return (marks, min(11, max(minPitch, (height / CGFloat(marks.count)).rounded(.down))))
    }

    /// The dash under `y` (column coordinates), clamped to the column.
    static func index(at y: CGFloat, count: Int, pitch: CGFloat) -> Int {
        min(max(Int(((y - padding) / pitch).rounded(.down)), 0), max(0, count - 1))
    }

    /// Dashes swell near the pointer and taper off over `reach` rows either side.
    static func width(row: Int, focus: CGFloat?, pitch: CGFloat) -> CGFloat {
        guard let focus else { return restWidth }
        let distance = abs(focus - (padding + pitch * (CGFloat(row) + 0.5))) / pitch
        let swell = max(0, 1 - distance / reach)
        return restWidth + (maxWidth - restWidth) * swell * swell * (3 - 2 * swell)
    }

    /// The marks whose sections (from the heading to the next) are at least partly on screen.
    static func sectionsInView(_ marks: [RailMark], metrics: RailMetrics, topInset: CGFloat) -> Set<Int> {
        guard metrics.visible > 0 else { return [] }
        let top = metrics.offset + topInset, bottom = metrics.offset + metrics.visible
        var result = Set<Int>()
        for (i, mark) in marks.enumerated() {
            let end = i + 1 < marks.count ? marks[i + 1].y : metrics.content
            if mark.y < bottom && end > top { result.insert(i) }
        }
        return result
    }
}
