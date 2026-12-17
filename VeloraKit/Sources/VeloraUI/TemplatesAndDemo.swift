import AVFoundation
import CoreGraphics
import VeloraCore
import VeloraEngine

/// Built-in templates are generated in code: illustrated placeholder photos, text and transitions.
enum BuiltinTemplate: String, CaseIterable {
    case cinematic = "Cinematic", travel = "Travel", vlog = "Vlog", product = "Product showcase", realEstate = "Real estate", sports = "Sports"
    case education = "Education", social = "Social media", photography = "Photography", minimal = "Minimal", portfolio = "Portfolio", business = "Business"
    case documentary = "Documentary", wedding = "Wedding", birthday = "Birthday", food = "Food", fitness = "Fitness", musicVideo = "Music video"
    case gaming = "Gaming", fashion = "Fashion", nature = "Nature", tech = "Tech", podcast = "Podcast", holiday = "Holiday"

    var size: (Int, Int) {
        switch self {
        case .social, .vlog, .fitness, .fashion: (1080, 1920)
        case .photography: (1080, 1350)
        case .minimal, .food, .podcast: (1080, 1080)
        default: (1920, 1080)
        }
    }
    var clipSeconds: Double {
        switch self {
        case .sports, .social, .fitness, .gaming, .musicVideo: 1.5
        case .cinematic, .documentary, .realEstate, .wedding, .nature, .podcast: 4.5
        default: 3
        }
    }
    var transition: TransitionKind {
        switch self {
        case .cinematic: .fadeBlack
        case .travel: .whipPan
        case .vlog, .food: .smoothZoom
        case .product, .fashion: .wipe
        case .realEstate, .minimal, .documentary, .wedding, .nature, .podcast, .holiday: .crossDissolve
        case .sports, .gaming, .tech: .glitch
        case .education, .business: .pushLeft
        case .social, .birthday, .fitness, .musicVideo: .zoom
        case .photography: .defocus
        case .portfolio: .circle
        }
    }
    var art: (TemplateArt.Motif, [UInt32]) {
        switch self {
        case .cinematic: (.mountains, [0x0B1026, 0x5B3A8E, 0xF2A65A])
        case .travel: (.dunes, [0x3B1C32, 0xD9734E, 0xFFD39A])
        case .vlog: (.bokeh, [0x2A0E3F, 0xC2417A, 0xFFB38A])
        case .product: (.orbs, [0x0A1A2F, 0x2563EB, 0xA5D8FF])
        case .realEstate: (.house, [0x1D3344, 0xF4A340, 0xF7E7CE])
        case .sports: (.burst, [0x3A0508, 0xE11D48, 0xFDBA74])
        case .education: (.orbs, [0x0B2B26, 0x0F9D7A, 0xB8F2D9])
        case .social: (.bokeh, [0x1E1147, 0x7C3AED, 0xF0ABFC])
        case .photography: (.waves, [0x082F49, 0x0E7490, 0xFDE68A])
        case .minimal: (.dunes, [0x44403C, 0xA8A29E, 0xF5F5F4])
        case .portfolio: (.orbs, [0x1F1235, 0xDB2777, 0xFBCFE8])
        case .business: (.skyline, [0x0F172A, 0x1D4ED8, 0xBAE6FD])
        case .documentary: (.mountains, [0x1C1917, 0x78716C, 0xE7D3B0])
        case .wedding: (.bokeh, [0x5B3742, 0xD8A39D, 0xFFF1E6])
        case .birthday: (.burst, [0x4C1D95, 0xEC4899, 0xFDE047])
        case .food: (.bokeh, [0x431407, 0xEA580C, 0xFED7AA])
        case .fitness: (.burst, [0x052E16, 0x16A34A, 0xD9F99D])
        case .musicVideo: (.synthwave, [0x14052E, 0xA21CAF, 0xFB7185])
        case .gaming: (.synthwave, [0x020617, 0x4F46E5, 0x22D3EE])
        case .fashion: (.waves, [0x3B0764, 0xBE185D, 0xFECDD3])
        case .nature: (.forest, [0x052E2B, 0x3F8F6B, 0xFEF3C7])
        case .tech: (.skyline, [0x030712, 0x0891B2, 0x67E8F9])
        case .podcast: (.waves, [0x1E1B4B, 0x6D28D9, 0xF9A8D4])
        case .holiday: (.forest, [0x0C1E3C, 0x2F6690, 0xE0F2FE])
        }
    }
    var grade: ColorGrade {
        var g = ColorGrade()
        switch self {
        case .cinematic, .documentary: g.contrast = 0.15; g.saturation = -0.1
        case .travel, .realEstate, .food, .wedding: g.temperature = 0.15; g.vibrance = 0.25
        case .sports, .social, .fitness, .musicVideo, .gaming: g.contrast = 0.2; g.saturation = 0.2
        default: break
        }
        return g
    }

