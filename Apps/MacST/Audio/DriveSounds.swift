#if os(macOS)
import AVFoundation
#else
import CSDL3
import Foundation
#endif

/// The noises a floppy drive makes: its motor, and its head stepping. (MAME's recordings, which are CC0.)
/// Used on the emulation thread.
final class DriveSounds {
    private enum Phase { case off, starting, turning, stopping }
    private struct Drive { var phase = Phase.off, at = 0, steps: UInt32 = 0, head = -1 }
    private var drives = [Drive](repeating: Drive(), count: 2)
    private let start: [Float], turn: [Float], end: [Float], step: [Float]
    /// Whether anything's to be heard.
    private var busy = false

    init?() {
        guard let f = AppSettings.resource("DriveSounds") else { return nil }
        func load(_ n: String) -> [Float]? {
            guard let (p, rate) = Self.samples(f.appendingPathComponent("35_\(n).wav")), p.count > 1 else { return nil }
            let r = rate / AudioOutput.rate
            return (0..<Int(Double(p.count - 1) / r)).map { i in
                let x = Double(i) * r, k = Int(x), t = Float(x - Double(k))
                return p[k] * (1 - t) + p[k + 1] * t
            }
        }
        guard let a = load("spin_start_loaded"), let b = load("spin_loaded"), let c = load("spin_end"), let d = load("step_1_1") else { return nil }
        (start, turn, end, step) = (a, b, c, d)
    }

    /// A recording's, and how many a second.
    private static func samples(_ u: URL) -> ([Float], Double)? {
        #if os(macOS)
        guard let a = try? AVAudioFile(forReading: u), let b = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: AVAudioFrameCount(a.length)),
              (try? a.read(into: b)) != nil, let p = b.floatChannelData?[0] else { return nil }
        return (Array(UnsafeBufferPointer(start: p, count: Int(b.frameLength))), a.processingFormat.sampleRate)
        #else
        var from = SDL_AudioSpec(), data: UnsafeMutablePointer<UInt8>?, length: UInt32 = 0, made: UnsafeMutablePointer<UInt8>?, n: Int32 = 0
        guard SDL_LoadWAV(u.path, &from, &data, &length) else { return nil }
        defer { SDL_free(data); SDL_free(made) }
        var to = SDL_AudioSpec(format: SDL_AUDIO_F32, channels: 1, freq: from.freq)
        guard SDL_ConvertAudioSamples(&from, data, Int32(length), &to, &made, &n), let made else { return nil }
        return (UnsafeRawBufferPointer(start: made, count: Int(n)).withMemoryRebound(to: Float.self) { Array($0) }, Double(from.freq))
        #endif
    }

    /// Mixes the noise of what the drives have just done into some sound: left, right, left, right.
    func mix(_ out: UnsafeMutableBufferPointer<Float>, motors: UInt32, steps: [UInt32]) {
        for d in 0..<2 {
            let on = motors >> UInt32(d) & 1 != 0
            if on, drives[d].phase == .off || drives[d].phase == .stopping { (drives[d].phase, drives[d].at) = (.starting, 0) }
            if !on, drives[d].phase == .starting || drives[d].phase == .turning { (drives[d].phase, drives[d].at) = (.stopping, 0) }
            if steps[d] != drives[d].steps { drives[d].steps = steps[d]; drives[d].head = 0 }
        }
        guard busy || drives.contains(where: { $0.phase != .off || $0.head >= 0 }) else { return }
        busy = false
        for d in 0..<2 {
            var x = drives[d]
            guard x.phase != .off || x.head >= 0 else { continue }
            for i in stride(from: 0, to: out.count - 1, by: 2) {
                var v: Float = 0
                switch x.phase {
                case .off: break
                case .starting: v = start[x.at]; x.at += 1; if x.at == start.count { (x.phase, x.at) = (.turning, 0) }
                case .turning: v = turn[x.at]; x.at = (x.at + 1) % turn.count
                case .stopping: v = end[x.at]; x.at += 1; if x.at == end.count { x.phase = .off }
                }
                if x.head >= 0 { v += step[x.head]; x.head += 1; if x.head == step.count { x.head = -1 } }
                out[i] += v * 0.3
                out[i + 1] += v * 0.3
            }
            if x.phase != .off || x.head >= 0 { busy = true }
            drives[d] = x
        }
    }
}
