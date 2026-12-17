import AVFoundation
import VeloraCore
import VideoToolbox

public struct ExportSettings: Sendable, Equatable {
    public enum Codec: String, CaseIterable, Sendable, Identifiable {
        case h264 = "H.264", hevc = "HEVC", hevcAlpha = "HEVC with alpha", prores422 = "ProRes 422"
        public var id: String { rawValue }
        /// Whether this device actually has an encoder for the codec (e.g. ProRes is missing on many iPhones and in the Simulator).
        public var isSupported: Bool { Self.supported.contains(self) }
        private static let supported: Set<Codec> = Set(allCases.filter { codec in
            let type: CMVideoCodecType = switch codec {
            case .h264: kCMVideoCodecType_H264
            case .hevc: kCMVideoCodecType_HEVC
            case .hevcAlpha: kCMVideoCodecType_HEVCWithAlpha
            case .prores422: kCMVideoCodecType_AppleProRes422
            }
            var session: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: 1280, height: 720, codecType: type, encoderSpecification: nil,
                imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            guard status == noErr, let session else { return false }
            VTCompressionSessionInvalidate(session)
            return true
        })
        var av: AVVideoCodecType {
            switch self { case .h264: .h264; case .hevc: .hevc; case .hevcAlpha: .hevcWithAlpha; case .prores422: .proRes422 }
        }
    }
    public enum Container: String, CaseIterable, Sendable, Identifiable {
        case mp4 = "MP4", mov = "MOV"
        public var id: String { rawValue }
        public var fileExtension: String { rawValue.lowercased() }
        var type: AVFileType { self == .mp4 ? .mp4 : .mov }
    }
    public enum AudioCodec: String, CaseIterable, Sendable, Identifiable {
        case aac = "AAC", pcm = "PCM"
        public var id: String { rawValue }
    }
    public var width: Int, height: Int
    public var frameRate: FrameRate
    public var codec = Codec.h264
    public var container = Container.mp4
    public var audio = AudioCodec.aac
    public init(width: Int, height: Int, frameRate: FrameRate) { self.width = width; self.height = height; self.frameRate = frameRate }

    /// Problems that would make AVAssetWriter reject this combination.
    public var validationError: String? {
        if !codec.isSupported { return "\(codec.rawValue) encoding isn't available on this device." }
        if width < 16 || height < 16 || width % 2 != 0 || height % 2 != 0 { return "Width and height must be even and at least 16 px." }
        if container == .mp4 && (codec == .prores422 || codec == .hevcAlpha) { return "\(codec.rawValue) requires the MOV container." }
        if container == .mp4 && audio == .pcm { return "PCM audio requires the MOV container." }
        return nil
    }
    var videoSettings: [String: Any] {
        var s: [String: Any] = [AVVideoCodecKey: codec.av, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if codec == .h264 || codec == .hevc {
            let bpp = codec == .h264 ? 0.14 : 0.09
            s[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(Double(width * height) * frameRate.fps * bpp)]
        }
        return s
    }
    func audioSettings(sampleRate: Int) -> [String: Any] {
        audio == .aac
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
               AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    }
}

public enum Exporter {
    public static func export(_ project: Project, packageURL: URL, to destination: URL, settings: ExportSettings,
                              progress: @escaping @Sendable (Double) -> Void) async throws {
        if let e = settings.validationError { throw RenderError(e) }
        guard project.duration > .zero else { throw RenderError("The timeline is empty. Add a clip before exporting.") }
        var project = project
        if settings.codec == .hevcAlpha { project.settings.background = .clear }
        let built = try await CompositionBuilder.build(project, packageURL: packageURL,
                                                       size: CGSize(width: settings.width, height: settings.height), frameRate: settings.frameRate)
        if let w = built.warnings.first { throw RenderError(w) }

        let reader = try AVAssetReader(asset: built.composition)
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: try await built.composition.loadTracks(withMediaType: .video),
                                                       videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        vOut.videoComposition = built.videoComposition
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)
        let audioTracks = try await built.composition.loadTracks(withMediaType: .audio)
        var aOut: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: project.settings.sampleRate, AVNumberOfChannelsKey: 2])
            o.audioMix = built.audioMix
            o.audioTimePitchAlgorithm = .spectral
            reader.add(o)
            aOut = o
        }

        // Write beside the destination and move into place, so a failed or cancelled export leaves nothing behind.
        let tmp = URL.temporaryDirectory.appending(path: "velora-export-\(UUID().uuidString).\(settings.container.fileExtension)")
        let writer = try AVAssetWriter(outputURL: tmp, fileType: settings.container.type)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: settings.videoSettings)
        vIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(vIn) else { throw RenderError("This device can't encode \(settings.codec.rawValue) at \(settings.width)×\(settings.height).") }
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: settings.audioSettings(sampleRate: project.settings.sampleRate))
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            aIn = i
        }
        guard reader.startReading() else { throw reader.error ?? RenderError("Could not read the timeline.") }
        guard writer.startWriting() else { throw writer.error ?? RenderError("Could not start the encoder.") }
        writer.startSession(atSourceTime: .zero)
        let total = project.duration.seconds

        do {
            let vi = SendableBox(vIn), vo = SendableBox(vOut), ai = SendableBox(aIn), ao = SendableBox(aOut), wr = SendableBox(writer)
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await pump(vo.value, into: vi.value, writer: wr.value) { progress(min(0.999, $0.seconds / total)) }
                }
                if aIn != nil {
                    group.addTask { try await pump(ao.value!, into: ai.value!, writer: wr.value) { _ in } }
                }
                try await group.waitForAll()
            }
            if reader.status == .failed { throw reader.error ?? RenderError("Rendering failed.") }
            writer.endSession(atSourceTime: project.duration)
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? RenderError("The encoder did not finish.") }
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: destination)
            }
            progress(1)
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, writer: AVAssetWriter, tick: (CMTime) -> Void) async throws {
        while true {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                if writer.status == .failed { throw writer.error ?? RenderError("The encoder failed.") }
                try await Task.sleep(for: .milliseconds(3))
            }
            guard let sb = output.copyNextSampleBuffer() else { break }
            guard input.append(sb) else { throw writer.error ?? RenderError("The encoder rejected a frame.") }
            tick(CMSampleBufferGetPresentationTimeStamp(sb))
        }
        input.markAsFinished()
    }
}

extension Exporter {
    /// Renders the full audio mix at 48 kHz for loudness measurement.
    public static func measurementFile(_ project: Project, packageURL: URL) async throws -> URL {
        let built = try await CompositionBuilder.build(project, packageURL: packageURL)
        let tracks = try await built.composition.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw RenderError("There's no audible audio on the timeline.") }
        let url = URL.temporaryDirectory.appending(path: "velora-loudness-\(UUID().uuidString).m4a")
        guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetAppleM4A) else { throw RenderError("Could not render the audio mix.") }
        session.audioMix = built.audioMix
        try await session.export(to: url, as: .m4a)
        return url
    }
}
