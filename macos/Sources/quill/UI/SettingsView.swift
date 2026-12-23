import SwiftUI

/// Every change is saved at once to config.json, like in System Settings.
struct SettingsView: View {
    let model: AppModel

    @State private var settings = UserSettings()
    @State private var words = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section("Text") {
                Toggle("Write the text after each recording", isOn: $settings.transcribe)
                Picker("Transcribe with", selection: $settings.engine) {
                    Text("Whisper").tag("whisper")
                    Text("Parakeet (faster, English only)").tag("parakeet")
                }
                if settings.engine == "whisper" {
                    Picker("Language", selection: $settings.language) {
                        Text("Detect automatically").tag(String?.none)
                        Text("English").tag(String?.some("en"))
                        Text("Italian").tag(String?.some("it"))
                        if let other = settings.language, !["en", "it"].contains(other) {
                            Text(Locale.current.localizedString(forLanguageCode: other) ?? other).tag(String?.some(other))
                        }
                    }
                    if WhisperEngine.python() == nil {
                        Label("Whisper is not installed: run “uv tool install mlx-whisper”", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Names and terms")
                        TextEditor(text: $words)
                            .font(.body)
                            .frame(height: 130)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                            .accessibilityLabel("Names and terms")
                        Text("One per line. Whisper uses them to spell names right.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Recording") {
                Toggle(isOn: $settings.echoCancellation) {
                    Text("I use the speakers, not headphones")
                    Text("Removes the other side's voice from your microphone. Other sound may get a little quieter.")
                }
                LabeledContent("Save recordings in") {
                    HStack {
                        Text(settings.recordingsDir).lineLimit(1).truncationMode(.middle)
                        Button("Change…", action: chooseFolder)
                    }
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            settings = Config.settings()
            words = settings.words.joined(separator: "\n")
        }
        .onChange(of: words) { settings.words = UserSettings.words(from: words) }
        .onChange(of: settings) { save() }
    }

    private func save() {
        guard settings != Config.settings() else { return }
        do {
            try settings.save()
            problem = nil
            model.reload()
        } catch {
            problem = "Not saved. \(error)"
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.root
        if panel.runModal() == .OK, let url = panel.url {
            settings.recordingsDir = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}
