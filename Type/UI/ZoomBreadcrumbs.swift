import SwiftUI

/// While zoomed into a section or list item: a glass capsule over the text column reading `Page › Parent › Section`.
/// Clicking a crumb zooms out to it; the page's name shows the whole page again.
struct ZoomBreadcrumbs: View {
    @ObservedObject var controller: EditorController
    /// The widest the capsule may get (the text column).
    var maxWidth: CGFloat
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let trail = controller.zoomTrail
        HStack(spacing: 2) {
            crumb(controller.title, symbol: "doc.text", target: nil, current: false)
                .layoutPriority(2)
            ForEach(Array(trail.enumerated()), id: \.element.id) { i, item in
                separator
                let last = i == trail.count - 1
                crumb(item.title.isEmpty ? "Untitled" : item.title, symbol: nil, target: item, current: last)
                    // The section zoomed into keeps its name longest; the ones between give way first.
                    .layoutPriority(last ? 3 : 1)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .glassEffect(settings.theme.palette.chromeGlass, in: .capsule)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoomed in")
    }

    private var separator: some View {
        Image(systemName: "chevron.compact.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func crumb(_ title: String, symbol: String?, target: OutlineItem?, current: Bool) -> some View {
        Button {
            controller.zoom(to: target)
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .medium)) }
                Text(title).lineLimit(1).truncationMode(.tail)
            }
            .font(.callout.weight(current ? .semibold : .regular))
            .foregroundStyle(current ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contentShape(.capsule)
        }
        .buttonStyle(CrumbButtonStyle(tint: settings.theme.tint))
        .disabled(current)
        .help(current ? title : target == nil ? "Show the whole page (Esc steps out)" : "Zoom out to \(title)")
    }
}

/// A crumb: a quiet capsule fill on hover and press.
private struct CrumbButtonStyle: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, tint: tint)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .background {
                    Capsule().fill(tint.opacity(configuration.isPressed ? 0.14 : hovering && isEnabled ? 0.08 : 0))
                }
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
                .pointerStyle(isEnabled ? .link : nil)
        }
    }
}
