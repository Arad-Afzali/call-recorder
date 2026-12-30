import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                RecorderPanel(model: model)
                Divider()
                RecordingList(model: model)
            }
            .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 360)
        } detail: {
            if let recording = model.recordings.first(where: { $0.id == model.selection }) {
                TranscriptView(model: model, recording: recording)
            } else {
                ContentUnavailableView(
                    "No Recording Selected", systemImage: "waveform",
                    description: Text("Start a recording, or drop voice files here to transcribe them."))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.offer(urls)
            return !urls.isEmpty
        }
        .sheet(item: $model.batch) { batch in
            AddFilesView(
                model: model,
                batch: Binding(get: { model.batch ?? batch }, set: { if model.batch != nil { model.batch = $0 } }))
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.problem ?? "")
        }
    }
}

/// The record button, the time, and one level bar for each side.
private struct RecorderPanel: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: model.toggle) {
                Label(
                    model.phase == .recording ? "Stop Recording" : "Start Recording",
                    systemImage: model.phase == .recording ? "stop.fill" : "record.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(model.phase == .starting)

            Button(action: model.chooseFiles) {
                Label("Add Voice Files…", systemImage: "waveform.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .help("Transcribe audio files, for example from your phone")

            if model.phase == .recording {
                Text(clock(model.elapsed))
                    .font(.system(.title, design: .rounded).monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Recording time \(clock(model.elapsed))")
                Meter(label: "Me", level: model.micLevel, silent: model.capture.silentTrack == .mic)
                Meter(label: "Them", level: model.callLevel, silent: model.capture.silentTrack == .system)
                if let warning = model.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
    }
}

private struct Meter: View {
    let label: String
    let level: Double
    let silent: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(silent ? Color.orange : Color.green)
                        .frame(width: max(silent ? 6 : 0, space.size.width * level))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement()
        .accessibilityLabel("Sound level, \(label)")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

private struct RecordingList: View {
    @Bindable var model: AppModel

    var body: some View {
        List(model.recordings, selection: $model.selection) { recording in
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.title).lineLimit(1)
                Text(detail(recording))
                    .font(.caption)
                    .foregroundStyle(model.failed.contains(recording.id) ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            .padding(.vertical, 2)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.dir]) }
                Button("Transcribe Again") { model.transcribe(recording) }
                    .disabled(model.transcribing == recording.id)
            }
        }
        .overlay {
            if model.recordings.isEmpty {
                Text("No recordings yet").foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ recording: Recording) -> String {
        if model.transcribing == recording.id { return model.progress?.label ?? "Transcribing…" }
        if model.failed.contains(recording.id) { return "Transcription failed" }
        var parts = [clock(recording.seconds)]
        if recording.importedCount > 1 { parts.insert("\(recording.importedCount) files", at: 0) }
        if recording.importedName != nil {
            parts.append(recording.started.formatted(date: .abbreviated, time: .omitted))
        }
        if recording.status == .incomplete { parts.append("incomplete") }
        if recording.transcribedAt == nil { parts.append("no text yet") }
        return parts.joined(separator: " · ")
    }
}

extension Recording {
    var title: String {
        guard let importedName else {
            return started.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        }
        return importedCount > 1 ? "\(importedName) + \(importedCount - 1) more" : importedName
    }
}

func clock(_ seconds: Int) -> String { Transcript.clock(seconds * 1000) }
