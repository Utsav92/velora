import AVFoundation
import Foundation
import Testing
import VeloraCore
@testable import VeloraEngine

/// Consecutive clips from different files that share a resolution but not H.264 parameter sets.
/// On iOS, putting both in one AVComposition track makes the second decode with the first one's session.
@Suite struct MixedSourceTests {
    static func movie(_ url: URL, gray: UInt8, profile: String, entropy: String?) async throws {
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var compression: [String: Any] = [AVVideoProfileLevelKey: profile]
        if let entropy { compression[AVVideoH264EntropyModeKey] = entropy }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360, AVVideoCompressionPropertiesKey: compression])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        w.add(input)
        #expect(w.startWriting())
        w.startSession(atSourceTime: .zero)
        for f in 0..<120 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            // Fine checkerboard around `gray`: flat frames can survive a wrong decode, texture can't.
            let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pb!)
            for y in 0..<360 { for x in 0..<640 {
                let v = UInt8(Int(gray) + (((x + f * 3) / 8 + y / 8) % 2 == 0 ? 40 : -40))
                base[y * row + x * 4] = v; base[y * row + x * 4 + 1] = v; base[y * row + x * 4 + 2] = v; base[y * row + x * 4 + 3] = 255
            } }
            CVPixelBufferUnlockBaseAddress(pb!, [])
            #expect(ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30)))
        }
        input.markAsFinished()
        await w.finishWriting()
    }

    @Test func sameSizeDifferentEncodingBackToBack() async throws {
        let dir = URL.temporaryDirectory.appending(path: "velora-mixed-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Self.movie(dir.appending(path: "a.mp4"), gray: 60, profile: AVVideoProfileLevelH264HighAutoLevel, entropy: AVVideoH264EntropyModeCAVLC)
        try await Self.movie(dir.appending(path: "b.mp4"), gray: 200, profile: AVVideoProfileLevelH264HighAutoLevel, entropy: AVVideoH264EntropyModeCABAC)
        let repo = FileProjectRepository(root: dir)
        var p = Project(name: "mixed", settings: ProjectSettings(width: 640, height: 360))
        let pkg = try await repo.create(p)
        let a = try await repo.importMedia(dir.appending(path: "a.mp4"), into: pkg)
        let b = try await repo.importMedia(dir.appending(path: "b.mp4"), into: pkg)
        var v = Track(kind: .video, name: "V1")
        v.clips = [Clip(kind: .video, name: "a", mediaID: a.id, start: .zero, duration: .s(2), sourceStart: .s(1)),
                   Clip(kind: .video, name: "b", mediaID: b.id, start: .s(2), duration: .s(2), sourceStart: .s(1))]
        p.media = [a, b]; p.tracks = [v]
        let out = dir.appending(path: "out.mp4")
        try await Exporter.export(p, packageURL: pkg, to: out, settings: ExportSettings(width: 640, height: 360, frameRate: .f30)) { _ in }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        for (t, expected) in [(1.0, 60), (2.5, 200), (3.5, 200)] {
            let img = try await g.image(at: .s(t)).image
            var all = [UInt8](repeating: 0, count: 640 * 360 * 4)
            let ctx = CGContext(data: &all, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 640 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 640, height: 360))
            let mean = stride(from: 1, to: all.count, by: 4).reduce(0) { $0 + Int(all[$1]) } / (640 * 360)
            #expect(abs(mean - expected) < 30, "at \(t)s expected mean gray \(expected), got \(mean)")
        }
    }
}