    func picture(_ variant: Int, longSide: Int) -> CGImage {
        let k = Double(longSide) / Double(max(size.0, size.1))
        return TemplateArt.image(art.0, colors: art.1, variant: variant, width: Int(Double(size.0) * k), height: Int(Double(size.1) * k))
    }

    /// Creates the project on disk with its four placeholder photos imported and on the timeline.
    func make(in repo: any ProjectRepository) async throws -> URL {
        var p = Project(name: rawValue, settings: ProjectSettings(width: size.0, height: size.1))
        let url = try await repo.create(p)
        let tmp = URL.temporaryDirectory.appending(path: "velora-template-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let v = p.tracks.firstIndex { $0.name == "V1" }!
        let d = clipSeconds
        for i in 0..<4 {
            let file = tmp.appending(path: "Photo \(i + 1).png")
            try TemplateArt.writePNG(picture(i, longSide: 1920), to: file)
            let item = try await repo.importMedia(file, into: url)
            p.media.append(item)
            var c = Clip(kind: .image, name: "Photo \(i + 1)", mediaID: item.id, start: .s(Double(i) * d), duration: .s(d))
            c.grade = grade
            p.tracks[v].clips.append(c)
        }
        for (l, r) in zip(p.tracks[v].clips, p.tracks[v].clips.dropFirst()) {
            p.tracks[v].transitions.append(Transition(kind: transition, leftID: l.id, rightID: r.id, duration: .s(min(0.8, d / 2))))
        }
        p.normalizeTransitions()
        let t = p.tracks.firstIndex { $0.kind == .text }!
        var title = Clip(kind: .text, name: rawValue, start: .s(0.3), duration: .s(d - 0.5))
        var spec = TextSpec(rawValue)
        spec.size = 0.075; spec.entrance = .fade; spec.exit = .fade
        title.text = spec
        p.tracks[t].clips = [title]
        try await repo.save(p, to: url)
        return url
    }
}

enum TemplateStore {
    struct Entry: Identifiable { let id: URL; let project: Project }
    static var root: URL { URL.applicationSupportDirectory.appending(path: "Velora/Templates", directoryHint: .isDirectory) }

    /// Saves a media-free copy: source clips become placeholders, everything else is kept.
    static func save(_ project: Project) throws {
        var p = project
        p.media = []
        for t in p.tracks.indices {
            p.tracks[t].clips.removeAll { $0.kind == .audio }
            for i in p.tracks[t].clips.indices where [.video, .image].contains(p.tracks[t].clips[i].kind) {
                p.tracks[t].clips[i].kind = .solid
                p.tracks[t].clips[i].mediaID = nil
                p.tracks[t].clips[i].name = "Placeholder"
                p.tracks[t].clips[i].solidColor = RGBA(0.2, 0.21, 0.3)
                p.tracks[t].clips[i].grade.lutPath = nil
                p.tracks[t].clips[i].background = BackgroundRemoval()
            }
        }
        p.normalizeTransitions()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: root.appending(path: "\(UUID().uuidString).json"), options: .atomic)
    }
    static func list() -> [Entry] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).compactMap { url in
            guard let p = try? JSONDecoder().decode(Project.self, from: Data(contentsOf: url)), p.schemaVersion <= Project.currentSchema else { return nil }
            return Entry(id: url, project: p)
        }
    }
}

