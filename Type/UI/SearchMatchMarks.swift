import SwiftUI

/// While a search is on, where its matches fall down the page: small accent ticks along the
/// right edge. There is no scroll bar in Type (the heading rail shows where you are in a page),
/// so nothing here takes the pointer.
struct SearchMatchMarks: View {
    @ObservedObject var rail: EditorScrollRail
    let accent: Color

    static let edge: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let track = geo.size.height
            ZStack(alignment: .topTrailing) {
                Color.clear
                if rail.metrics.scrollable {
                    ForEach(rail.matches) { mark in
                        Capsule()
                            .fill(accent.opacity(0.85))
                            .frame(width: 7, height: 2)
                            .offset(x: -Self.edge, y: rail.metrics.trackY(forContentY: mark.y, track: track) - 1)
                    }
                }
            }
        }
        .frame(width: 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
