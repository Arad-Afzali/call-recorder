import AVFoundation
import Foundation

/// Finds the stretches of a track where somebody talks. Each side of a call is
/// silent about half the time, and Whisper invents words in silence.
enum SpeechRegions {
    struct Region: Equatable, Sendable {
        var start: Double
        var end: Double
    }

    static let sampleRate = 16000.0

    /// Loudness per 30 ms frame against the track's own background noise.
    /// Pauses under two seconds stay inside a region, so sentences keep their
    /// context.
    static func find(in samples: [Float]) -> [Region] {
        let frame = 480
        guard samples.count >= frame else { return [] }
        let levels: [Float] = stride(from: 0, through: samples.count - frame, by: frame).map { i in
            var sum: Float = 0
            for j in i..<(i + frame) { sum += samples[j] * samples[j] }
            return 10 * log10(sum / Float(frame) + 1e-12)
        }
        // Digital silence says nothing about the noise of the room.
        let audible = levels.filter { $0 > -90 }.sorted()
        guard !audible.isEmpty else { return [] }
        let noise = audible[audible.count / 10]
        // Capped, so a track with hardly a pause is not taken for noise.
        let threshold = min(max(noise + 10, -55), -38)

        let step = Double(frame) / sampleRate
        var regions: [Region] = []
        for (i, level) in levels.enumerated() where level > threshold {
            let start = Double(i) * step
            if let last = regions.last, start - last.end < 2 {
                regions[regions.count - 1].end = start + step
            } else {
                regions.append(Region(start: start, end: start + step))
            }
        }
        let total = Double(samples.count) / sampleRate
        return
            regions
            .filter { $0.end - $0.start >= 0.2 }
            .map { Region(start: max(0, $0.start - 0.3), end: min(total, $0.end + 0.3)) }
    }

    /// Neighbouring regions put together, as long as the whole stretch fits in
    /// `limit`. Whisper needs about as long for one second as for thirty, and it
    /// guesses more on a snippet that stands alone.
    static func joined(_ regions: [Region], limit: Double) -> [Region] {
        var out: [Region] = []
        for region in regions {
            if let last = out.last, region.end - last.start <= limit {
                out[out.count - 1].end = region.end
            } else {
                out.append(region)
            }
        }
        return out
    }

    /// The samples with everything outside the regions silent, so a joined
    /// stretch holds no more sound than its regions did.
    static func muted(_ samples: [Float], outside regions: [Region]) -> [Float] {
        var out = [Float](repeating: 0, count: samples.count)
        for region in regions {
            let from = max(0, Int(region.start * sampleRate))
            let to = min(samples.count, Int(region.end * sampleRate))
            if from < to { out.replaceSubrange(from..<to, with: samples[from..<to]) }
        }
        return out
    }

    /// Decode any audio file macOS can read to 16 kHz mono.
    static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else { return [] }
        let source = file.processingFormat
        guard
            let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: target)
        else { throw CocoaError(.fileReadCorruptFile) }

        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * sampleRate / source.sampleRate) + 1)
        var readError: Error?
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 1 << 16) else { break }
            var convertError: NSError?
            let status = converter.convert(to: out, error: &convertError) { _, inputStatus in
                guard file.framePosition < file.length,
                    let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 1 << 16)
                else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: buffer)
                } catch {
                    readError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return buffer
            }
            // A damaged spot ends the file here; what came before is kept.
            if let error = readError ?? convertError, samples.isEmpty { throw error }
            if let data = out.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
            }
            if status != .haveData || readError != nil { break }
        }
        return samples
    }
}
