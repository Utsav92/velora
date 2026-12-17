import AVFoundation
import Testing
import VeloraCore
@testable import VeloraEngine

struct SoundLibraryTests {
    @Test(arguments: (BuiltinSound.music + BuiltinSound.effects).map(\.name))
    func soundIsAudibleAndValid(_ name: String) throws {
        let sound = try #require((BuiltinSound.music + BuiltinSound.effects).first { $0.name == name })
        let url = try sound.write(seconds: 6)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(samples.contains { abs($0) > 0.3 })
        if sound.kind == .music { #expect(abs(Double(file.length) / 44_100 - 6) < 0.01) }
    }

    @Test func stylesOnlyUseRealEffects() {
        for style in EffectStyle.all { #expect(style.instances().count == style.parts.count, "\(style.name)") }
    }
}
