import SwiftUI
import AppKit

/// Type's standalone button: a quiet fill tinted to the current theme (no system
/// blue, no glass bezel), a little stronger on hover and a slight press.
/// `prominent` is for the one main action on a screen, like New Page in an empty notebook.
struct SoftButtonStyle: ButtonStyle {
    var tint: Color
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, tint: tint, prominent: prominent)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let prominent: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize

        private var small: Bool { controlSize == .small || controlSize == .mini }

        var body: some View {
            let base = prominent ? 0.12 : 0.08
            let fill = configuration.isPressed ? base + 0.1 : hovering && isEnabled ? base + 0.05 : base
            let shape = RoundedRectangle(cornerRadius: small ? 6 : 9, style: .continuous)
            configuration.label
                .font(prominent ? .body.weight(.medium) : nil)
                .padding(.horizontal, small ? 8 : prominent ? 16 : 12)
                .padding(.vertical, small ? 3 : prominent ? 7 : 5)
                .background { shape.fill(tint.opacity(fill)) }
                .overlay { shape.strokeBorder(tint.opacity(prominent ? 0.14 : 0.08), lineWidth: 1) }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
                .pointerStyle(isEnabled ? .link : nil)
        }
    }
}

/// A native pop-up menu shown at the pointer, for buttons that need a menu but
/// should keep Type's own look (a SwiftUI `Menu` draws its own bezel on hover).
@MainActor
enum PopUpMenu {
    struct Choice {
        let title: String
        let isOn: Bool
        let action: () -> Void
    }

    static func show(title: String? = nil, _ choices: [Choice]) {
        let menu = NSMenu()
        if let title { menu.addItem(.sectionHeader(title: title)) }
        for choice in choices {
            let item = ActionMenuItem(title: choice.title, action: choice.action)
            item.state = choice.isOn ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private final class ActionMenuItem: NSMenuItem {
        private let handler: () -> Void

        init(title: String, action: @escaping () -> Void) {
            handler = action
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError("not used") }

        @objc private func run() { handler() }
    }
}

/// A calm placeholder for an empty area: a small icon, a quiet title, a short
/// hint and an optional action. Lighter than `ContentUnavailableView`.
struct QuietEmptyState<Actions: View>: View {
    let systemImage: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 14)
            Text(title)
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            Text(message)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            actions
                .padding(.top, 18)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension QuietEmptyState where Actions == EmptyView {
    init(systemImage: String, title: String, message: String) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}
