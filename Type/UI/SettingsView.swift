import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Typography", systemImage: "textformat") { TypographySettings() }
            Tab("Writing", systemImage: "pencil.and.scribble") { WritingSettings() }
            Tab("Sound", systemImage: "speaker.wave.2") { SoundSettings() }
            Tab("Statistics", systemImage: "chart.bar") { StatisticsSettings() }
        }
        .frame(width: 520)
        .scenePadding()
        .preferredColorScheme(settings.appearance.colorScheme)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            ThemePicker(selection: $settings.theme)
            Toggle("Hide toolbar while typing", isOn: $settings.autoHideChrome)
            Text("The toolbar fades away as you type and returns when you move the mouse.")
                .font(.caption).foregroundStyle(.secondary)

            Section("Library") {
                LabeledContent("Location") {
                    HStack {
                        Text((settings.libraryPath as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseLibrary)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: settings.libraryPath)])
                        } label: { Image(systemName: "folder") }
                        .help("Show in Finder")
                    }
                }
                Picker("Default page sort", selection: $settings.pageSort) {
                    ForEach(PageSort.defaults) { Text($0.label).tag($0) }
                }
                Text("For notebooks not sorted from the Sort menu at the bottom of the sidebar.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Notebooks are folders and pages are Markdown files, so you can sync the library with iCloud Drive or open it in other apps.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }
}

extension GeneralSettings {
    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use as Library"
        panel.directoryURL = URL(fileURLWithPath: settings.libraryPath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.libraryPath = url.path
        LibraryStore.shared.setRoot(url)
    }
}

struct TypographySettings: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var library = FontLibrary.shared
    @State private var showFonts = false

    private var customSelection: Binding<Color> {
        Binding {
            Color(nsColor: NSColor(hex: settings.selectionCustomHex) ?? .selectedTextBackgroundColor)
        } set: { color in
            settings.selectionCustomHex = NSColor(color).hexString
        }
    }

    var body: some View {
        Form {
            Section("Font") {
                LabeledContent("Fonts") {
                    HStack(spacing: 10) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(FontResolver.displayName(settings.fontToken(.body)))
                            Text("Headings: \(settings.headingFontFamily.isEmpty ? "Same as body" : FontResolver.displayName(settings.headingFontFamily)) · Code: \(settings.codeFontFamily.isEmpty ? "SF Mono" : FontResolver.displayName(settings.codeFontFamily))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Choose…") { showFonts = true }
                            .popover(isPresented: $showFonts, arrowEdge: .trailing) {
                                FontPicker().environmentObject(settings)
                            }
                    }
                }
                LabeledContent("Size") {
                    HStack {
                        Slider(value: $settings.fontSize, in: 12...32, step: 1)
                        Text("\(Int(settings.fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                LabeledContent("Line height") {
                    HStack {
                        Slider(value: $settings.lineHeight, in: 1.0...2.2, step: 0.05)
                        Text(settings.lineHeight, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Space between paragraphs", isOn: $settings.paragraphSpacing)
            }
            Section {
                LabeledContent("Folder") {
                    HStack {
                        Text((settings.fontCataloguePath as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseCatalogue)
                        Button { library.refresh() } label: { Image(systemName: "arrow.clockwise") }
                            .help("Read the folder again")
                            .disabled(library.isScanning)
                    }
                }
                Text(catalogueStatus).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Font Catalogue")
            } footer: {
                Text("Type reads the fonts in this folder and offers them alongside the fonts installed on your Mac. The folder is never changed and nothing is installed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Layout") {
                Picker("Text width", selection: $settings.textWidth) {
                    ForEach(TextWidth.allCases) { Text($0.label).tag($0) }
                }
                Picker("Text direction", selection: $settings.direction) {
                    ForEach(WritingDirection.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Comments") {
                Picker("Comment color", selection: $settings.commentTint) {
                    ForEach(CommentTint.allCases) { tint in
                        Label { Text(tint.label) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: tint.nsColor)) }
                            .tag(tint)
                    }
                }
            }
            Section("Cursor") {
                Picker("Caret color", selection: $settings.caretColor) {
                    ForEach(CaretColor.allCases) { c in
                        Label { Text(c.label) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: c.nsColor(theme: settings.theme))) }
                            .tag(c)
                    }
                }
                Toggle("Hide caret", isOn: $settings.hideCaret)
                Toggle(isOn: $settings.smoothTyping) {
                    Text("Smooth typing")
                    Text("The caret glides as you type and letters fade in and out.")
                }
            }
            Section("Selection") {
                Picker("Selection color", selection: $settings.selectionColor) {
                    ForEach(SelectionColor.allCases.filter { $0 != .custom }) { c in
                        Label { Text(c.label) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: c.swatch(theme: settings.theme))) }
                            .tag(c)
                    }
                    Divider()
                    Text("Custom").tag(SelectionColor.custom)
                }
                if settings.selectionColor == .custom {
                    ColorPicker("Custom color", selection: customSelection, supportsOpacity: true)
                }
                SelectionPreview(color: settings.selectionColor.nsColor(custom: settings.selectionCustomHex, theme: settings.theme))
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }
}

extension TypographySettings {
    var catalogueStatus: String {
        if library.isScanning { return "Reading fonts…" }
        if !library.folderFound { return "Folder not found. Fonts chosen from it fall back to the system font until it's back." }
        return "\(library.families.count) families"
    }

    func chooseCatalogue() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder that holds your font families (one folder per family)."
        panel.directoryURL = URL(fileURLWithPath: settings.fontCataloguePath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.fontCataloguePath = url.path
        library.refresh(path: url.path)
    }
}

private struct WritingSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Section("Focus") {
                Toggle("Focus mode", isOn: $settings.focusMode)
                LabeledContent("Dimmed text opacity") {
                    Slider(value: $settings.focusOpacity, in: 0.05...0.7)
                }
                .disabled(!settings.focusMode)
                Toggle("Typewriter scrolling", isOn: $settings.typewriterScrolling)
            }
            Section("Smart Typing") {
                Toggle("Smart quotes  “ ” ‘ ’", isOn: $settings.smartQuotes)
                Toggle("Smart dashes  -- → —", isOn: $settings.smartDashes)
                Toggle("Smart ellipses  ... → …", isOn: $settings.smartEllipses)
                Toggle("Smart arrows  -> → →", isOn: $settings.smartArrows)
                Toggle("Capitalize sentences automatically", isOn: $settings.autoCapitalize)
                Toggle("Continue lists on Return", isOn: $settings.continueLists)
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }
}

private struct SoundSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Toggle("Typing sounds", isOn: $settings.typingSounds)
            Section("Sound") {
                ForEach(SoundProfile.allCases) { profile in
                    HStack {
                        Image(systemName: settings.soundProfile == profile ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(settings.soundProfile == profile ? Color.accentColor : .secondary)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(profile.label)
                            Text(profile.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            TypingSounds.shared.preview(profile)
                        } label: {
                            Label("Preview", systemImage: "play.fill").labelStyle(.iconOnly)
                        }
                        .buttonStyle(SoftButtonStyle(tint: settings.theme.tint))
                        .help("Preview \(profile.label)")
                    }
                    .contentShape(.rect)
                    .pointerStyle(.link)
                    .onTapGesture {
                        settings.soundProfile = profile
                        if !settings.typingSounds { settings.typingSounds = true }
                        TypingSounds.shared.preview(profile)
                    }
                }
            }
            .disabled(!settings.typingSounds)
            LabeledContent("Volume") {
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $settings.soundVolume, in: 0...1)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.typingSounds)
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }
}

