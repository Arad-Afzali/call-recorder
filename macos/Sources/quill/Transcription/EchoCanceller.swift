import Accelerate
import Foundation

/// Takes the call's sound out of the microphone track. Without headphones the
/// microphone hears the other side through the speakers, and their words would
/// be written a second time as "me".
///
/// It works on the finished recording, where the call's own track is the exact
/// reference, so the audio on disk is never changed. No setting is needed: the
/// speakers show up as the call's sound arriving in the microphone a moment
/// later. With headphones there is no such match and nothing is touched.
enum EchoCanceller {
    struct Result {
        var samples: [Float]
        /// How much of the recording had the call's sound in the microphone.
        var echoSeconds: Double
    }

    /// Both at 16 kHz, starting at the same moment.
    static func clean(mic: [Float], call: [Float]) -> Result {
        guard !mic.isEmpty, !call.isEmpty else { return Result(samples: mic, echoSeconds: 0) }
        let blocks = (mic.count + block - 1) / block
        let delays = concurrent(blocks) { delay(of: call, in: mic, at: $0 * block) }
        // A block where only we talk has no clear match; the speakers are still
        // where they were a moment ago.
        let found = delays.indices.filter { delays[$0] != nil }
        guard !found.isEmpty else { return Result(samples: mic, echoSeconds: 0) }

        let cleaned = concurrent(blocks) { i -> [Float]? in
            guard let near = found.min(by: { abs($0 - i) < abs($1 - i) }), abs(near - i) <= 3, let delay = delays[near]
            else { return nil }
            return cancel(mic: mic, call: call, delay: delay, start: i * block)
        }
        var samples = mic
        var seconds = 0.0
        for (i, piece) in cleaned.enumerated() {
            guard let piece else { continue }
            let start = i * block
            let count = min(block, mic.count - start)
            samples.replaceSubrange(start..<(start + count), with: piece[0..<count])
            seconds += Double(count) / 16000
        }
        return Result(samples: samples, echoSeconds: seconds)
    }

    // MARK: - Finding the speakers

    private static let block = 320_000  // 20 s
    private static let earliest = -800  // -50 ms
    private static let latest = 9600  // 600 ms, enough for wireless speakers

    /// How many samples after the call's track its sound reaches the
    /// microphone, or nil when it does not. Cross-correlation of the phases
    /// only (GCC-PHAT), which gives one sharp peak even in a loud room.
    static func delay(of call: [Float], in mic: [Float], at start: Int) -> Int? {
        let a = slice(mic, start, block)
        let b = slice(call, start, block)
        guard power(a) > 1e-9, power(b) > 1e-7 else { return nil }
        let log2n = vDSP_Length(19)
        let n = 1 << 19
        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        var x = Spectrum(count: n / 2)
        var y = Spectrum(count: n / 2)
        x.load(a + [Float](repeating: 0, count: n - block), fft)
        y.load(b + [Float](repeating: 0, count: n - block), fft)
        for k in 0..<(n / 2) {
            let re = x.re[k] * y.re[k] + x.im[k] * y.im[k]
            let im = x.im[k] * y.re[k] - x.re[k] * y.im[k]
            let size = (re * re + im * im).squareRoot() + 1e-12
            x.re[k] = k == 0 ? 0 : re / size
            x.im[k] = k == 0 ? 0 : im / size
        }
        let correlation = x.inverse(fft)
        var best = 0
        var peak: Float = 0
        var sum: Float = 0
        for lag in earliest...latest {
            let value = abs(correlation[lag < 0 ? n + lag : lag])
            sum += value * value
            if value > peak { (peak, best) = (value, lag) }
        }
        let typical = (sum / Float(latest - earliest + 1)).squareRoot()
        return peak > 12 * typical ? best : nil
    }

    // MARK: - Removing the sound

    private static let size = 512
    private static let hop = 128
    /// Frames of the call's past that explain one microphone frame: the room's
    /// reverberation. Two more look ahead, for a delay found a bit too late.
    private static let taps = 16
    private static let ahead = 2
    /// Less than this share of the removed sound does not count as speech.
    private static let crumbs: Float = 0.2

    private static func cancel(mic: [Float], call: [Float], delay: Int, start: Int) -> [Float] {
        let margin = size
        let frames = (block + 2 * margin - size) / hop + 1
        let past = taps - 1 - ahead
        let callStart = start - margin - delay - past * hop
        guard power(slice(call, start - delay, block)) > 1e-7, let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)
        else { return slice(mic, start, block) }

        let window = (0..<size).map { sin(Float.pi * (Float($0) + 0.5) / Float(size)) }
        var d = spectra(slice(mic, start - margin, block + 2 * margin), frames, window, fft)
        let xFrames = frames + past + ahead
        let x = spectra(slice(call, callStart, (xFrames - 1) * hop + size), xFrames, window, fft)

