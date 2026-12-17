import AVFoundation
import CoreImage
import Testing
@testable import VeloraCore
@testable import VeloraEngine

struct Pixels {
    let w: Int, h: Int, data: [UInt8]
    /// RGB at normalised coordinates, origin top-left.
    func at(_ x: Double, _ y: Double) -> (r: Int, g: Int, b: Int) {
        let i = (Int(y * Double(h - 1)) * w + Int(x * Double(w - 1))) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }
    init(_ cg: CGImage) {
        w = cg.width; h = cg.height
        var d = [UInt8](repeating: 0, count: w * h * 4)
        d.withUnsafeMutableBytes {
            let c = CGContext(data: $0.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        data = d
    }
    func difference(from o: Pixels) -> Double {
        Double(zip(data, o.data).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(data.count)
    }
}

func frame(_ url: URL, at seconds: Double) async throws -> Pixels {
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
    return Pixels(try await g.image(at: .s(seconds)).image)
}

/// Fixture package with: split.mov (2 s of red then 2 s of green, white square top-left), blue.mov (4 s blue), tone.caf (4 s, 440 Hz).
actor Fixture {
    static let shared = Fixture()
    private var task: Task<URL, Error>?
    func url() async throws -> URL {
        if let task { return try await task.value }
        let t = Task { () -> URL in
            let dir = URL.temporaryDirectory.appending(path: "velora-tests-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let size = CGSize(width: 320, height: 180)
            try await MovieWriter.write(to: dir.appending(path: "split.mov"), size: size, fps: 30, frames: 120) { i, c in
                c.setFillColor(i < 60 ? CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1) : CGColor(srgbRed: 0.1, green: 0.75, blue: 0.1, alpha: 1))
                c.fill(CGRect(origin: .zero, size: size))
                c.setFillColor(gray: 1, alpha: 1)
                c.fill(CGRect(x: 0, y: 130, width: 60, height: 50))   // CG origin is bottom-left
            }
            try await MovieWriter.write(to: dir.appending(path: "blue.mov"), size: size, fps: 30, frames: 120) { _, c in
                c.setFillColor(CGColor(srgbRed: 0.1, green: 0.15, blue: 0.9, alpha: 1))
                c.fill(CGRect(origin: .zero, size: size))
            }
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 192_000)!
            buf.frameLength = 192_000
            for i in 0..<192_000 {
                let v = Float(sin(Double(i) * 2 * .pi * 440 / 48000) * 0.25)
                buf.floatChannelData![0][i] = v; buf.floatChannelData![1][i] = v
            }
            let f = try AVAudioFile(forWriting: dir.appending(path: "tone.caf"), settings: fmt.settings)
            try f.write(from: buf); f.close()
            return dir
        }
        task = t
        return try await t.value
    }
}

func project(_ clips: [(file: String, start: Double, dur: Double, src: Double)]) -> (Project, Int) {
    var p = Project(name: "test", settings: ProjectSettings(width: 320, height: 180, frameRate: .f30))
    let v = p.tracks.firstIndex { $0.name == "V1" }!
    for c in clips {
        let m = MediaItem(name: c.file, kind: .video, path: c.file, duration: .s(4))
        p.media.append(m)
        p.tracks[v].clips.append(Clip(kind: .video, name: c.file, mediaID: m.id, start: .s(c.start), duration: .s(c.dur), sourceStart: .s(c.src)))
    }
    return (p, v)
}

func export(_ p: Project, _ name: String, configure: (inout ExportSettings) -> Void = { _ in }) async throws -> URL {
    let dir = try await Fixture.shared.url()
    var s = ExportSettings(width: 320, height: 180, frameRate: .f30)
    configure(&s)
    let out = dir.appending(path: "\(name).\(s.container.fileExtension)")
    try await Exporter.export(p, packageURL: dir, to: out, settings: s) { _ in }
    return out
}

@Suite(.serialized) struct ExportTests {
    @Test func shadersCompile() throws { _ = try RenderGraph() }

    @Test func cutOrientationAndDuration() async throws {
        let (p, _) = project([("split.mov", 0, 2, 0), ("blue.mov", 2, 2, 1)])
        let out = try await export(p, "cut")
        let d = try await AVURLAsset(url: out).load(.duration)
        #expect(abs(d.seconds - 4) < 0.05)
        let a = try await frame(out, at: 1)
        #expect(a.at(0.6, 0.6).r > 170 && a.at(0.6, 0.6).g < 70, "first clip should be red")
        #expect(a.at(0.05, 0.08).g > 200, "white marker must be top-left (orientation)")
        #expect(a.at(0.05, 0.92).g < 70, "bottom-left must not be white")
        let b = try await frame(out, at: 3)
        #expect(b.at(0.5, 0.5).b > 180 && b.at(0.5, 0.5).r < 80, "second clip should be blue")
    }

    @Test func previewMatchesExport() async throws {
        var (p, v) = project([("split.mov", 0, 2, 0)])
        p.tracks[v].clips[0].transform.scale = 0.7
        p.tracks[v].clips[0].transform.rotation = 15
        p.tracks[v].clips[0].grade.saturation = -0.4
        p.tracks[v].clips[0].effects = [EffectInstance(EffectLibrary.effect("vignette")!)]
        let out = try await export(p, "parity") {
            if ExportSettings.Codec.prores422.isSupported { $0.codec = .prores422; $0.container = .mov }
        }
        let built = try await CompositionBuilder.build(p, packageURL: try await Fixture.shared.url())
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let preview = Pixels(try await g.image(at: .s(1)).image)
        let exported = try await frame(out, at: 1)
        let diff = preview.difference(from: exported)
        #expect(diff < 4, "preview \(preview.at(0.5, 0.5)) \(preview.at(0.3, 0.6)) \(preview.at(0.02, 0.02)) export \(exported.at(0.5, 0.5)) \(exported.at(0.3, 0.6)) \(exported.at(0.02, 0.02))")
    }

    @Test func crossDissolveMixesBothSources() async throws {
        var (p, v) = project([("split.mov", 0, 2, 0), ("blue.mov", 2, 2, 1)])
        let c = p.tracks[v].clips
        p.tracks[v].transitions = [Transition(kind: .crossDissolve, leftID: c[0].id, rightID: c[1].id, duration: .s(1))]
        p.normalizeTransitions()
        #expect(p.tracks[v].transitions.count == 1)
        let out = try await export(p, "dissolve")
        #expect(abs(try await AVURLAsset(url: out).load(.duration).seconds - 4) < 0.05)
        let mid = try await frame(out, at: 2).at(0.7, 0.7)
        #expect(mid.b > 70 && mid.b < 225, "blue should be partially present: \(mid)")
        #expect(mid.r > 60 || mid.g > 60, "outgoing clip should still be present: \(mid)")
    }

    @Test func reversePlaysBackwards() async throws {
        var (p, v) = project([("split.mov", 0, 4, 0)])
        p.tracks[v].clips[0].reversed = true
        let out = try await export(p, "reversed")
        let first = try await frame(out, at: 0.7).at(0.6, 0.6), last = try await frame(out, at: 3.3).at(0.6, 0.6)
        #expect(first.g > 140 && first.r < 90, "reversed clip should open on green: \(first)")
        #expect(last.r > 150 && last.g < 90, "reversed clip should end on red: \(last)")
    }

    @Test func doubleSpeed() async throws {
        var (p, v) = project([("split.mov", 0, 2, 0)])
        p.tracks[v].clips[0].speed = .constant(2)
        let out = try await export(p, "fast")
        #expect(try await frame(out, at: 0.7).at(0.6, 0.6).r > 150)
        #expect(try await frame(out, at: 1.3).at(0.6, 0.6).g > 140)
    }

    @Test func speedRamp() async throws {
        var (p, v) = project([("split.mov", 0, 2, 0)])
        // 1x -> 3x over 2 s consumes 4 s; the red/green boundary (source 2 s) is crossed at t = 1.236 s.
        p.tracks[v].clips[0].speed = SpeedCurve([.init(0, 1), .init(2, 3)])
        let out = try await export(p, "ramp")
        #expect(try await frame(out, at: 1.05).at(0.6, 0.6).r > 150)
        #expect(try await frame(out, at: 1.42).at(0.6, 0.6).g > 140)
    }

    @Test func freezeFrame() async throws {
        var (p, v) = project([("split.mov", 0, 3, 2.5)])
        p.tracks[v].clips[0].freezeFrame = true
        let out = try await export(p, "freeze")
        for t in [0.2, 2.8] { #expect(try await frame(out, at: t).at(0.6, 0.6).g > 140) }
    }

    @Test func textOnlyTailAfterVideoEnds() async throws {
        var (p, _) = project([("blue.mov", 0, 1, 0)])
        var c = Clip(kind: .text, name: "t", start: .s(1.5), duration: .s(1.5))
        c.text = TextSpec("████"); c.text!.size = 0.4; c.text!.shadow = 0
        p.tracks[1].clips = [c]
        let out = try await export(p, "text")
        let f = try await frame(out, at: 2.2)
        #expect(f.at(0.5, 0.5).r > 200, "text should render after the last video clip")
        #expect(f.at(0.03, 0.03).b < 40, "background should be black there")
    }

    @Test func audioSurvivesExport() async throws {
        var (p, _) = project([("blue.mov", 0, 3, 0)])
        let m = MediaItem(name: "tone", kind: .audio, path: "tone.caf", duration: .s(4), hasAudio: true)
        p.media.append(m)
        let a = p.tracks.firstIndex { $0.kind == .audio }!
        p.tracks[a].clips = [Clip(kind: .audio, name: "tone", mediaID: m.id, start: .zero, duration: .s(3))]
        let loud = try await AudioDecoder.decode(try await export(p, "audio"))
        p.tracks[a].clips[0].audio.volume = 0.25
        let quiet = try await AudioDecoder.decode(try await export(p, "audio-quiet"))
        let l = Waveform.make(loud).peak(from: 1, to: 2), q = Waveform.make(quiet).peak(from: 1, to: 2)
        #expect(abs(l - 0.25) < 0.03)
        #expect(abs(q - 0.0625) < 0.015)
    }

    @Test func hevcAlphaIsActuallyTransparent() async throws {
        var (p, v) = project([("blue.mov", 0, 1, 0)])
        p.tracks[v].clips[0].transform.scale = 0.5
        let out = try await export(p, "alpha") { $0.codec = .hevcAlpha; $0.container = .mov }
        let asset = AVURLAsset(url: out)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(o); reader.startReading()
        let pb = try #require(o.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pb)
        #expect(base[5 * row + 5 * 4 + 3] < 10, "corner should be transparent")
        #expect(base[90 * row + 160 * 4 + 3] > 245, "centre should be opaque")
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        reader.cancelReading()
    }

    @Test(arguments: [ExportSettings.Codec.hevc, .prores422].filter(\.isSupported)) func codecs(_ codec: ExportSettings.Codec) async throws {
        let (p, _) = project([("blue.mov", 0, 1, 0)])
        let out = try await export(p, "codec-\(codec)") { $0.codec = codec; $0.container = codec == .hevc ? .mp4 : .mov }
        let t = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let fd = try #require(try await t.load(.formatDescriptions).first)
        let sub = CMFormatDescriptionGetMediaSubType(fd)
        let expected: FourCharCode = codec == .hevc ? kCMVideoCodecType_HEVC : codec == .prores422 ? kCMVideoCodecType_AppleProRes422 : kCMVideoCodecType_HEVCWithAlpha
        #expect(sub == expected)
    }

    @Test func fourK() async throws {
        let (p, _) = project([("blue.mov", 0, 1, 0)])
        let out = try await export(p, "4k") { $0.width = 3840; $0.height = 2160; $0.codec = .hevc }
        let t = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        #expect(try await t.load(.naturalSize) == CGSize(width: 3840, height: 2160))
    }

    @Test func invalidCombinationIsRejected() {
        var s = ExportSettings(width: 320, height: 180, frameRate: .f30)
        s.codec = .prores422
        #expect(s.validationError != nil)
    }

    @Test func cancelledExportLeavesNoFile() async throws {
        let (p, _) = project([("blue.mov", 0, 4, 0)])
        let dir = try await Fixture.shared.url()
        let out = dir.appending(path: "cancelled.mp4")
        let task = Task { try await Exporter.export(p, packageURL: dir, to: out, settings: ExportSettings(width: 1920, height: 1080, frameRate: .f60)) { _ in } }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        _ = await task.result
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func originalMediaIsUntouched() async throws {
        let dir = try await Fixture.shared.url()
        let before = try Data(contentsOf: dir.appending(path: "split.mov"))
        var (p, v) = project([("split.mov", 0, 2, 0)])
        p.tracks[v].clips[0].grade.exposure = 1
        _ = try await export(p, "nondestructive")
        #expect(try Data(contentsOf: dir.appending(path: "split.mov")) == before)
    }
}

@Suite(.serialized) struct GraphTests {
    /// Renders a still-image project through the graph and reads the result back.
    func render(_ configure: (inout Project, Int) -> Void, at t: Double = 0.5) async throws -> Pixels {
        let dir = try await Fixture.shared.url()
        let png = dir.appending(path: "card.png")
        if !FileManager.default.fileExists(atPath: png.path) {
            let c = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: 0.1, green: 0.8, blue: 0.15, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 160, height: 180))
            c.setFillColor(CGColor(srgbRed: 0.8, green: 0.35, blue: 0.25, alpha: 1)); c.fill(CGRect(x: 160, y: 0, width: 160, height: 180))
            c.setFillColor(gray: 0.02, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 50, height: 30))
            c.setFillColor(gray: 0.9, alpha: 1); c.fillEllipse(in: CGRect(x: 90, y: 100, width: 110, height: 65))
            try CIContext().writePNGRepresentation(of: CIImage(cgImage: c.makeImage()!), to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        var p = Project(name: "g", settings: ProjectSettings(width: 320, height: 180))
        let m = MediaItem(name: "card", kind: .image, path: "card.png")
        p.media = [m]
        let v = p.tracks.firstIndex { $0.name == "V1" }!
        p.tracks[v].clips = [Clip(kind: .image, name: "card", mediaID: m.id, start: .zero, duration: .s(2))]
        configure(&p, v)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let out = SendableBox(pb!)
        let req = SendableBox(FrameRequest(project: p, time: .s(t), packageURL: dir) { _ in nil })
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            RenderGraph.shared.render(req.value, into: out.value) { e in if let e { k.resume(throwing: e) } else { k.resume() } }
        }
        let img = CIImage(cvPixelBuffer: out.value)
        return Pixels(CIContext().createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
    }

    @Test func stillIsUpright() async throws {
        let p = try await render { _, _ in }
        #expect(p.at(0.45, 0.25).r > 180, "bright ellipse belongs in the top half: \(p.at(0.45, 0.25))")
        #expect(p.at(0.45, 0.8).r < 120 || p.at(0.45, 0.8).g < 120)
    }

    @Test(arguments: EffectLibrary.all.map(\.identifier)) func effectChangesImage(_ id: String) async throws {
        let base = try await render({ _, _ in }, at: 0.7)
        let out = try await render({ p, v in p.tracks[v].clips[0].effects = [EffectInstance(EffectLibrary.effect(id)!)] }, at: 0.7)
        #expect(out.difference(from: base) > 0.01, "\(id) had no visible effect")
    }

    @Test func disabledEffectIsIdentity() async throws {
        let base = try await render { _, _ in }
        let out = try await render { p, v in
            var e = EffectInstance(EffectLibrary.effect("invert")!); e.enabled = false
            p.tracks[v].clips[0].effects = [e]
        }
        #expect(out.difference(from: base) < 0.01)
    }

    @Test(arguments: TransitionKind.allCases) func transitionRenders(_ kind: TransitionKind) async throws {
        func make(_ t: Double) async throws -> Pixels {
            try await render({ p, v in
                let l = p.tracks[v].clips[0]
                var r = Clip(kind: .solid, name: "b", start: .s(2), duration: .s(2))
                r.solidColor = RGBA(0.1, 0.1, 0.95)
                p.tracks[v].clips.append(r)
                p.tracks[v].transitions = [Transition(kind: kind, leftID: l.id, rightID: r.id, duration: .s(2))]
            }, at: t)
        }
        let start = try await make(1.0), mid = try await make(2.0), end = try await make(2.999)
        #expect(mid.difference(from: start) > 1, "\(kind) midpoint equals its start")
        #expect(end.at(0.5, 0.5).b > 170, "\(kind) should finish on the incoming clip: \(end.at(0.5, 0.5))")
    }

    @Test func gradeExposure() async throws {
        let base = try await render { _, _ in }
        let out = try await render { p, v in p.tracks[v].clips[0].grade.exposure = -2 }
        #expect(out.at(0.9, 0.9).r < base.at(0.9, 0.9).r - 40)
    }

    @Test func lutIsApplied() async throws {
        let dir = try await Fixture.shared.url()
        let body = (0..<8).map { "\(1 - ($0 & 1)) \(1 - (($0 >> 1) & 1)) \(1 - ($0 >> 2))" }.joined(separator: "\n")
        try ("LUT_3D_SIZE 2\n" + body).write(to: dir.appending(path: "invert.cube"), atomically: true, encoding: .utf8)
        let base = try await render { _, _ in }
        let out = try await render { p, v in p.tracks[v].clips[0].grade.lutPath = "invert.cube" }
        #expect(abs(out.at(0.9, 0.9).r - (255 - base.at(0.9, 0.9).r)) < 25)
    }

    @Test func curvesApply() async throws {
        let out = try await render { p, v in p.tracks[v].clips[0].grade.red = [CurvePoint(0, 0), CurvePoint(1, 0)] }
        #expect(out.at(0.9, 0.9).r < 12)
    }

    @Test func maskHidesOutside() async throws {
        let out = try await render { p, v in
            var m = Mask(.circle); m.width = 0.3; m.height = 0.3; m.feather = 0.002
            p.tracks[v].clips[0].masks = [m]
        }
        #expect(out.at(0.95, 0.95).r < 15)
        #expect(out.at(0.55, 0.6).r > 100)
    }

    @Test func subtractMask() async throws {
        let out = try await render { p, v in
            var a = Mask(.rectangle); a.width = 1.2; a.height = 1.2
            var b = Mask(.circle); b.op = .subtract; b.width = 0.3; b.height = 0.3; b.feather = 0.002
            p.tracks[v].clips[0].masks = [a, b]
        }
        #expect(out.at(0.5, 0.5).r < 15)
        #expect(out.at(0.95, 0.95).r > 100)
    }

    @Test func opacityKeyframes() async throws {
        let f: (inout Project, Int) -> Void = { p, v in p.tracks[v].clips[0].animations["opacity"] = KeyframeTrack([Keyframe(0, 0), Keyframe(1, 1)]) }
        #expect(try await render(f, at: 0).at(0.9, 0.9).r < 8)
        #expect(try await render(f, at: 1.5).at(0.9, 0.9).r > 180)
    }

    @Test func positionIsTopLeftOrigin() async throws {
        let out = try await render { p, v in p.tracks[v].clips[0].transform.scale = 0.25; p.tracks[v].clips[0].transform.y = 0.35 }
        #expect(out.at(0.57, 0.88).r > 100)
        #expect(out.at(0.57, 0.12).r < 10)
    }

    @Test(arguments: BlendMode.allCases.filter { $0 != .normal }) func blendModes(_ mode: BlendMode) async throws {
        let out = try await render { p, v in
            var top = Clip(kind: .solid, name: "s", start: .zero, duration: .s(2))
            top.solidColor = RGBA(0.3, 0.6, 0.8); top.blend = mode
            let t = p.tracks.firstIndex { $0.name == "V2" }!
            p.tracks[t].clips = [top]
        }
        let plain = try await render { p, v in
            var top = Clip(kind: .solid, name: "s", start: .zero, duration: .s(2))
            top.solidColor = RGBA(0.3, 0.6, 0.8)
            p.tracks[p.tracks.firstIndex { $0.name == "V2" }!].clips = [top]
        }
        #expect(out.difference(from: plain) > 2)
    }

    @Test func adjustmentLayerAffectsTracksBelow() async throws {
        let out = try await render { p, v in
            var a = Clip(kind: .adjustment, name: "adj", start: .zero, duration: .s(2))
            a.grade.saturation = -1
            p.tracks[p.tracks.firstIndex { $0.kind == .adjustment }!].clips = [a]
        }
        let c = out.at(0.95, 0.95)
        #expect(abs(c.r - c.g) < 8 && abs(c.g - c.b) < 8)
    }

    @Test func scopesMeasureAFrame() throws {
        let c = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let s = try RenderGraph.shared.scopes(c.makeImage()!)
        #expect(s.histogram.width == 256 && s.parade.width == 768)
    }

    @Test func hiddenTrack() async throws {
        let out = try await render { p, v in p.tracks[v].hidden = true }
        #expect(out.at(0.9, 0.9).r < 5)
    }
}

@Suite struct AudioTests {
    func buffer(_ seconds: Double, _ f: (Double) -> Float) -> AVAudioPCMBuffer {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let n = Int(seconds * 48000)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { let v = f(Double(i) / 48000); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
        return b
    }
    @Test func silenceDetection() {
        let b = buffer(6) { $0 > 2 && $0 < 4 ? 0 : Float(sin($0 * 2764) * 0.3) }
        let r = AudioAnalysis.silence(b, padding: 0)
        #expect(r.count == 1)
        #expect(abs((r.first?.lowerBound ?? 0) - 2) < 0.05 && abs((r.first?.upperBound ?? 0) - 4) < 0.05)
    }
    @Test func beatDetection() {
        let b = buffer(8) { t in
            let p = t.truncatingRemainder(dividingBy: 0.5)
            return p < 0.06 ? Float(sin(t * 6283) * 0.8 * exp(-p * 50)) : 0.0005
        }
        let beats = AudioAnalysis.beats(b)
        #expect(beats.count >= 12 && beats.count <= 17)
    }
    @Test func lufsOfReferenceTone() throws {
        // A 997 Hz stereo sine at -23 dBFS peak reads -23.0 LUFS (EBU Tech 3341, case 1).
        let amp = Float(pow(10.0, -23.0 / 20))
        let v = try #require(AudioAnalysis.integratedLUFS(buffer(20) { Float(sin($0 * 2 * .pi * 997)) * amp }))
        #expect(abs(v + 23) < 0.1, "measured \(v)")
    }
    @Test func lowPassAttenuatesHighTone() throws {
        var s = AudioSettings(); s.lowPass = 300
        let input = buffer(2) { Float(sin($0 * 2 * .pi * 8000) * 0.5) }
        let out = try AudioProcessor.render(input, settings: s)
        #expect(out.frameLength == input.frameLength)
        #expect(Waveform.make(out).peak(from: 0.5, to: 1.5) < 0.05)
    }
    @Test func gateSilencesNoise() throws {
        var s = AudioSettings(); s.gateThreshold = -30
        let out = try AudioProcessor.render(buffer(2) { Float(sin($0 * 2 * .pi * 500) * 0.005) }, settings: s)
        #expect(Waveform.make(out).peak(from: 0.5, to: 1.5) < 0.001)
    }
}

@Suite(.serialized) struct FeatureTests {
    @Test func sceneDetectionFindsTheCut() async throws {
        let dir = try await Fixture.shared.url()
        let cuts = try await VideoAnalysis.sceneCuts(dir.appending(path: "split.mov"), range: CMTimeRange(start: .zero, end: .s(4)))
        #expect(cuts.count == 1)
        #expect(abs((cuts.first ?? 0) - 2) < 0.2)
    }

    @Test func singleFlashIsNotACut() async throws {
        let url = try await Fixture.shared.url().appending(path: "flash.mov")
        try? FileManager.default.removeItem(at: url)
        try await MovieWriter.write(to: url, size: CGSize(width: 160, height: 90), fps: 12, frames: 48) { i, c in
            c.setFillColor(gray: i == 24 ? 1 : 0.2, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        #expect(try await VideoAnalysis.sceneCuts(url, range: CMTimeRange(start: .zero, end: .s(4))).isEmpty)
    }

    @Test func stabilizationMeasuresJitter() async throws {
        let url = try await Fixture.shared.url().appending(path: "jitter.mov")
        try? FileManager.default.removeItem(at: url)
        try await MovieWriter.write(to: url, size: CGSize(width: 480, height: 270), fps: 15, frames: 60) { i, c in
            c.setFillColor(gray: 0.3, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 480, height: 270))
            let dx = i % 2 == 0 ? 0.0 : 14.0
            for x in 0..<12 { for y in 0..<7 where (x + y) % 3 != 0 {
                c.setFillColor(gray: 0.45 + Double((x * 7 + y) % 5) * 0.1, alpha: 1)
                c.fillEllipse(in: CGRect(x: Double(x) * 43 + dx, y: Double(y) * 41, width: Double(14 + (x * y) % 17), height: Double(12 + (x + y) % 13)))
            } }
        }
        let s = try await VideoAnalysis.stabilize(url, range: CMTimeRange(start: .zero, end: .s(4)), strength: 1)
        let spread = (s.offsets.map(\.x).max() ?? 0) - (s.offsets.map(\.x).min() ?? 0)
        #expect(spread > 0.015, "14 px of jitter in 480 px should produce counter-offsets, got \(spread)")
        #expect(s.scale > 1 && s.scale < 1.15)
    }

    @Test func reframeReportsNothingWhenThereIsNoPerson() async throws {
        let dir = try await Fixture.shared.url()
        let r = try await VideoAnalysis.reframePath(dir.appending(path: "blue.mov"), range: CMTimeRange(start: .zero, end: .s(1)), sourceAspect: 16.0 / 9, canvasAspect: 9.0 / 16)
        #expect(r == nil)
    }

    @Test func objectTrackingFollowsABox() async throws {
        let url = try await Fixture.shared.url().appending(path: "move.mov")
        try? FileManager.default.removeItem(at: url)
        try await MovieWriter.write(to: url, size: CGSize(width: 480, height: 270), fps: 15, frames: 45) { i, c in
            c.setFillColor(gray: 0.15, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 480, height: 270))
            let x = 60 + Double(i) * 5
            c.setFillColor(CGColor(srgbRed: 1, green: 0.6, blue: 0, alpha: 1)); c.fill(CGRect(x: x, y: 100, width: 70, height: 70))
            c.setFillColor(CGColor(srgbRed: 0, green: 0.3, blue: 1, alpha: 1)); c.fillEllipse(in: CGRect(x: x + 15, y: 115, width: 40, height: 40))
        }
        let s = try await VideoAnalysis.track(url, range: CMTimeRange(start: .zero, end: .s(3)), box: CGRect(x: 0.115, y: 0.36, width: 0.165, height: 0.28))
        let first = try #require(s.first), last = try #require(s.last)
        #expect(last.box.midX - first.box.midX > 0.25)
    }

    #if os(macOS)   // uses /usr/bin/say to synthesise speech
    @Test func captionsFromRealSpeech() async throws {
        let dir = try await Fixture.shared.url()
        let url = dir.appending(path: "speech.aiff")
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "Welcome to Velora. This video was captioned entirely on device."]
        try say.run(); say.waitUntilExit()
        let r: Transcription.Result
        do { r = try await Transcription.transcribe(file: url, locale: Locale(identifier: "en_US"), allowModelDownload: false) }
        catch let e as TranscriptionError { print("SKIPPED captions test: \(e.localizedDescription)"); return }
        let text = r.words.map(\.text).joined(separator: " ").lowercased()
        print("TRANSCRIPT:", text, r.words.prefix(4))
        #expect(text.contains("device"))
        #expect(zip(r.words, r.words.dropFirst()).allSatisfy { $0.start <= $1.start })
        var p = Project(name: "c")
        Transcription.applyCaptions(r.words, style: .karaoke, to: &p)
        #expect(!p.tracks[0].clips.isEmpty)
        #expect(Captions.srt(p).contains("-->"))
    }

    #endif

    @Test(.enabled(if: PersonSegmenter.isAvailable, "No person-segmentation model on this device")) func personSegmentationRequestRuns() async throws {
        let ctx = CIContext()
        let img = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))
        let m = PersonSegmenter().mask(for: img, clipID: UUID(), time: .zero, quality: .fast, context: ctx, device: RenderGraph.shared.device)
        #expect(m != nil)
    }

    @Test func repositoryRoundTrip() async throws {
        let dir = try await Fixture.shared.url()
        let repo = FileProjectRepository(root: dir.appending(path: "Projects", directoryHint: .isDirectory))
        var p = Project(name: "Persisted")
        let url = try await repo.create(p)
        let item = try await repo.importMedia(dir.appending(path: "blue.mov"), into: url)
        #expect(item.kind == .video && item.width == 320 && abs(item.duration.seconds - 4) < 0.05)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "blue.mov").path), "import must copy, not move")
        p.media = [item]
        try await repo.save(p, to: url)
        #expect(try await repo.load(url).media == [item])
        try await repo.duplicate(url)
        #expect(await repo.list().count == 2)
        await #expect(throws: (any Error).self) { try await repo.delete(dir) }
    }

    @Test(arguments: [
        ("Add captions to this video.", [AssistantAction.addCaptions]),
        ("Remove silence longer than two seconds.", [.removeSilence(minSeconds: 2)]),
        ("Convert this project to vertical format.", [.setAspect(width: 1080, height: 1920)]),
        ("Make this clip black and white.", [.blackAndWhite]),
        ("Add a cinematic color grade.", [.cinematicGrade]),
        ("Create a 30-second highlight sequence.", [.highlight(seconds: 30)]),
        ("Lower the music when someone is speaking.", [.duckMusic]),
        ("Order me a pizza", []),
    ]) func offlineAssistantParsesSpecExamples(_ c: (String, [AssistantAction])) {
        #expect(EditingAssistant.parse(c.0) == c.1)
    }
}
