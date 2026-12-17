import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import VeloraCore

/// A 16x16 black clip used as the timeline's frame clock. Generated once into the caches directory.
enum BlankVideo {
    static func url() async throws -> URL {
        let url = URL.cachesDirectory.appending(path: "velora-blank-v1.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let tmp = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        try await MovieWriter.write(to: tmp, size: CGSize(width: 16, height: 16), fps: 30, frames: 30) { _, ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        try? FileManager.default.moveItem(at: tmp, to: url)
        return url
    }
}

/// Writes a silent H.264 movie from a Core Graphics drawing closure. Used for the blank track, demo footage and tests.
public enum MovieWriter {
    public static func write(to url: URL, size: CGSize, fps: Int32, frames: Int, draw: @Sendable (Int, CGContext) -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2], AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RenderError("Could not start writing \(url.lastPathComponent).") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? RenderError("Writer failed.") }
                try await Task.sleep(for: .milliseconds(4))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &pb)
            guard let pb else { throw RenderError("Could not allocate a frame.") }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                draw(i, ctx)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: Int64(i), timescale: fps))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: fps))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RenderError("Writer did not complete.") }
    }
}

/// Produces (and caches) a time-reversed copy of a media file. Video is decoded in short chunks from the end,
/// so memory stays bounded regardless of clip length.
enum ReverseRenderer {
    static func reversed(_ source: URL, packageURL: URL) async throws -> URL {
        let dir = packageURL.appending(path: "Cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "reversed-" + source.deletingPathExtension().lastPathComponent + ".mov")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let tmp = dir.appending(path: "partial-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mov)
        var vIn: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?
        let vTrack = try await asset.loadTracks(withMediaType: .video).first
        if let vTrack {
            let (size, pref) = try await vTrack.load(.naturalSize, .preferredTransform)
            var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height]
            if let fd = try await vTrack.load(.formatDescriptions).first {
                func ext(_ k: CFString) -> String? { CMFormatDescriptionGetExtension(fd, extensionKey: k) as? String }
                if let p = ext(kCMFormatDescriptionExtension_ColorPrimaries), let t = ext(kCMFormatDescriptionExtension_TransferFunction), let m = ext(kCMFormatDescriptionExtension_YCbCrMatrix) {
                    settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m]
                }
            }
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            i.transform = pref
            i.expectsMediaDataInRealTime = false
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
            writer.add(i)
            vIn = i
        }
        var aIn: AVAssetWriterInput?
        let audio = try? await AudioDecoder.decode(source)
        if let audio, audio.frameLength > 0 {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: audio.format.sampleRate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            writer.add(i)
            aIn = i
        }
        guard writer.startWriting() else { throw writer.error ?? RenderError("Could not prepare reverse playback.") }
        writer.startSession(atSourceTime: .zero)

        // Both inputs are fed concurrently; AVAssetWriter throttles whichever runs ahead.
        let vi = SendableBox(vIn), ad = SendableBox(adaptor), ai = SendableBox(aIn), au = SendableBox(audio), vt = SendableBox(vTrack), assetBox = SendableBox(asset)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                guard let input = vi.value, let adaptor = ad.value, let track = vt.value else { return }
                let chunk = CMTime(value: 1, timescale: 2)
                var end = duration
                var last = CMTime.invalid
                while end > .zero {
                    try Task.checkCancellation()
                    let start = max(.zero, end - chunk)
                    let reader = try AVAssetReader(asset: assetBox.value)
                    reader.timeRange = CMTimeRange(start: start, end: end)
                    let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
                    reader.add(o)
                    guard reader.startReading() else { throw reader.error ?? RenderError("Could not read source for reversing.") }
                    var frames: [(CMTime, CVPixelBuffer)] = []
                    while let sb = o.copyNextSampleBuffer() {
                        let t = CMSampleBufferGetPresentationTimeStamp(sb)
                        if let pb = CMSampleBufferGetImageBuffer(sb), t >= start, t < end { frames.append((t, pb)) }
                    }
                    for (t, pb) in frames.sorted(by: { $0.0 > $1.0 }) {
                        var pts = max(.zero, duration - t)
                        if last.isValid && pts <= last { pts = last + CMTime(value: 1, timescale: 6000) }
                        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(3)) }
                        adaptor.append(pb, withPresentationTime: pts)
                        last = pts
                    }
                    end = start
                }
                input.markAsFinished()
            }
            group.addTask {
                guard let input = ai.value, let buf = au.value, let ch = buf.floatChannelData else { return }
                let total = Int(buf.frameLength), sr = buf.format.sampleRate
                var pos = 0
                while pos < total {
                    let n = min(8192, total - pos)
                    var data = [Float](repeating: 0, count: n * 2)
                    for i in 0..<n {
                        let s = total - 1 - (pos + i)
                        data[i * 2] = ch[0][s]
                        data[i * 2 + 1] = ch[min(1, Int(buf.format.channelCount) - 1)][s]
                    }
                    let sb = try AudioDecoder.sampleBuffer(interleavedStereo: data, sampleRate: sr, at: CMTime(value: Int64(pos), timescale: Int32(sr)))
                    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(3)) }
                    input.append(sb)
                    pos += n
                }
                input.markAsFinished()
            }
            try await group.waitForAll()
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RenderError("Reverse render failed.") }
        try FileManager.default.moveItem(at: tmp, to: out)
        return out
    }
}
