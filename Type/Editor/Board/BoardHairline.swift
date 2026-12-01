import SwiftUI

/// The hairline scroll bar laid along the bottom of a board that scrolls sideways: the same
/// 3-point bar as the page's rail, showing while the board moves or the pointer is near.
struct BoardHairline: View {
    let metrics: RailMetrics
    var active: Bool
    var ink: Color
    /// Scrolls so `offset` is at the left edge.
    let onScroll: (_ offset: CGFloat, _ animated: Bool) -> Void

    @State private var hovering = false
    @State private var grab: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let track = geo.size.width
            let knob = metrics.knob(track: track, minLength: HairlineRail.minKnob)
            let engaged = hovering || grab != nil
            let shown = metrics.scrollable && (active || engaged)
            ZStack(alignment: .bottomLeading) {
                Color.clear.contentShape(.rect)
                Capsule()
                    .fill(ink.opacity(grab != nil ? 0.62 : engaged ? 0.5 : 0.36))
                    .frame(width: knob.length, height: engaged ? HairlineRail.wide : HairlineRail.thin)
                    .offset(x: knob.y, y: -HairlineRail.edge)
                    .opacity(shown ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: engaged)
            .animation(.easeInOut(duration: shown ? 0.12 : 0.5), value: shown)
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if grab == nil {
                            let x = value.startLocation.x
                            if x >= knob.y - 4 && x <= knob.y + knob.length + 4 {
                                grab = x - knob.y
                            } else {
                                onScroll(metrics.offset(centering: x / max(track, 1)), true)
                                grab = knob.length / 2
                                return
                            }
                        }
                        if let grab {
                            onScroll(metrics.offset(forKnobY: value.location.x - grab, track: track, minLength: HairlineRail.minKnob), false)
                        }
                    }
                    .onEnded { _ in grab = nil }
            )
        }
        .frame(height: 12)
        .allowsHitTesting(metrics.scrollable)
        .accessibilityHidden(true)
    }
}
