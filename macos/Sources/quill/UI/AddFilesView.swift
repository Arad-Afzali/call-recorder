import SwiftUI

/// Voice files waiting for an order before they are transcribed.
struct FileBatch: Identifiable {
    let id = UUID()
    var files: [VoiceFile]
    /// Names of files that are not audio.
    var unreadable: [String]
    var joined = true
}

/// Shown when several files are added: their order, and one text or several.
struct AddFilesView: View {
    let model: AppModel
    @Binding var batch: FileBatch

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Voice Files").font(.headline)
                Text("Drag the files into the right order. The first one is transcribed first.")
                    .foregroundStyle(.secondary)
            }
            List {
                ForEach(Array(batch.files.enumerated()), id: \.element.id) { index, file in
                    HStack {
                        Text("\(index + 1)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .trailing)
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(clock(file.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        Button("Remove \(file.name)", systemImage: "xmark.circle.fill") {
                            batch.files.removeAll { $0.id == file.id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .onMove { batch.files.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)
            .frame(height: 220)
            if !batch.unreadable.isEmpty {
                Label("Not audio, left out: \(batch.unreadable.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Result", selection: $batch.joined) {
                Text("One text, in this order").tag(true)
                Text("A separate text for each file").tag(false)
            }
            .pickerStyle(.radioGroup)
            .disabled(batch.files.count < 2)
            HStack {
                Button("Add More…") { model.chooseFiles() }
                Spacer()
                Button("Cancel", role: .cancel) { model.batch = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Transcribe") { model.addBatch() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(batch.files.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