/// A small editable project whose footage and music are synthesised on the spot.
enum DemoProject {
    static func make(in repo: any ProjectRepository) async throws -> URL {
        var p = Project(name: "VELORA Demo", settings: ProjectSettings(width: 1280, height: 720))
        let url = try await repo.create(p)
        let tmp = URL.temporaryDirectory.appending(path: "velora-demo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let scenes: [(String, (CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat))] = [
            ("Dusk", (0.10, 0.07, 0.24), (0.98, 0.55, 0.34)), ("Tide", (0.02, 0.13, 0.22), (0.24, 0.78, 0.82)), ("Ember", (0.17, 0.04, 0.08), (0.98, 0.75, 0.28))]
        for (i, s) in scenes.enumerated() {
            let file = tmp.appending(path: "\(s.0).mov")
            try await MovieWriter.write(to: file, size: CGSize(width: 1280, height: 720), fps: 30, frames: 180) { f, c in
                let t = Double(f) / 180
                c.setFillColor(red: s.1.0, green: s.1.1, blue: s.1.2, alpha: 1)
                c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
                let space = CGColorSpace(name: CGColorSpace.sRGB)!
                let glow = CGGradient(colorSpace: space, colorComponents: [s.2.0, s.2.1, s.2.2, 0.95, s.2.0, s.2.1, s.2.2, 0], locations: [0, 1], count: 2)!
                let sun = CGPoint(x: 300 + 680 * t, y: 330 + 110 * sin(t * .pi))
                c.drawRadialGradient(glow, startCenter: sun, startRadius: 30, endCenter: sun, endRadius: 520, options: [])
                c.setFillColor(red: s.2.0, green: s.2.1, blue: s.2.2, alpha: 1)
                c.fillEllipse(in: CGRect(x: sun.x - 85, y: sun.y - 85, width: 170, height: 170))
                for layer in 0..<3 {
                    let k = Double(layer)
                    c.setFillColor(red: s.1.0 * (0.85 - k * 0.25), green: s.1.1 * (0.85 - k * 0.25), blue: s.1.2 * (0.85 - k * 0.25), alpha: 1)
                    c.move(to: CGPoint(x: 0, y: 0))
                    for x in stride(from: 0.0, through: 1280, by: 16) {
                        let phase = x / (210 - k * 40) + t * (1.2 + k) + Double(i) * 2
                        c.addLine(to: CGPoint(x: x, y: 290 - k * 95 + sin(phase) * (55 - k * 10) + sin(phase * 2.3) * 18))
                    }
                    c.addLine(to: CGPoint(x: 1280, y: 0)); c.closePath(); c.fillPath()
                }
            }
            p.media.append(try await repo.importMedia(file, into: url))
        }

        let audio = tmp.appending(path: "Pad.caf")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let frames = 48000 * 12
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else { throw RenderError("Out of memory.") }
        buf.frameLength = AVAudioFrameCount(frames)
        let chords: [[Double]] = [[220, 261.63, 329.63], [174.61, 220, 261.63], [196, 246.94, 293.66]]
        for i in 0..<frames {
            let t = Double(i) / 48000, local = t.truncatingRemainder(dividingBy: 4)
            let env = min(1, local * 2) * min(1, (4 - local) * 2)
            let pulse = 0.75 + 0.25 * exp(-t.truncatingRemainder(dividingBy: 0.5) * 9)
            let v = chords[min(2, Int(t / 4))].reduce(0) { $0 + sin(t * 2 * .pi * $1) } * 0.07 * env * pulse
            buf.floatChannelData![0][i] = Float(v); buf.floatChannelData![1][i] = Float(v)
        }
        do { let f = try AVAudioFile(forWriting: audio, settings: fmt.settings); try f.write(from: buf); f.close() }
        p.media.append(try await repo.importMedia(audio, into: url))

        let v = p.tracks.firstIndex { $0.name == "V1" }!
        for i in 0..<3 {
            p.tracks[v].clips.append(Clip(kind: .video, name: scenes[i].0, mediaID: p.media[i].id, start: .s(Double(i) * 4), duration: .s(4), sourceStart: .s(1)))
        }
        let c = p.tracks[v].clips
        p.tracks[v].transitions = [Transition(kind: .crossDissolve, leftID: c[0].id, rightID: c[1].id, duration: .s(1)),
                                   Transition(kind: .circle, leftID: c[1].id, rightID: c[2].id, duration: .s(1))]
        p.tracks[v].clips[2].grade.contrast = 0.15
        p.tracks[v].clips[2].effects = [EffectInstance(EffectLibrary.effect("vignette")!)]
        let t = p.tracks.firstIndex { $0.kind == .text }!
        var title = Clip(kind: .text, name: "Title", start: .s(0.4), duration: .s(3))
        var spec = TextSpec("Create beyond the frame.")
        spec.size = 0.085; spec.entrance = .fade; spec.exit = .fade; spec.font = "Avenir Next"
        title.text = spec
        title.transform.y = -0.22
        p.tracks[t].clips = [title]
        let a = p.tracks.firstIndex { $0.name == "A1" }!
        var music = Clip(kind: .audio, name: "Pad", mediaID: p.media[3].id, start: .zero, duration: .s(12))
        music.audio.fadeIn = 1; music.audio.fadeOut = 1.5
        p.tracks[a].clips = [music]
        p.normalizeTransitions()
        try await repo.save(p, to: url)
        return url
    }
}