private struct StatisticsSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Toggle("Show statistics", isOn: $settings.showStats)
            Toggle("Show character count", isOn: $settings.showCharacters)
            Toggle("Include spaces in character count", isOn: $settings.countSpaces)
            Toggle("Show reading time", isOn: $settings.showReadingTime)
            LabeledContent("Reading speed") {
                Stepper("\(Int(settings.wordsPerMinute)) words per minute", value: $settings.wordsPerMinute, in: 100...600, step: 10)
            }
        }
        .formStyle(.grouped)
        .scrollIndicators(.never)
    }
}

/// A line of sample text with a few words selected in the chosen color.
private struct SelectionPreview: View {
    let color: NSColor

    var body: some View {
        LabeledContent("Preview") {
            HStack(spacing: 0) {
                Text("Select ")
                Text("this text").background(Color(nsColor: color), in: .rect(cornerRadius: 2))
                Text(" to see it")
            }
            .font(.system(.body, design: .serif))
        }
    }
}

// MARK: - Theme picker

/// Every theme as a small page, its Light half beside its Dark half, so you can see a theme before you pick it.
struct ThemePicker: View {
    @Binding var selection: PaperTheme

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Theme")
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(PaperTheme.allCases) { theme in
                    ThemeTile(theme: theme, selected: theme == selection) {
                        withAnimation(.easeOut(duration: 0.18)) { selection = theme }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ThemeTile: View {
    let theme: PaperTheme
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    ThemeSample(theme: theme, dark: false)
                    ThemeSample(theme: theme, dark: true)
                }
                .frame(height: 58)
                .clipShape(.rect(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 0.5)
                }
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .opacity(selected ? 1 : 0)
                }
                .scaleEffect(hovering && !selected && !Motion.reduced ? 1.03 : 1)
                Text(theme.label)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .accessibilityLabel(theme.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One half of a theme tile: the page with a line of ink, a link and a checked box.
private struct ThemeSample: View {
    let theme: PaperTheme
    let dark: Bool

    private func color(_ c: NSColor) -> Color { Color(nsColor: c.resolved(dark: dark)) }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 5) {
            Text("Aa")
                .font(.system(size: 15, weight: .semibold, design: .serif))
                .foregroundStyle(color(p.ink))
            Capsule().fill(color(p.muted).opacity(0.55)).frame(width: 26, height: 3)
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(color(p.accent)).frame(width: 7, height: 7)
                Capsule().fill(color(p.accent)).frame(width: 16, height: 3)
            }
        }
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color(p.page))
    }
}
