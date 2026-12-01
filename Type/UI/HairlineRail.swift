import SwiftUI

/// A minimal scroll bar: a 3-point rounded bar with no track, in the theme's soft ink. It shows while
/// the content moves and fades a moment after, and widens when the pointer comes near so it is easy
/// to grab. Search matches show along it as small accent marks while a search is on.
struct HairlineRail: View {
    let metrics: RailMetrics
    var matches: [RailMark] = []
    /// The content is moving (or just did).
    var active: Bool
    var ink: Color
    var accent: Color
    /// Width of the strip along the edge that reacts to the pointer.
    var hitWidth: CGFloat = 12
    /// Scrolls so `offset` (see `RailMetrics`) is at the top.
    let onScroll: (_ offset: CGFloat, _ animated: Bool) -> Void

    @State private var hovering = false
    /// Where the knob was grabbed, while it's dragged.
    @State private var grab: CGFloat?

    static let thin: CGFloat = 3
    static let wide: CGFloat = 7
    static let edge: CGFloat = 3
    static let minKnob: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let track = geo.size.height
            let knob = metrics.knob(track: track, minLength: Self.minKnob)
            let engaged = hovering || grab != nil
            let shown = metrics.scrollable && (active || engaged)
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(.rect)

                Capsule()
                    .fill(ink.opacity(grab != nil ? 0.62 : engaged ? 0.5 : 0.36))
                    .frame(width: engaged ? Self.wide : Self.thin, height: knob.length)
                    .offset(x: -Self.edge, y: knob.y)
                    .opacity(shown ? 1 : 0)

                if metrics.scrollable {
                    ForEach(matches) { mark in
                        Capsule()
                            .fill(accent.opacity(0.85))
                            .frame(width: 7, height: 2)
                            .offset(x: -Self.edge, y: metrics.trackY(forContentY: mark.y, track: track) - 1)
                    }
                }
            }
            .animation(.easeOut(duration: 0.15), value: engaged)
            .animation(.easeInOut(duration: shown ? 0.12 : 0.5), value: shown)
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if grab == nil {
                            let y = value.startLocation.y
                            if y >= knob.y - 4 && y <= knob.y + knob.length + 4 {
                                grab = y - knob.y
                            } else {
                                // A click on the track brings that part of the page to the middle, then drags from there.
                                onScroll(metrics.offset(centering: y / max(track, 1)), true)
                                grab = knob.length / 2
                                return
                            }
                        }
                        if let grab {
                            onScroll(metrics.offset(forKnobY: value.location.y - grab, track: track, minLength: Self.minKnob), false)
                        }
                    }
                    .onEnded { _ in grab = nil }
            )
            .pointerStyle(.default)
        }
        .frame(width: hitWidth)
        .accessibilityElement()
        .accessibilityLabel("Scroll position")
        .accessibilityValue("\(Int((metrics.progress * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            let page = metrics.visible * 0.9
            switch direction {
            case .increment: onScroll(metrics.offset + page, true)
            case .decrement: onScroll(metrics.offset - page, true)
            @unknown default: break
            }
        }
        .accessibilityHidden(!metrics.scrollable)
    }
}

// MARK: - Page editor

/// The rail along the page, fed by the editor's scroll view.
struct EditorRailView: View {
    @ObservedObject var rail: EditorScrollRail
    let ink: Color
    let accent: Color

    var body: some View {
        HairlineRail(metrics: rail.metrics, matches: rail.matches, active: rail.scrolling, ink: ink, accent: accent, hitWidth: 12,
                     onScroll: { offset, animated in rail.scroll(to: offset, animated: animated) })
    }
}

// MARK: - SwiftUI scroll views

/// Replaces a SwiftUI scroll view's indicator with the hairline rail.
struct HairlineScroll: ViewModifier {
    var ink: Color
    var hitWidth: CGFloat = 10

    @State private var metrics = RailMetrics.zero
    @State private var insetTop: CGFloat = 0
    @State private var position = ScrollPosition()
    @State private var active = false
    @State private var fade: Task<Void, Never>?

    private struct Geometry: Equatable {
        var metrics: RailMetrics
        var top: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Geometry.self) { g in
                Geometry(metrics: RailMetrics(content: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom,
                                              visible: g.containerSize.height,
                                              offset: g.contentOffset.y + g.contentInsets.top),
                         top: g.contentInsets.top)
            } action: { _, new in
                metrics = new.metrics
                insetTop = new.top
            }
            .onScrollPhaseChange { _, phase in
                fade?.cancel()
                if phase.isScrolling {
                    active = true
                } else {
                    fade = Task {
                        try? await Task.sleep(for: .milliseconds(800))
                        guard !Task.isCancelled else { return }
                        active = false
                    }
                }
            }
            .overlay(alignment: .trailing) {
                HairlineRail(metrics: metrics, active: active, ink: ink, accent: ink, hitWidth: hitWidth) { offset, animated in
                    let y = offset - insetTop
                    if animated {
                        withAnimation(.smooth(duration: 0.28)) { position.scrollTo(y: y) }
                    } else {
                        position.scrollTo(y: y)
                    }
                }
                .padding(.vertical, 4)
            }
    }
}

extension View {
    /// The hairline scroll bar in place of the system one (apply to a ScrollView).
    func hairlineScroll(ink: Color, hitWidth: CGFloat = 10) -> some View {
        modifier(HairlineScroll(ink: ink, hitWidth: hitWidth))
    }
}