        // What was removed and what is left, over all frequencies.
        var echo = [Float](repeating: 0, count: frames)
        var left = echo
        for f in 1..<(size / 2) {
            removeEcho(&d.re[f], &d.im[f], x.re[f], x.im[f], frames, &echo)
            for t in 0..<frames { left[t] += d.re[f][t] * d.re[f][t] + d.im[f][t] * d.im[f][t] }
        }
        // Moments with next to nothing left are crumbs of the other side, and
        // Whisper would make up words for them. Judged over a third of a
        // second, so that quiet sounds inside our own words stay.
        for t in 0..<frames {
            let around = max(0, t - 20)...min(frames - 1, t + 20)
            guard left[around].reduce(0, +) < crumbs * echo[around].reduce(0, +) else { continue }
            for f in 1..<(size / 2) {
                d.re[f][t] *= 0.01
                d.im[f][t] *= 0.01
            }
        }

        // Back to sound: overlap and add.
        var out = [Float](repeating: 0, count: block + 2 * margin)
        for t in 0..<frames {
            var s = Spectrum(count: size / 2)
            for f in 1..<(size / 2) {
                s.re[f] = d.re[f][t]
                s.im[f] = d.im[f][t]
            }
            let y = s.inverse(fft)
            // Four windows overlap, and their squares add up to two.
            for i in 0..<size { out[t * hop + i] += y[i] * window[i] / 2 }
        }
        return Array(out[margin..<(margin + block)])
    }

    /// One frequency over time: find the filter that best explains the
    /// microphone from the call, weighting down moments where we talk, then
    /// subtract it and turn down what is left of it.
    private static func removeEcho(_ dr: inout [Float], _ di: inout [Float], _ xr: [Float], _ xi: [Float], _ frames: Int, _ removed: inout [Float]) {
        let n = vDSP_Length(frames)
        var er = dr
        var ei = di
        var yr = [Float](repeating: 0, count: frames)
        var yi = yr
        let mean = zip(dr, di).reduce(Float(0)) { $0 + $1.0 * $1.0 + $1.1 * $1.1 } / Float(frames)
        guard mean > 0 else { return }
        var weight = [Float](repeating: 1, count: frames)

        for pass in 0..<3 {
            if pass > 0 {
                for t in 0..<frames { weight[t] = mean / (er[t] * er[t] + ei[t] * ei[t] + 0.01 * mean) }
            }
            var g = [SIMD2<Double>](repeating: .zero, count: taps * taps)
            var h = [SIMD2<Double>](repeating: .zero, count: taps)
            var wr = [Float](repeating: 0, count: frames)
            var wi = wr
            xr.withUnsafeBufferPointer { xr in
                xi.withUnsafeBufferPointer { xi in
                    // Column k is the call shifted by k frames.
                    func dot(_ ar: UnsafePointer<Float>, _ ai: UnsafePointer<Float>, _ br: UnsafePointer<Float>, _ bi: UnsafePointer<Float>)
                        -> SIMD2<Double>
                    {
                        var rr: Float = 0, ii: Float = 0, ri: Float = 0, ir: Float = 0
                        vDSP_dotpr(ar, 1, br, 1, &rr, n)
                        vDSP_dotpr(ai, 1, bi, 1, &ii, n)
                        vDSP_dotpr(ar, 1, bi, 1, &ri, n)
                        vDSP_dotpr(ai, 1, br, 1, &ir, n)
                        return SIMD2(Double(rr) + Double(ii), Double(ri) - Double(ir))
                    }
                    for i in 0..<taps {
                        vDSP_vmul(xr.baseAddress! + i, 1, weight, 1, &wr, 1, n)
                        vDSP_vmul(xi.baseAddress! + i, 1, weight, 1, &wi, 1, n)
                        for j in i..<taps {
                            let v = dot(wr, wi, xr.baseAddress! + j, xi.baseAddress! + j)
                            g[i * taps + j] = v
                            g[j * taps + i] = SIMD2(v.x, -v.y)
                        }
                        h[i] = dot(wr, wi, dr, di)
                    }
                    let trace = (0..<taps).reduce(0) { $0 + g[$1 * taps + $1].x } / Double(taps)
                    for i in 0..<taps { g[i * taps + i].x += trace * 1e-3 + 1e-12 }
                    solve(&g, &h)

                    vDSP_vclr(&yr, 1, n)
                    vDSP_vclr(&yi, 1, n)
                    for k in 0..<taps {
                        var a = Float(h[k].x), b = Float(h[k].y), minus = -Float(h[k].y)
                        vDSP_vsma(xr.baseAddress! + k, 1, &a, yr, 1, &yr, 1, n)
                        vDSP_vsma(xi.baseAddress! + k, 1, &minus, yr, 1, &yr, 1, n)
                        vDSP_vsma(xr.baseAddress! + k, 1, &b, yi, 1, &yi, 1, n)
                        vDSP_vsma(xi.baseAddress! + k, 1, &a, yi, 1, &yi, 1, n)
                    }
                }
            }
            vDSP_vsub(yr, 1, dr, 1, &er, 1, n)
            vDSP_vsub(yi, 1, di, 1, &ei, 1, n)
        }

        // Laptop speakers distort, so part of the echo is not explained by any
        // filter. In quiet moments of ours the rest is a steady share of the
        // echo; take that share out everywhere.
        let left = smooth(er, ei)
        let echo = smooth(yr, yi)
        for t in 0..<frames { removed[t] += echo[t] }
        let loud = echo.reduce(0, +) / Float(frames) * 0.3
        var shares: [Float] = []
        for t in 0..<frames where echo[t] > loud { shares.append(left[t] / echo[t]) }
        shares.sort()
        let share = shares.isEmpty ? 0 : min(0.4, shares[shares.count * 3 / 10])
        for t in 0..<frames {
            let gain = max(0.05, 1 - 3 * share * echo[t] / max(left[t], 1e-20))
            dr[t] = er[t] * gain
            di[t] = ei[t] * gain
        }
    }

    /// Power averaged over five frames (40 ms).
    private static func smooth(_ re: [Float], _ im: [Float]) -> [Float] {
        let p = zip(re, im).map { $0 * $0 + $1 * $1 }
        return p.indices.map { t in
            let range = max(0, t - 2)...min(p.count - 1, t + 2)
            return p[range].reduce(0, +) / Float(range.count)
        }
    }

    /// Solve g · x = h for a Hermitian positive definite g (Cholesky). The
    /// result replaces h.
    static func solve(_ g: inout [SIMD2<Double>], _ h: inout [SIMD2<Double>]) {
        let n = h.count
        func times(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x)
        }
        func conj(_ a: SIMD2<Double>) -> SIMD2<Double> { SIMD2(a.x, -a.y) }
        for j in 0..<n {
            var diagonal = g[j * n + j].x
            for k in 0..<j { diagonal -= g[j * n + k].x * g[j * n + k].x + g[j * n + k].y * g[j * n + k].y }
            let root = max(diagonal, 1e-30).squareRoot()
            g[j * n + j] = SIMD2(root, 0)
            for i in (j + 1)..<max(n, j + 1) {
                var v = g[i * n + j]
                for k in 0..<j { v -= times(g[i * n + k], conj(g[j * n + k])) }
                g[i * n + j] = v / root
            }
        }
        for i in 0..<n {
            for k in 0..<i { h[i] -= times(g[i * n + k], h[k]) }
            h[i] /= g[i * n + i].x
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for k in (i + 1)..<max(n, i + 1) { h[i] -= times(conj(g[k * n + i]), h[k]) }
            h[i] /= g[i * n + i].x
        }
    }

    // MARK: - Helpers

    /// `count` samples from `start`, with silence outside the recording.
    private static func slice(_ x: [Float], _ start: Int, _ count: Int) -> [Float] {
        let from = min(max(start, 0), x.count)
        let to = min(max(start + count, from), x.count)
        let before = min(count, max(0, -start))
        return [Float](repeating: 0, count: before) + x[from..<to]
            + [Float](repeating: 0, count: max(0, count - before - (to - from)))
    }

    private static func power(_ x: [Float]) -> Float { x.isEmpty ? 0 : vDSP.meanSquare(x) }

    /// Frequency first, then time: [f][t].
    private static func spectra(_ x: [Float], _ frames: Int, _ window: [Float], _ fft: vDSP.FFT<DSPSplitComplex>)
        -> (re: [[Float]], im: [[Float]])
    {
        var re = [[Float]](repeating: [Float](repeating: 0, count: frames), count: size / 2)
        var im = re
        var s = Spectrum(count: size / 2)
        for t in 0..<frames {
            s.load(vDSP.multiply(x[(t * hop)..<(t * hop + size)], window), fft)
            for f in 1..<(size / 2) {
                re[f][t] = s.re[f]
                im[f][t] = s.im[f]
            }
        }
        return (re, im)
    }

    /// Half of a real signal's spectrum, in vDSP's packed layout. Index 0
    /// holds the two edge frequencies, which speech does not need.
    private struct Spectrum {
        var re: [Float]
        var im: [Float]

        init(count: Int) {
            re = [Float](repeating: 0, count: count)
            im = re
        }

        mutating func load(_ x: [Float], _ fft: vDSP.FFT<DSPSplitComplex>) {
            let half = re.count
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    x.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    fft.forward(input: split, output: &split)
                }
            }
        }

        mutating func inverse(_ fft: vDSP.FFT<DSPSplitComplex>) -> [Float] {
            let half = re.count
            re[0] = 0
            im[0] = 0
            var out = [Float](repeating: 0, count: 2 * half)
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    fft.inverse(input: split, output: &split)
                    out.withUnsafeMutableBytes {
                        vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half))
                    }
                }
            }
            // vDSP scales a forward and inverse pair by twice the length.
            return vDSP.multiply(1 / Float(4 * half), out)
        }
    }

    /// Run on every core, keeping the order.
    private static func concurrent<T: Sendable>(_ count: Int, _ work: @Sendable (Int) -> T) -> [T] {
        let results = Results<T>(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { results.set($0, work($0)) }
        return results.all
    }

    private final class Results<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [T?]
        init(count: Int) { values = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ value: T) { lock.withLock { values[i] = value } }
        var all: [T] { lock.withLock { values.map { $0! } } }
    }
}
