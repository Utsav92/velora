import AVFoundation
import VeloraCore

public struct BuiltTimeline: @unchecked Sendable {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVAudioMix
    public let store: ProjectStoreRef
    public let warnings: [String]

    @MainActor public func makePlayerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
        item.audioMix = audioMix
        item.audioTimePitchAlgorithm = .spectral
        return item
    }
}

/// Turns a Project into an AVComposition + custom video composition + audio mix. Preview and export both call this.
public enum CompositionBuilder {
    struct Segment { let source: CMTimeRange; let target: CMTimeRange }

    /// Piecewise-linear source->timeline mapping for `clip` over `range` (project time, may extend into handles).
    static func segments(for clip: Clip, over range: CMTimeRange, fps: FrameRate) -> [Segment] {
        if clip.freezeFrame {
            return [Segment(source: CMTimeRange(start: clip.sourceStart, duration: fps.frameDuration), target: range)]
        }
        func src(_ t: CMTime) -> CMTime {
            let local = (t - clip.start).seconds
            let d = clip.duration.seconds
            let off: Double = local < 0 ? local * clip.speed.speed(at: 0)
                : local > d ? clip.speed.sourceOffset(at: d) + (local - d) * clip.speed.speed(at: d) : clip.speed.sourceOffset(at: local)
            return clip.sourceStart + .s(off)
        }
        let n = clip.speed.isConstant ? 1 : max(2, Int((range.duration.seconds / 0.1).rounded(.up)))
        var out: [Segment] = []
        var t0 = range.start
        for i in 1...n {
            let t1 = i == n ? range.end : range.start + CMTimeMultiplyByRatio(range.duration, multiplier: Int32(i), divisor: Int32(n))
            out.append(Segment(source: CMTimeRange(start: src(t0), end: src(t1)), target: CMTimeRange(start: t0, end: t1)))
            t0 = t1
        }
        return out
    }

    private final class Lane {
        let track: AVMutableCompositionTrack
        let source: URL?
        var end = CMTime.zero
        var mix: AVMutableAudioMixInputParameters?
        init(_ t: AVMutableCompositionTrack, source: URL?) { track = t; self.source = source }
    }

