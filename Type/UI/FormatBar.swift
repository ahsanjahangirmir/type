import SwiftUI

/// Formatting for the selected text, in a glass bar that floats above it: text style,
/// inline formats (lit when the whole selection has them), link, and the block styles.
struct FormatBar: View {
    @ObservedObject var controller: EditorController
    let state: FormatBarState
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 1) {
            styleMenu
            separator
            button("bold", "Bold (⌘B)", format: .bold) { controller.bold() }
            button("italic", "Italic (⌘I)", format: .italic) { controller.italic() }
            button("strikethrough", "Strikethrough (⇧⌘X)", format: .strike) { controller.strikethrough() }
            button("highlighter", "Highlight (⇧⌘H)", format: .highlight) { controller.highlight() }
            button("link", "Link (⌘K)") { controller.link() }
            separator
            button("list.bullet", "Bulleted List (⇧⌘8)") { controller.bulletList() }
            button("list.number", "Numbered List (⇧⌘7)") { controller.numberedList() }
            button("checklist", "Checklist (⇧⌘9)") { controller.taskList() }
            button("text.quote", "Quote (⇧⌘')") { controller.quote() }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .glassEffect(settings.theme.palette.chromeGlass.interactive(), in: .capsule)
        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Format")
    }

    private var styleMenu: some View {
        Menu {
            Picker("Text Style", selection: Binding(get: { state.heading }, set: { level in
                controller.formatBarAction { controller.heading(level) }
            })) {
                Text("Text").tag(0)
                Text("Heading 1").tag(1)
                Text("Heading 2").tag(2)
                Text("Heading 3").tag(3)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 3) {
                Text(state.heading > 0 ? "H\(state.heading)" : "Aa")
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .frame(height: 28)
            .padding(.horizontal, 7)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(FormatBarButtonStyle(tint: settings.theme.tint))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Text Style")
        .accessibilityLabel("Text style: \(state.heading > 0 ? "Heading \(state.heading)" : "Text")")
    }

    private var separator: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 4)
    }

    private func button(_ symbol: String, _ help: String, format: InlineFormat? = nil, action: @escaping () -> Void) -> some View {
        let on = format.map { state.active.contains($0) } ?? false
        let accent = Color(nsColor: settings.theme.palette.accent)
        return Button { controller.formatBarAction(action) } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.primary))
                .frame(width: 30, height: 28)
                .background {
                    if on { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(settings.theme.tint.opacity(0.16)) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(FormatBarButtonStyle(tint: settings.theme.tint))
        .help(help)
        .accessibilityLabel(String(help.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A soft hover fill and a slight press for the format bar's buttons.
private struct FormatBarButtonStyle: ButtonStyle {
    let tint: Color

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
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0))
                }
                .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.94 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
                .pointerStyle(isEnabled ? .link : nil)
        }
    }
}
