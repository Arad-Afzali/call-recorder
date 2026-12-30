import SwiftUI

struct TranscriptView: View {
    let model: AppModel
    let recording: Recording

    @State private var transcript: Transcript?
    @State private var notes: [String] = []
    @State private var copied = false

    private var busy: Bool { model.transcribing == recording.id }

    var body: some View {
        Group {
            if let transcript, !transcript.segments.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(notes, id: \.self) { note in
                            Label(note.prefix(1).uppercased() + note.dropFirst(), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        // One Text, so that a selection can span paragraphs.
                        Text(Self.styled(transcript.segments))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: 680, alignment: .leading)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if busy {
                if let progress = model.progress {
                    ProgressView(value: Double(progress.done), total: Double(progress.pieces)) {
                        Text("Transcribing…")
                    } currentValueLabel: {
                        Text(progress.label).monospacedDigit()
                    }
                    .frame(width: 280)
                } else {
                    ProgressView("Transcribing…")
                }
            } else if model.failed.contains(recording.id) {
                ContentUnavailableView {
                    Label("Transcription Failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("The audio is safe. The reason is in transcribe.log, next to it.")
                } actions: {
                    Button("Try Again") { model.transcribe(recording) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.dir]) }
                }
            } else if transcript != nil {
                ContentUnavailableView(
                    "No Speech Found", systemImage: "waveform.slash",
                    description: Text("Nobody seems to be talking in this recording."))
            } else {
                ContentUnavailableView {
                    Label("No Text Yet", systemImage: "text.quote")
                } actions: {
                    Button("Transcribe") { model.transcribe(recording) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(recording.title)
        .navigationSubtitle(busy ? model.progress?.label ?? "Transcribing…" : clock(recording.seconds))
        .toolbar {
            ToolbarItemGroup {
                Button("Transcribe Again", systemImage: "arrow.clockwise") { model.transcribe(recording) }
                    .help("Transcribe again with the current settings")
                    .disabled(busy)
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([recording.dir])
                }
                .help("Show the audio and the text in Finder")
                Button(copied ? "Copied" : "Copy Text", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                    .help("Copy the whole text")
                    .disabled(transcript?.segments.isEmpty ?? true)
            }
        }
        .task(id: "\(recording.id) \(recording.transcribedAt?.timeIntervalSince1970 ?? 0)") {
            copied = false
            transcript = Transcript.read(from: recording.dir)
            notes = SessionMeta.notes(in: recording.dir)
        }
    }

    private func copy() {
        guard let transcript else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript.plain(), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    /// The file's or the speaker's name when it changes, then the time and the words.
    static func styled(_ segments: [Transcript.Segment]) -> AttributedString {
        var out = AttributedString()
        var speaker = ""
        var file: String?
        for segment in segments {
            if !out.characters.isEmpty { out += AttributedString("\n") }
            if let name = segment.file, name != file {
                file = name
                var title = AttributedString((out.characters.isEmpty ? "" : "\n") + name + "\n")
                title.font = .headline
                out += title
            }
            if segment.speaker != speaker {
                speaker = segment.speaker
                if !out.characters.isEmpty { out += AttributedString("\n") }
                var name = AttributedString(Transcript.name(speaker) + "\n")
                name.font = .headline
                name.foregroundColor = speaker == "me" ? .accentColor : .primary
                out += name
            }
            var time = AttributedString(Transcript.clock(segment.start_ms) + "  ")
            time.font = .caption.monospacedDigit()
            time.foregroundColor = .secondary
            out += time + AttributedString(segment.text)
        }
        return out
    }
}
