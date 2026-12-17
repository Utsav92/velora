import AVFoundation
import Speech
import VeloraCore

public enum TranscriptionError: Error, LocalizedError {
    case unsupportedLanguage(String), modelDownloadRequired(String), unavailable
    public var errorDescription: String? {
        switch self {
        case let .unsupportedLanguage(l): "On-device transcription isn't available for \(l) on this device."
        case let .modelDownloadRequired(l): "The \(l) speech model isn't installed yet. It's a one-time download from Apple; your audio stays on this device."
        case .unavailable: "On-device transcription isn't available on this device."
        }
    }
}

/// On-device speech-to-text (SpeechAnalyzer). Audio is never sent over the network.
public enum Transcription {
    public struct Result: Sendable {
        /// Words with timestamps reported by the recogniser.
        public let words: [TimedWord]
    }

    public static func supportedLocales() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
    }

    public static func transcribe(file url: URL, locale: Locale, allowModelDownload: Bool) async throws -> Result {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        let name = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw TranscriptionError.unsupportedLanguage(name) }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            guard allowModelDownload else { throw TranscriptionError.modelDownloadRequired(name) }
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () throws -> [TimedWord] in
            var words: [TimedWord] = []
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    words.append(TimedWord(text, range.start.seconds, range.end.seconds))
                }
            }
            return words
        }
        do {
            let file = try AVAudioFile(forReading: url)
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return Result(words: try await collector.value)
    }

    /// Renders the timeline's audio mix to a temporary WAV so captions follow edits, speed changes and mutes.
    public static func renderTimelineAudio(_ project: Project, packageURL: URL) async throws -> URL {
        let built = try await CompositionBuilder.build(project, packageURL: packageURL)
        let tracks = try await built.composition.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw RenderError("There's no audible audio on the timeline to transcribe.") }
        let reader = try AVAssetReader(asset: built.composition)
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        out.audioMix = built.audioMix
        out.audioTimePitchAlgorithm = .spectral
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? RenderError("Could not read timeline audio.") }
        let url = URL.temporaryDirectory.appending(path: "velora-captions-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        defer { file.close() }
        while let sb = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let n = CMSampleBufferGetNumSamples(sb)
            guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { continue }
            buf.frameLength = AVAudioFrameCount(n)
            CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: buf.mutableAudioBufferList)
            try file.write(from: buf)
        }
        if reader.status == .failed { throw reader.error ?? RenderError("Could not read timeline audio.") }
        return url
    }

    /// Replaces the caption track's contents with cues built from recognised words.
    public static func applyCaptions(_ words: [TimedWord], style: Captions.Style, to project: inout Project) {
        guard let t = project.tracks.firstIndex(where: { $0.kind == .caption }) else { return }
        let rate = project.settings.frameRate
        var clips: [Clip] = []
        for cue in Captions.segment(words) {
            let start = max(clips.last?.end ?? .zero, rate.quantize(.s(cue[0].start)))
            let end = max(start + rate.frameDuration, rate.quantize(.s(cue[cue.count - 1].end)))
            var clip = Clip(kind: .text, name: "Caption", start: start, duration: end - start)
            var spec = TextSpec(cue.map(\.text).joined(separator: " "))
            style.apply(to: &spec)
            spec.words = cue.map { CaptionWord($0.text, $0.start - start.seconds, $0.end - start.seconds) }
            clip.text = spec
            clip.transform.y = 0.38
            clips.append(clip)
        }
        project.tracks[t].clips = clips
    }
}
