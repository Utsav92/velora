import AVFoundation
import Foundation

/// Music and sound effects synthesized on device. Nothing is sampled or downloaded, so there is nothing to license.
public struct BuiltinSound: Identifiable, Sendable {
    public enum Kind: Sendable { case music, effect }
    public let name: String
    public let kind: Kind
    public let detail: String
    let render: @Sendable (Double) -> [Float]
    public var id: String { name }

    static let rate = 44_100.0

    /// Writes a stereo file and returns its URL. `seconds` sets the length of music; effects have their own length.
    public func write(seconds: Double = 8) throws -> URL {
        var mono = render(seconds)
        let peak = mono.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0 { let g = (kind == .music ? 0.5 : 0.8) / peak; for i in mono.indices { mono[i] *= g } }
        let dir = URL.temporaryDirectory.appending(path: "VeloraSounds-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "\(name).caf")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(mono.count)),
              let channels = buffer.floatChannelData else { throw RenderError("Couldn't create the sound.") }
        buffer.frameLength = AVAudioFrameCount(mono.count)
        for c in 0..<2 { mono.withUnsafeBufferPointer { channels[c].update(from: $0.baseAddress!, count: mono.count) } }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        file.close()
        return url
    }

    public static let music: [BuiltinSound] = [
        song("Sunny Day", "Upbeat pop", bpm: 116, roots: [48, 55, 57, 53], minor: [false, false, true, false], drums: 1, arp: 0.5),
        song("Night Drive", "Synthwave", bpm: 98, roots: [45, 41, 48, 43], minor: [true, false, false, false], drums: 1, arp: 0.8),
        song("Cinematic Rise", "Slow and wide", bpm: 72, roots: [38, 46, 41, 48], minor: [true, false, false, false], drums: 0.35, arp: 0.25),
        song("Lo-fi Study", "Relaxed", bpm: 78, roots: [50, 43, 48, 45], minor: [true, false, false, true], drums: 0.6, arp: 0.3),
        song("Game On", "Fast and energetic", bpm: 140, roots: [40, 48, 43, 50], minor: [true, false, false, false], drums: 1.2, arp: 1),
        song("Calm Morning", "Ambient, no drums", bpm: 64, roots: [53, 48, 50, 46], minor: [false, false, true, false], drums: 0, arp: 0.35),
    ]

    public static let effects: [BuiltinSound] = [
        one("Whoosh", 0.9) { t, d, n in n * sin(.pi * t / d) * sin(.pi * t / d) * (0.4 + 0.6 * t / d) },
        one("Pop", 0.25) { t, _, _ in sin(2 * .pi * (380 * t + 900 * t * t)) * exp(-22 * t) },
        one("Click", 0.12) { t, _, n in (n * 0.4 + sin(2 * .pi * 2200 * t)) * exp(-90 * t) },
        one("Ding", 1.4) { t, _, _ in (sin(2 * .pi * 1318 * t) + 0.4 * sin(2 * .pi * 2637 * t)) * exp(-3.5 * t) },
        one("Impact", 1.5) { t, _, n in sin(2 * .pi * 52 * t) * exp(-3 * t) + n * 0.6 * exp(-16 * t) },
        one("Riser", 2.5) { t, d, n in (sin(2 * .pi * (120 * t + 190 * t * t)) + n * 0.3) * pow(t / d, 2) * min(1, (d - t) * 30) },
        one("Bass Drop", 1.8) { t, d, _ in sin(2 * .pi * (180 * t - 40 * t * t)) * min(1, t * 80) * (1 - t / d) },
        one("Glitch", 0.7) { t, _, n in (Int(t * 28) % 3 == 0 ? n : sin(2 * .pi * Double(300 + Int(t * 17) % 5 * 340) * t)) * (Int(t * 19) % 4 == 1 ? 0 : 1) },
        one("Camera Shutter", 0.35) { t, _, n in n * (exp(-70 * t) + (t > 0.14 ? 0.8 * exp(-60 * (t - 0.14)) : 0)) },
        one("Laser", 0.5) { t, _, _ in sin(2 * .pi * (1800 * t - 1500 * t * t)) * exp(-6 * t) },
        one("Success", 1.1) { t, _, _ in
            let i = min(2, Int(t / 0.16)), local = t - Double(i) * 0.16
            return sin(2 * .pi * [523.25, 659.25, 783.99][i] * t) * min(1, local * 300) * exp(-4 * local)
        },
        one("Heartbeat", 1.2) { t, _, _ in
            sin(2 * .pi * 58 * t) * exp(-14 * t) + (t > 0.32 ? 0.75 * sin(2 * .pi * 50 * t) * exp(-14 * (t - 0.32)) : 0)
        },
        one("Explosion", 2.6) { t, _, n in (n * 0.8 * exp(-2.6 * t) + sin(2 * .pi * (70 * t - 9 * t * t)) * exp(-1.6 * t)) * min(1, t * 200) },
        one("Thunder", 3.5) { t, d, n in (n * 0.5 + sin(2 * .pi * 38 * t) + 0.6 * sin(2 * .pi * 61 * t)) * (exp(-1.4 * t) + (t > 0.9 ? 0.7 * exp(-1.6 * (t - 0.9)) : 0)) * min(1, (d - t) * 4) },
        one("Fire Crackle", 3.0) { t, d, n in (n * 0.12 + (abs(n) > 0.994 || Int(t * 37) % 11 == 3 && abs(n) > 0.8 ? n : 0)) * min(1, t * 8) * min(1, (d - t) * 4) },
        one("Rainfall", 4.0) { t, d, n in n * (0.3 + 0.1 * sin(t * 2.1) + (abs(n) > 0.99 ? 0.6 : 0)) * min(1, t * 3) * min(1, (d - t) * 3) },
        one("Wind", 4.0) { t, d, n in (n * 0.18 + sin(2 * .pi * 310 * t + 14 * sin(t * 1.7)) * 0.25 + sin(2 * .pi * 205 * t + 19 * sin(t * 1.1)) * 0.3) * (0.55 + 0.45 * sin(t * 1.9)) * min(1, t * 2) * min(1, (d - t) * 2) },
        one("Sword Swing", 0.55) { t, d, n in (n * 0.7 + 0.25 * sin(2 * .pi * (900 * t + 1400 * t * t))) * pow(sin(.pi * t / d), 4) },
        one("Force Field", 2.2) { t, d, _ in (sin(2 * .pi * 110 * t) + 0.5 * sin(2 * .pi * 221.5 * t) + 0.3 * sin(2 * .pi * 663 * t)) * (0.6 + 0.4 * sin(2 * .pi * 7 * t)) * min(1, t * 10) * min(1, (d - t) * 6) },
        one("Power Up", 1.3) { t, d, _ in sin(2 * .pi * (220 * t + 330 * t * t)) * (0.7 + 0.3 * sin(2 * .pi * 14 * t)) * min(1, t * 40) * min(1, (d - t) * 10) },
        one("Power Down", 1.5) { t, d, _ in sin(2 * .pi * (620 * t - 190 * t * t)) * min(1, t * 60) * (1 - t / d) },
        one("Alarm", 2.0) { t, d, _ in sin(2 * .pi * (Int(t * 4) % 2 == 0 ? 880.0 : 660.0) * t) * min(1, (d - t) * 20) },
        one("Typing", 1.8) { t, _, n in let p = t.truncatingRemainder(dividingBy: 0.15); return n * exp(-110 * p) * (Int(t / 0.15) % 5 == 3 ? 0 : 1) },
        one("Applause", 3.5) { t, d, n in n * (abs(n) > 0.9 ? 1 : 0.14) * min(1, t * 3) * min(1, (d - t) * 1.5) },
    ]

    private static func noise(_ state: inout UInt64) -> Double {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Double(state >> 11) / Double(1 << 53) * 2 - 1
    }

    private static func one(_ name: String, _ duration: Double, _ f: @escaping @Sendable (Double, Double, Double) -> Double) -> BuiltinSound {
        BuiltinSound(name: name, kind: .effect, detail: String(format: "%.1f s", duration)) { _ in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            return (0..<Int(duration * rate)).map { Float(f(Double($0) / rate, duration, noise(&seed))) }
        }
    }

    private static func song(_ name: String, _ detail: String, bpm: Double, roots: [Int], minor: [Bool], drums: Double, arp: Double) -> BuiltinSound {
        BuiltinSound(name: name, kind: .music, detail: detail) { seconds in
            let beat = 60 / bpm, bar = beat * 4
            let loopCount = Int(bar * Double(roots.count) * rate)
            var seed: UInt64 = 0x2545F4914F6CDD1D
            func hz(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }
            // Render the chord progression once, then repeat it to the requested length.
            let loop: [Float] = (0..<loopCount).map { i in
                let t = Double(i) / rate
                let b = min(roots.count - 1, Int(t / bar)), inBar = t - Double(b) * bar
                let notes = [0, minor[b] ? 3 : 4, 7].map { roots[b] + 12 + $0 }
                let swell = min(1, inBar * 5) * min(1, (bar - inBar) * 5)
                var x = notes.reduce(0.0) { $0 + sin(2 * .pi * hz($1) * t) + 0.3 * sin(2 * .pi * hz($1) * 2.003 * t) } * 0.11 * swell
                let inBeat = inBar.truncatingRemainder(dividingBy: beat), beatIndex = Int(inBar / beat)
                x += sin(2 * .pi * hz(roots[b] - 12) * t) * 0.28 * exp(-2.5 * inBeat) * min(1, inBeat * 200)
                let step = beat / 2, inStep = inBar.truncatingRemainder(dividingBy: step)
                let note = notes[Int(inBar / step) % 3] + 12
                x += sin(2 * .pi * hz(note) * t) * 0.14 * arp * exp(-7 * inStep) * min(1, inStep * 400)
                let n = noise(&seed)
                if drums > 0 {
                    if beatIndex % 2 == 0 { x += sin(2 * .pi * (48 * inBeat + 3.5 * (1 - exp(-30 * inBeat)))) * 0.55 * drums * exp(-9 * inBeat) }
                    else { x += n * 0.22 * drums * exp(-18 * inBeat) }
                    x += n * 0.07 * drums * exp(-60 * inStep)
                }
                return Float(x)
            }
            return (0..<Int(max(1, seconds) * rate)).map { loop[$0 % loopCount] }
        }
    }
}
