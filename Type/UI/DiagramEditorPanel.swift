import SwiftUI
import AppKit

/// The diagram editor: a glass panel over the page with the Mermaid code on the left and a live
/// preview on the right, drawn exactly as the page will draw it. The preview follows the code
/// (a moment after typing stops) and crossfades between drawings; while the code can't be read,
/// the last good drawing stays and one calm line under the code says why.
struct DiagramEditorPanel: View {
    @ObservedObject var controller: EditorController
    let state: DiagramEditorState
    let style: DiagramStyle
    @EnvironmentObject private var settings: AppSettings
    @State private var code: String
    @StateObject private var preview = DiagramPreview()

    init(controller: EditorController, state: DiagramEditorState, style: DiagramStyle) {
        self.controller = controller
        self.state = state
        self.style = style
        _code = State(initialValue: state.draft ?? state.code)
    }

    private var palette: ThemePalette { settings.theme.palette }
    private var isEmpty: Bool { code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(alignment: .top, spacing: 14) {
                codeColumn
                    .frame(minWidth: 300, idealWidth: 390, maxWidth: 390)
                previewColumn
                    .frame(minWidth: 240, maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            footer
        }
        .glassEffect(palette.chromeGlass, in: .rect(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 30, y: 12)
        .onAppear { preview.update(code: code, style: style, immediate: true) }
        .onChange(of: code) { _, new in
            controller.diagramDraft = new
            preview.update(code: new, style: style, immediate: false)
        }
        .onChange(of: style) { _, new in preview.update(code: code, style: new, immediate: true) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.isNew ? "New Diagram" : "Edit Diagram")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: palette.accent))
            Text(state.isNew ? "New Diagram" : "Edit Diagram")
                .font(.system(size: 13, weight: .semibold))
            Text("Mermaid")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var codeColumn: some View {
        DiagramCodeView(code: $code, errorLine: isEmpty ? nil : preview.error?.line, ink: palette.ink, muted: palette.muted, accent: palette.accent,
                        onCancel: { controller.cancelDiagram() }, onDone: done)
            .background(Color(nsColor: palette.code), in: .rect(cornerRadius: 14, style: .continuous))
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: palette.rule).opacity(0.7), lineWidth: 1) }
    }

    @ViewBuilder
    private var errorLine: some View {
        if let error = preview.error, !isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(Color(nsColor: palette.accent))
                Text(error.summary)
                    .foregroundStyle(Color(nsColor: palette.muted))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.system(size: 11.5))
            .padding(.leading, 4)
            .transition(.opacity)
            .help(error.message)
        }
    }

    private var previewColumn: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: palette.page))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: palette.rule).opacity(0.7), lineWidth: 1)
            if isEmpty {
                starters
                    .transition(.opacity)
            } else if let diagram = preview.diagram {
                DiagramImage(diagram: diagram)
                    .padding(20)
                    .id(preview.drawing)
                    .transition(.opacity)
            } else if preview.error == nil {
                ProgressView()
                    .controlSize(.small)
                    .transition(.opacity)
            } else {
                Text("The preview appears when the code can be read.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: palette.muted))
                    .transition(.opacity)
            }
        }
        .animation(Motion.animation(.easeInOut(duration: 0.28)), value: preview.drawing)
        .animation(Motion.animation(.easeInOut(duration: 0.2)), value: isEmpty)
    }

    /// Small, tasteful examples to start from when the code is empty.
    private var starters: some View {
        VStack(spacing: 14) {
            Text("Paste Mermaid code, or start from an example")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: palette.muted))
            // One row when it fits, two when the panel is narrow; labels never wrap.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { starterChips(DiagramSamples.starters) }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { starterChips(Array(DiagramSamples.starters.prefix(2))) }
                    HStack(spacing: 8) { starterChips(Array(DiagramSamples.starters.dropFirst(2))) }
                }
            }
        }
        .padding(20)
    }

    private func starterChips(_ starters: [DiagramSamples.Starter]) -> some View {
        ForEach(starters) { starter in
            Button {
                code = starter.code
                preview.update(code: starter.code, style: style, immediate: true)
            } label: {
                Label(starter.title, systemImage: starter.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .glassEffect(palette.chromeGlass.interactive(), in: .capsule)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            // Under the code: why it can't be drawn, or the keys.
            ZStack(alignment: .leading) {
                if preview.error != nil, !isEmpty {
                    errorLine
                } else {
                    Text("Esc to cancel · ⌘↩ to \(state.isNew ? "insert" : "save")")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
            }
            .animation(Motion.animation(.easeOut(duration: 0.18)), value: preview.error)
            Spacer(minLength: 12)
            Button("Cancel") { controller.cancelDiagram() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
            Button(state.isNew ? "Insert" : "Done", action: done)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(SoftButtonStyle(tint: settings.theme.tint, prominent: true))
                .disabled(state.isNew && isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private func done() {
        guard !(state.isNew && isEmpty) else { return }
        controller.finishDiagram(code: code)
    }
}

/// A rendered diagram, drawn as vector, fitted to the space and never enlarged.
private struct DiagramImage: View {
    let diagram: RenderedDiagram

    var body: some View {
        Image(nsImage: diagram.image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: diagram.size.width, maxHeight: diagram.size.height)
            .accessibilityLabel("Diagram preview")
    }
}

/// Draws the editor's code a moment after typing stops, keeping the last good drawing.
@MainActor
final class DiagramPreview: ObservableObject {
    @Published private(set) var diagram: RenderedDiagram?
    @Published private(set) var error: DiagramError?
    /// Changes with each new drawing (drives the crossfade).
    @Published private(set) var drawing = 0
    private var task: Task<Void, Never>?

    func update(code: String, style: DiagramStyle, immediate: Bool) {
        task?.cancel()
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            error = nil
            return
        }
        task = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            let result = await DiagramRenderer.shared.render(code, style: style)
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .diagram(let d):
                if d !== self.diagram {
                    self.diagram = d
                    self.drawing += 1
                }
                self.error = nil
            case .failure(let e):
                withAnimation(.easeOut(duration: 0.18)) { self.error = e }
            }
        }
    }
}
