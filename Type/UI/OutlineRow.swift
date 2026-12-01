import SwiftUI

/// One heading in the outline card. Click to go to it; on hover a small zoom button shows the
/// section alone; its context menu folds, unfolds and zooms.
struct OutlineRow: View {
    @ObservedObject var controller: EditorController
    let item: OutlineItem
    let current: Bool
    @EnvironmentObject private var settings: AppSettings
    @State private var hovering = false

    var body: some View {
        // Plain buttons, so clicking the heading that is already highlighted still scrolls to it.
        Button { controller.reveal(item) } label: {
            Text(item.title)
                .font(item.level == 1 ? .callout.weight(.semibold) : .callout)
                .foregroundStyle(item.level <= 2 ? .primary : .secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.leading, CGFloat(item.level - 1) * 12)
                .padding(.leading, 10)
                .padding(.trailing, 30)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if current { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(settings.theme.tint.opacity(0.13)) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
        .overlay(alignment: .trailing) {
            if hovering && !isZoomedHere {
                Button { controller.zoom(into: item.location) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.circle)
                }
                .buttonStyle(SidebarRowButtonStyle(tint: settings.theme.tint))
                .padding(.trailing, 4)
                .help("Zoom into this section (⌥⌘↩)")
                .accessibilityLabel("Zoom into \(item.title)")
                .transition(.opacity)
            }
        }
        .onHover { h in withAnimation(Motion.animation(.easeOut(duration: 0.12))) { hovering = h } }
        .contextMenu {
            if controller.isFolded(item) {
                Button("Unfold") { controller.unfold(item) }
            } else {
                Button("Fold") { controller.fold(item) }.disabled(!controller.canFold(item))
            }
            Button(isZoomedHere ? "Show Whole Page" : "Zoom Into Section") {
                if isZoomedHere { controller.zoom(to: nil) } else { controller.zoom(into: item.location) }
            }
        }
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private var isZoomedHere: Bool { controller.zoomTrail.last?.id == item.id }
}