    public static func build(_ project: Project, packageURL: URL, renderScale: Double = 1, size: CGSize? = nil,
                             frameRate: FrameRate? = nil, store existing: ProjectStoreRef? = nil) async throws -> BuiltTimeline {
        let comp = AVMutableComposition()
        let store = existing ?? ProjectStoreRef(project, packageURL: packageURL)
        store.project = project
        let fps = project.settings.frameRate
        var warnings: [String] = []
        let duration = max(project.duration, fps.frameDuration)

        // A tiny blank track spans the whole timeline so the compositor is asked for every frame,
        // including stretches that contain only stills, text, or nothing.
        let blank = AVURLAsset(url: try await BlankVideo.url(), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let blankSrc = try await blank.loadTracks(withMediaType: .video).first,
              let base = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw RenderError("Could not create the base track.") }
        let blankRange = try await blankSrc.load(.timeRange)
        try base.insertTimeRange(blankRange, of: blankSrc, at: .zero)
        base.scaleTimeRange(CMTimeRange(start: .zero, duration: blankRange.duration), toDuration: duration)

        var videoLanes: [Lane] = [], audioLanes: [Lane] = []
        var placed: [(clip: UUID, range: CMTimeRange, trackID: CMPersistentTrackID, transform: CGAffineTransform)] = []
        let soloing = project.tracks.contains { $0.solo }

        // Video lanes are only shared by clips from the same file. On iOS, a composition track that switches to
        // another file with the same dimensions can keep the old decoder session and return the old file's frames.
        func lane(_ lanes: inout [Lane], _ type: AVMediaType, freeAt t: CMTime, source: URL? = nil) -> Lane? {
            if let l = lanes.first(where: { $0.end <= t && $0.source == source }) { return l }
            guard let t = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            let l = Lane(t, source: source)
            lanes.append(l)
            return l
        }
        func insert(_ segs: [Segment], from src: AVAssetTrack, available: CMTimeRange, into l: Lane) throws {
            for s in segs {
                var source = s.source.intersection(available)
                if source.duration <= .zero {
                    source = CMTimeRange(start: min(max(s.source.start, available.start), available.end - fps.frameDuration), duration: fps.frameDuration)
                }
                if l.end < s.target.start { l.track.insertEmptyTimeRange(CMTimeRange(start: l.end, end: s.target.start)) }
                try l.track.insertTimeRange(source, of: src, at: s.target.start)
                if source.duration != s.target.duration {
                    l.track.scaleTimeRange(CMTimeRange(start: s.target.start, duration: source.duration), toDuration: s.target.duration)
                }
                l.end = s.target.end
            }
        }

        for track in project.tracks {
            for clip in track.clips where clip.usesSource {
                guard let media = project.media(clip.mediaID) else { warnings.append("\(clip.name): media is missing"); continue }
                var url = packageURL.appending(path: media.path)
                guard FileManager.default.fileExists(atPath: url.path) else { warnings.append("\(clip.name): file “\(media.name)” is missing. Relink it."); continue }

                var mapped = clip
                if clip.reversed && !clip.freezeFrame {
                    url = try await ReverseRenderer.reversed(url, packageURL: packageURL)
                    // In the reversed file, source time s appears at (duration - s).
                    mapped.sourceStart = max(.zero, media.duration - clip.sourceStart - clip.sourceDuration)
                }
                var range = clip.range
                if clip.kind == .video {
                    for tr in track.transitions {
                        let half = CMTimeMultiplyByRatio(tr.duration, multiplier: 1, divisor: 2)
                        if tr.leftID == clip.id { range = CMTimeRange(start: range.start, end: clip.end + half) }
                        if tr.rightID == clip.id { range = CMTimeRange(start: clip.start - half, end: range.end) }
                    }
                }
                let segs = segments(for: mapped, over: range, fps: fps)
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

                if clip.kind == .video && !track.hidden, let src = try await asset.loadTracks(withMediaType: .video).first {
                    let (available, pref) = try await src.load(.timeRange, .preferredTransform)
                    if let l = lane(&videoLanes, .video, freeAt: range.start, source: url) {
                        try insert(segs, from: src, available: available, into: l)
                        placed.append((clip.id, range, l.track.trackID, pref))
                    }
                }

                let audible = !clip.audio.muted && !clip.freezeFrame && !track.muted && (!soloing || track.solo)
                if audible, media.hasAudio {
                    var audioAsset = asset
                    if clip.audio.needsProcessing {
                        audioAsset = AVURLAsset(url: try await AudioProcessor.processed(url, settings: clip.audio, packageURL: packageURL), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    }
                    guard let src = try await audioAsset.loadTracks(withMediaType: .audio).first else { continue }
                    let available = try await src.load(.timeRange)
                    if let l = lane(&audioLanes, .audio, freeAt: range.start) {
                        try insert(segs, from: src, available: available, into: l)
                        let params = l.mix ?? AVMutableAudioMixInputParameters(track: l.track)
                        params.audioTimePitchAlgorithm = clip.preservePitch ? .spectral : .varispeed
                        applyEnvelope(clip, track: track, range: range, to: params)
                        l.mix = params
                    }
                }
            }
        }

        // Contiguous instructions, split wherever the set of active source clips changes.
        var cuts = Set<CMTime>([.zero, duration])
        for p in placed { cuts.insert(max(.zero, p.range.start)); cuts.insert(min(duration, p.range.end)) }
        let sorted = cuts.sorted()
        var instructions: [VeloraInstruction] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            var map: [UUID: (id: CMPersistentTrackID, transform: CGAffineTransform)] = [:]
            for p in placed where p.range.start < b && a < p.range.end { map[p.clip] = (p.trackID, p.transform) }
            instructions.append(VeloraInstruction(range: CMTimeRange(start: a, end: b), tracks: map, extra: [base.trackID], store: store))
        }

        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = VeloraCompositor.self
        vc.instructions = instructions
        let base0 = size ?? CGSize(width: project.settings.width, height: project.settings.height)
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * renderScale / 2).rounded() * 2) }
        vc.renderSize = CGSize(width: even(base0.width), height: even(base0.height))
        vc.frameDuration = (frameRate ?? fps).frameDuration
        vc.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid

        let mix = AVMutableAudioMix()
        mix.inputParameters = audioLanes.compactMap(\.mix)
        return BuiltTimeline(composition: comp.copy() as! AVComposition, videoComposition: vc.copy() as! AVVideoComposition,
                             audioMix: mix.copy() as! AVAudioMix, store: store, warnings: warnings)
    }

    /// Volume = clip volume (or its keyframes) x fades x transition crossfade, emitted as short linear ramps.
    static func applyEnvelope(_ clip: Clip, track: Track, range: CMTimeRange, to params: AVMutableAudioMixInputParameters) {
        var fadeIn = clip.audio.fadeIn, fadeOut = clip.audio.fadeOut
        var head = 0.0, tail = 0.0
        for tr in track.transitions where tr.audioCrossfade {
            if tr.rightID == clip.id { head = tr.duration.seconds / 2; fadeIn = tr.duration.seconds }
            if tr.leftID == clip.id { tail = tr.duration.seconds / 2; fadeOut = tr.duration.seconds }
        }
        let s = range.start.seconds, e = range.end.seconds
        func gain(_ t: Double) -> Float {
            let local = t - clip.start.seconds
            var v = clip.animations["volume"]?.value(at: local) ?? clip.audio.volume
            if fadeIn > 0 { v *= min(1, max(0, (local + head) / fadeIn)) }
            if fadeOut > 0 { v *= min(1, max(0, (clip.duration.seconds + tail - local) / fadeOut)) }
            return Float(min(max(v, 0), 2))
        }
        var pts = Set<Double>([s, e])
        for k in clip.animations["volume"]?.keys ?? [] { pts.insert(clip.start.seconds + k.time) }
        let animated = fadeIn > 0 || fadeOut > 0 || clip.animations["volume"] != nil
        if animated {
            var t = s
            while t < e { pts.insert(t); t += 0.05 }
        }
        let times = pts.filter { $0 >= s && $0 <= e }.sorted()
        for (a, b) in zip(times, times.dropFirst()) where b - a > 0.0005 {
            params.setVolumeRamp(fromStartVolume: gain(a), toEndVolume: gain(b), timeRange: CMTimeRange(start: .s(a), end: .s(b)))
        }
    }
}
