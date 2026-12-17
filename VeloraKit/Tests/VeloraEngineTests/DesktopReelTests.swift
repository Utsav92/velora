import AVFoundation
import Foundation
import Testing
import VeloraCore
@testable import VeloraEngine

/// Opt-in stress test on real footage: imports every video under VELORA_REEL_DIR, cuts them into one
/// timeline with transitions, effects, grades, speed changes and titles, and exports it.
/// VELORA_REEL_OUT is the folder that receives the project package and the MP4. Sources are only read.
private let env = ProcessInfo.processInfo.environment

@Test(.enabled(if: env["VELORA_REEL_DIR"] != nil && env["VELORA_REEL_OUT"] != nil), .timeLimit(.minutes(60)))
func desktopReel() async throws {
    let source = URL(filePath: env["VELORA_REEL_DIR"]!, directoryHint: .isDirectory)
    let outDir = URL(filePath: env["VELORA_REEL_OUT"]!, directoryHint: .isDirectory)
    let fm = FileManager.default
    var files: [URL] = []
    let walker = fm.enumerator(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])!
    while let u = walker.nextObject() as? URL {
        if ["mp4", "mov", "m4v"].contains(u.pathExtension.lowercased()), !u.lastPathComponent.hasPrefix("VELORA_test_reel") { files.append(u) }
    }
    files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    if let m = env["VELORA_REEL_MATCH"] { files = files.filter { $0.lastPathComponent.contains(m) } }
    if let n = env["VELORA_REEL_LIMIT"].flatMap(Int.init) { files = Array(files.prefix(n)) }

    let repo = FileProjectRepository(root: outDir)
    var p = Project(name: "Desktop Test Reel")
    let pkg = try await repo.create(p)

    var t0 = Date(), skipped: [String] = []
    var video = Track(kind: .video, name: "V1"), labels = Track(kind: .text, name: "Labels")
    let effects = EffectLibrary.all.filter { !["chroma-key", "luma-key"].contains($0.identifier) }
    let kinds = TransitionKind.allCases
    var cursor: Int64 = 0, fx = 0, sped = 0, graded = 0
    for f in files {
        let item: MediaItem
        do { item = try await repo.importMedia(f, into: pkg) } catch {
            skipped.append("\(f.lastPathComponent)  —  \(error.localizedDescription)"); continue
        }
        let d = item.duration.seconds
        guard item.kind == .video, d >= 1.2 else { skipped.append("\(f.lastPathComponent)  —  too short or no video"); continue }
        p.media.append(item)
        let i = video.clips.count
        let fast = i % 12 == 5 && d > 7
        let speed = fast ? 2.0 : 1.0
        let frames = Int64((min(2.4, (d - 0.6) / speed) * 30).rounded(.down))
        let length = Double(frames) / 30
        let (start, dur) = (CMTime(value: cursor, timescale: 30), CMTime(value: frames, timescale: 30))
        let inPoint = min(max(0.3, d * 0.35), d - length * speed - 0.3)
        var c = Clip(kind: .video, name: item.name, mediaID: item.id, start: start, duration: dur, sourceStart: .s(inPoint))
        var what: [String] = []
        if fast { c.speed = .constant(2); what.append("2x speed"); sped += 1 }
        if i % 2 == 1 {
            let e = effects[fx % effects.count]; fx += 1
            c.effects = [EffectInstance(e)]; what.append(e.displayName)
        } else if i % 4 == 2 {
            c.grade.contrast = 0.25; c.grade.saturation = 0.3; c.grade.temperature = i % 8 == 2 ? 0.35 : -0.35
            what.append(i % 8 == 2 ? "Warm grade" : "Cool grade"); graded += 1
        }
        video.clips.append(c)
        var text = Clip(kind: .text, name: item.name, start: start, duration: dur)
        let short = item.name.replacingOccurrences(of: "results__", with: "")
        var spec = TextSpec("\(i + 1)  \(short)" + (what.isEmpty ? "" : "  ·  " + what.joined(separator: " + ")))
        spec.size = 0.028; spec.background = RGBA(0, 0, 0, 0.6); spec.wrapWidth = 0.95
        text.text = spec; text.transform.y = 0.45
        labels.clips.append(text)
        cursor += frames
    }
    for i in video.clips.indices.dropLast() {
        video.transitions.append(Transition(kind: kinds[i % kinds.count], leftID: video.clips[i].id, rightID: video.clips[i + 1].id, duration: .s(0.5)))
    }
    var titles = Track(kind: .text, name: "Title")
    var title = Clip(kind: .text, name: "Title", start: .zero, duration: .s(2.2))
    var spec = TextSpec("Made with VELORA"); spec.size = 0.11; spec.entrance = .zoom; spec.exit = .fade
    title.text = spec
    titles.clips = [title]
    p.tracks = [titles, labels, video]
    p.normalizeTransitions()
    try await repo.save(p, to: pkg)
    let importTime = Date().timeIntervalSince(t0)
    print("REEL files=\(files.count) imported=\(video.clips.count) skipped=\(skipped.count) import_s=\(Int(importTime))")
    for s in skipped { print("REEL skipped: \(s)") }
    print("REEL transitions=\(p.tracks[2].transitions.count) effects=\(fx) grades=\(graded) speedups=\(sped) duration_s=\(Int(p.duration.seconds))")

    t0 = Date()
    let out = outDir.appending(path: "VELORA_test_reel.mp4")
    let last = LockedInt(), started = t0
    try await Exporter.export(p, packageURL: pkg, to: out, settings: ExportSettings(width: 1920, height: 1080, frameRate: .f30)) { v in
        let pct = Int(v * 10) * 10
        if last.advance(to: pct) { print("REEL export \(pct)% after \(Int(Date().timeIntervalSince(started)))s") }
    }
    print("REEL export_s=\(Int(Date().timeIntervalSince(t0))) package=\(pkg.lastPathComponent)")
    let asset = AVURLAsset(url: out)
    let length = try await asset.load(.duration).seconds
    #expect(abs(length - p.duration.seconds) < 0.2)
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock(); private var value = -1
    func advance(to v: Int) -> Bool { lock.withLock { if v > value { value = v; return true }; return false } }
}
