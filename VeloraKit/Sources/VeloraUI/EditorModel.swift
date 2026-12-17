import AVFoundation
import Observation
import SwiftUI
import VeloraCore
import VeloraEngine

enum ToolTab: String, CaseIterable, Identifiable {
    case media = "Media", edit = "Edit", audio = "Audio", text = "Text", effects = "Effects", animate = "Animate", threeD = "3D", transitions = "Transitions"
    case filters = "Filters", overlays = "Overlays", captions = "Captions", adjust = "Adjust", ai = "AI Tools", canvas = "Canvas"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .edit: "scissors"
        case .audio: "waveform"
        case .text: "textformat"
        case .effects: "sparkles"
        case .animate: "figure.run"
        case .threeD: "cube.transparent"
        case .transitions: "square.on.square.intersection.dashed"
        case .filters: "camera.filters"
        case .overlays: "square.stack"
        case .captions: "captions.bubble"
        case .adjust: "slider.horizontal.3"
        case .ai: "wand.and.stars"
        case .canvas: "aspectratio"
        }
    }
}

@MainActor @Observable
final class EditorModel {
    let url: URL
    let repository: any ProjectRepository
    private var history: EditHistory
    var project: Project { history.project }

    var videoTracksFirst = false
    /// Track order as drawn. Only a few rows fit under the preview, so the tracks holding the videos come first.
    var displayTracks: [Track] {
        guard videoTracksFirst else { return project.tracks }
        func rank(_ t: Track) -> Int { t.kind == .video && !t.clips.isEmpty ? 0 : t.clips.isEmpty ? 2 : 1 }
        return project.tracks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    var selection: Set<UUID> = []
    var selectedTransition: UUID?
    var selectedTrack: UUID?
    var playhead: CMTime = .zero
    var isPlaying = false
    var rate: Float = 1
    var previewScale = Prefs.double(Prefs.previewScale, 0.5)
    var pointsPerSecond = 80.0
    var snapping = Prefs.bool(Prefs.snapping, true)
    var ripple = false
    var comparing = false { didSet { pushLook() } }
    var showGuides = Prefs.bool(Prefs.guides, false)
    var trackingBoxMode = false
    var errorMessage: String?
    var busy: String?
    var warnings: [String] = []
    var clipboard: [Clip] = []
    var duckMusicAfterCurrentJob = false

    let player = AVPlayer()
    @ObservationIgnored private var store: ProjectStoreRef?
    @ObservationIgnored private var built: BuiltTimeline?
    @ObservationIgnored private var builtSignature = 0
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var rebuildID = 0

    init(url: URL, project: Project, repository: any ProjectRepository) {
        self.url = url
        self.repository = repository
        history = EditHistory(project)
        player.actionAtItemEnd = .pause
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let playing = self.player.rate != 0
                if playing { self.playhead = min(t, self.project.duration) }
                if self.isPlaying != playing { self.isPlaying = playing }
            }
        }
        // The periodic observer stops firing once playback stops, so reaching the end is observed separately.
        rateObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let paused = player.timeControlStatus == .paused
            Task { @MainActor in
                guard let self, paused, self.player.rate == 0, self.isPlaying else { return }
                self.isPlaying = false
                self.playhead = min(self.player.currentTime(), self.project.duration)
            }
        }
        scheduleRebuild(immediate: true)
    }

    @discardableResult func close() -> Task<Void, Never> {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        rateObservation?.invalidate(); rateObservation = nil
        job?.cancel(); rebuildTask?.cancel(); saveTask?.cancel()
        player.replaceCurrentItem(with: nil)
        let (p, u, r) = (project, url, repository)
        return Task {
            try? await r.save(p, to: u)
            await Thumbnailer.shared.writePoster(for: p, package: u)
        }
    }

    var fps: FrameRate { project.settings.frameRate }
    var selectedClip: Clip? { selection.count == 1 ? selection.first.flatMap(project.clip) : nil }
    var clipAtPlayhead: Clip? {
        project.tracks.filter { $0.kind == .video && !$0.hidden }.flatMap(\.clips).first { $0.range.containsTime(playhead) }
    }
    /// What the Effects panel acts on: the selection if it can take effects, otherwise what the user is looking at.
    var effectTarget: Clip? {
        if let c = selectedClip, c.kind != .audio, c.kind != .text { return c }
        if let c = clipAtPlayhead { return c }
        return project.tracks.last { $0.kind == .video && !$0.hidden && !$0.clips.isEmpty }?.clips.last
    }
    /// Like `effectTarget`, but only clips with a picture from a file, which is what analysis needs.
    var footageTarget: Clip? {
        func isFootage(_ c: Clip) -> Bool { c.kind == .video || c.kind == .image }
        if let c = selectedClip, isFootage(c) { return c }
        let tracks = project.tracks.filter { $0.kind == .video && !$0.hidden }
        if let c = tracks.flatMap(\.clips).first(where: { isFootage($0) && $0.range.containsTime(playhead) }) { return c }
        return tracks.reversed().lazy.compactMap { $0.clips.last(where: isFootage) }.first
    }
    func selectForAdjusting() {
        if selectedClip == nil, let c = effectTarget { selection = [c.id]; selectedTransition = nil }
    }
    func toggleLook(_ look: FilterLook) {
        guard let c = effectTarget else { errorMessage = "Add a video or photo to the timeline first."; return }
        selection = [c.id]; selectedTransition = nil
        if !c.range.containsTime(playhead) { seek(to: c.start + CMTimeMultiplyByRatio(c.duration, multiplier: 1, divisor: 2)) }
        let on = c.grade == look.grade
        updateClip(c.id, on ? "Remove \(look.rawValue)" : look.rawValue) { $0.grade = on ? ColorGrade() : look.grade }
    }
    func toggleEffect(_ e: BuiltinEffect) {
        guard let c = effectTarget else { return }
        selection = [c.id]; selectedTransition = nil
        if !c.range.containsTime(playhead) { seek(to: c.start + CMTimeMultiplyByRatio(c.duration, multiplier: 1, divisor: 2)) }
        let applied = c.effects.contains { $0.effect == e.identifier }
        updateClip(c.id, "\(applied ? "Remove" : "Add") \(e.displayName)") {
            if applied { $0.effects.removeAll { $0.effect == e.identifier } } else { $0.effects.append(EffectInstance(e)) }
        }
    }
    var undoName: String? { history.undoName }
    var redoName: String? { history.redoName }

    // MARK: Editing

    func perform(_ command: EditCommand) {
        do { try history.perform(command); didChange() } catch { errorMessage = error.localizedDescription }
    }
    func mutate(_ name: String, coalescing: String? = nil, _ body: (inout Project) -> Void) {
        history.mutate(name, coalescing: coalescing) { p in body(&p); p.normalizeTransitions() }
        didChange()
    }
    func updateClip(_ id: UUID, _ name: String, coalescing: String? = nil, _ body: (inout Clip) -> Void) {
        mutate(name, coalescing: coalescing) { p in
            guard let l = p.location(of: id), !p.tracks[l.track].locked else { return }
            body(&p.tracks[l.track].clips[l.clip])
        }
    }
    func endInteraction() { history.endCoalescing() }
    func undo() { history.undo(); pruneSelection(); didChange() }
    func redo() { history.redo(); pruneSelection(); didChange() }
    private func pruneSelection() { selection = selection.filter { project.location(of: $0) != nil } }

    private func didChange() {
        if signature(project) == builtSignature { pushLook() } else { scheduleRebuild() }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            do { try await self.repository.save(self.project, to: self.url) } catch { self.errorMessage = "Autosave failed: \(error.localizedDescription)" }
        }
    }

    /// Hash of everything that changes the AVComposition itself. Anything else previews live without a rebuild.
    private func signature(_ p: Project) -> Int {
        var h = Hasher()
        h.combine(p.settings.width); h.combine(p.settings.height); h.combine(p.settings.frameRate); h.combine(previewScale)
        h.combine(p.media); h.combine(p.duration.seconds)
        for t in p.tracks {
            h.combine(t.hidden); h.combine(t.muted); h.combine(t.solo)
            for c in t.clips where c.usesSource {
                h.combine(c.id); h.combine(c.start.seconds); h.combine(c.duration.seconds); h.combine(c.sourceStart.seconds)
                h.combine(c.speed); h.combine(c.reversed); h.combine(c.freezeFrame); h.combine(c.mediaID)
                h.combine(c.audio); h.combine(c.preservePitch); h.combine(c.animations["volume"])
            }
            for tr in t.transitions { h.combine(tr.leftID); h.combine(tr.rightID); h.combine(tr.duration.seconds); h.combine(tr.audioCrossfade) }
        }
        return h.finalize()
    }

    private var displayProject: Project {
        guard comparing else { return project }
        var p = project
        for t in p.tracks.indices {
            for c in p.tracks[t].clips.indices {
                p.tracks[t].clips[c].grade = ColorGrade()
                p.tracks[t].clips[c].effects = []
            }
        }
        return p
    }

    private func pushLook() {
        guard let store, let built else { return }
        store.project = displayProject
        // Re-assigning the video composition makes AVPlayer re-render the paused frame.
        if !isPlaying, let item = player.currentItem { item.videoComposition = built.videoComposition.mutableCopy() as? AVVideoComposition }
    }

    func scheduleRebuild(immediate: Bool = false) {
        rebuildTask?.cancel()
        rebuildID += 1
        let id = rebuildID
        rebuildTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.project, sig = self.signature(snapshot)
            do {
                let b = try await CompositionBuilder.build(snapshot, packageURL: self.url, renderScale: self.previewScale)
                guard !Task.isCancelled, id == self.rebuildID else { return }
                self.built = b; self.store = b.store; self.builtSignature = sig
                self.warnings = b.warnings
                b.store.project = self.displayProject
                let resume = self.isPlaying
                self.player.replaceCurrentItem(with: b.makePlayerItem())
                await self.player.seek(to: min(self.playhead, self.project.duration), toleranceBefore: .zero, toleranceAfter: .zero)
                if resume { self.player.rate = self.rate }
            } catch is CancellationError {
            } catch { self.errorMessage = error.localizedDescription }
        }
    }

    // MARK: Transport

    func togglePlay() {
        if player.rate != 0 { player.pause(); isPlaying = false; return }
        if playhead >= project.duration - fps.frameDuration { seek(to: .zero) }
        player.rate = rate
        isPlaying = true
    }
    func seek(to t: CMTime) {
        let clamped = min(max(.zero, fps.quantize(t)), project.duration)
        playhead = clamped
        player.seek(to: clamped, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func step(_ frames: Int64) {
        player.pause(); isPlaying = false
        seek(to: fps.time(ofFrame: fps.frame(at: playhead) + frames))
    }
    func setRate(_ r: Float) {
        rate = r
        if player.rate != 0 { player.rate = r }
    }

    // MARK: Clip actions

    func split() {
        let ids = selection.isEmpty
            ? Set(project.tracks.filter { !$0.locked }.flatMap(\.clips).filter { $0.start < playhead && playhead < $0.end }.map(\.id))
            : selection
        guard !ids.isEmpty else { errorMessage = "Move the playhead over a clip to split it."; return }
        perform(.split(ids, at: playhead))
    }
    func deleteSelection(ripple: Bool? = nil) {
        if let tr = selectedTransition {
            mutate("Delete Transition") { p in for t in p.tracks.indices { p.tracks[t].transitions.removeAll { $0.id == tr } } }
            selectedTransition = nil
        } else if !selection.isEmpty {
            perform(.delete(selection, ripple: ripple ?? self.ripple))
            pruneSelection()
        }
    }
    func duplicateSelection() { if !selection.isEmpty { perform(.duplicate(selection)) } }
    func copySelection() { clipboard = selection.compactMap(project.clip).sorted { $0.start < $1.start } }
    func paste() {
        guard let first = clipboard.first else { return }
        let delta = playhead - first.start
        mutate("Paste") { p in
            var fresh: Set<UUID> = []
            for var c in clipboard {
                c.id = UUID(); c.linkID = nil; c.start = c.start + delta
                let kind = Self.trackKind(for: c)
                let free = p.tracks.indices.first { i in p.tracks[i].kind == kind && !p.tracks[i].locked && !p.tracks[i].clips.contains { $0.start < c.end && c.start < $0.end } }
                let i = free ?? { p.tracks.insert(Track(kind: kind, name: Self.newName(kind, p)), at: 0); return 0 }()
                p.tracks[i].clips.append(c); p.tracks[i].sortClips()
                fresh.insert(c.id)
            }
            selection = fresh
        }
    }
    func selectAll() { selection = Set(project.tracks.filter { !$0.locked }.flatMap(\.clips).map(\.id)) }

    static func trackKind(for c: Clip) -> TrackKind {
        switch c.kind {
        case .video, .image, .solid: .video
        case .audio: .audio
        case .text: .text
        case .adjustment: .adjustment
        }
    }
    static func newName(_ kind: TrackKind, _ p: Project) -> String {
        let prefix = [TrackKind.video: "V", .audio: "A", .text: "T", .caption: "C", .adjustment: "FX"][kind]!
        return "\(prefix)\(p.tracks.filter { $0.kind == kind }.count + 1)"
    }

    /// Places `clip` on the first unlocked track of the right kind with room at its position, adding a track if needed.
    func place(_ clip: Clip, named: String = "Add Clip") {
        let kind = Self.trackKind(for: clip)
        mutate(named) { p in
            let candidates = p.tracks.indices.filter { p.tracks[$0].kind == kind && !p.tracks[$0].locked }
            let ordered = kind == .video ? candidates.reversed() : Array(candidates)
            let free = ordered.first { i in !p.tracks[i].clips.contains { $0.start < clip.end && clip.start < $0.end } }
            let i: Int
            if let free { i = free } else {
                i = kind == .audio ? p.tracks.count : (p.tracks.firstIndex { $0.kind == kind } ?? 0)
                p.tracks.insert(Track(kind: kind, name: Self.newName(kind, p)), at: i)
            }
            p.tracks[i].clips.append(clip); p.tracks[i].sortClips()
        }
        selection = [clip.id]; selectedTransition = nil
    }

    func addMediaToTimeline(_ item: MediaItem) {
        let kind: ClipKind = item.kind == .video ? .video : item.kind == .audio ? .audio : .image
        let dur = item.kind == .image ? CMTime.s(Prefs.double(Prefs.photoSeconds, 4)) : max(fps.frameDuration, fps.time(ofFrame: Int64(item.duration.seconds * fps.fps)))
        var start = playhead
        if kind == .video || kind == .image, let main = project.tracks.last(where: { $0.kind == .video }) {
            start = main.clips.last?.end ?? .zero
        }
        place(Clip(kind: kind, name: item.name, mediaID: item.id, start: start, duration: dur))
    }

    func importFiles(_ urls: [URL], addToTimeline: Bool = true) {
        run("Importing…") { [self] in
            for u in urls {
                let item = try await repository.importMedia(u, into: url)
                mutate("Import Media") { $0.media.append(item) }
                if addToTimeline { addMediaToTimeline(item) }
            }
        }
    }

    func replaceMedia(of clipID: UUID, with source: URL) {
        run("Replacing…") { [self] in
            let item = try await repository.importMedia(source, into: url)
            guard let clip = project.clip(clipID) else { return }
            mutate("Replace Media") { p in
                p.media.append(item)
                guard let l = p.location(of: clipID) else { return }
                var c = p.tracks[l.track].clips[l.clip]
                guard (item.kind == .audio) == (clip.kind == .audio) else { return }
                c.mediaID = item.id; c.name = item.name; c.sourceStart = .zero; c.reversed = false; c.freezeFrame = false; c.speed = .constant(1)
                c.kind = item.kind == .video ? .video : item.kind == .audio ? .audio : .image
                if item.kind != .image { c.duration = min(c.duration, item.duration) }
                p.tracks[l.track].clips[l.clip] = c
            }
        }
    }

    func relink(_ item: MediaItem, to source: URL) {
        run("Relinking…") { [self] in
            let fresh = try await repository.relink(item, to: source, in: url)
            mutate("Relink Media") { p in if let i = p.media.firstIndex(where: { $0.id == item.id }) { p.media[i] = fresh } }
        }
    }
    func isMissing(_ item: MediaItem) -> Bool { !FileManager.default.fileExists(atPath: url.appending(path: item.path).path) }

    func setSpeed(_ clip: Clip, curve: SpeedCurve, duration: Double) { perform(.setSpeed(clip.id, curve, duration: .s(duration))) }

    func addTransition(_ kind: TransitionKind, after leftID: UUID? = nil) {
        let tracks = project.tracks.filter { $0.kind == .video && !$0.locked }
        var best: (track: UUID, l: Clip, r: Clip, dist: Double)?
        for t in tracks {
            for (l, r) in zip(t.clips, t.clips.dropFirst()) where l.end == r.start && (leftID == nil || l.id == leftID) {
                let d = abs((l.end - playhead).seconds)
                if best == nil || d < best!.dist { best = (t.id, l, r, d) }
            }
        }
        guard let best else { errorMessage = "A transition needs two clips that touch on the same video track."; return }
        // A transition blends footage from past the cut. Full-length clips have none, so trim just enough to create it.
        let rate = fps
        let half = min(Prefs.double(Prefs.transitionSeconds, 0.8) / 2, best.l.duration.seconds / 3, best.r.duration.seconds / 3)
        func handle(_ c: Clip, tail: Bool) -> Double {
            guard c.kind == .video, !c.freezeFrame, let m = project.media(c.mediaID) else { return .infinity }
            let source = tail != c.reversed ? (m.duration - c.sourceStart - c.sourceDuration).seconds : c.sourceStart.seconds
            return max(0, source / c.speed.speed(at: tail ? c.duration.seconds : 0))
        }
        func missing(_ c: Clip, tail: Bool) -> CMTime {
            rate.time(ofFrame: Int64((max(0, half - handle(c, tail: tail)) * rate.fps - 1e-6).rounded(.up)))
        }
        let (cutL, cutR) = (missing(best.l, tail: true), missing(best.r, tail: false))
        if (cutL > .zero && !best.l.speed.isConstant) || (cutR > .zero && !best.r.speed.isConstant) {
            errorMessage = "Trim the speed-ramped clip in a little first, so there's footage for the transition to blend."; return
        }
        var trimmed = project
        guard let ti = trimmed.tracks.firstIndex(where: { $0.id == best.track }),
              let li = trimmed.tracks[ti].clips.firstIndex(where: { $0.id == best.l.id }) else { return }
        let ri = li + 1
        if cutL > .zero {
            var c = trimmed.tracks[ti].clips[li]
            if c.reversed { c.sourceStart = c.sourceStart + .s(cutL.seconds * c.speed.speed(at: 0)) }
            c.duration = c.duration - cutL
            trimmed.tracks[ti].clips[li] = c
        }
        if cutR > .zero {
            var c = trimmed.tracks[ti].clips[ri]
            if !c.reversed { c.sourceStart = c.sourceStart + .s(cutR.seconds * c.speed.speed(at: 0)) }
            c.duration = c.duration - cutR
            trimmed.tracks[ti].clips[ri] = c
        }
        // Close up the trimmed frames so the clips still touch.
        for i in ri..<trimmed.tracks[ti].clips.count {
            trimmed.tracks[ti].clips[i].start = trimmed.tracks[ti].clips[i].start - cutL - (i > ri ? cutR : .zero)
        }
        let maxD = trimmed.maxTransitionDuration(leftID: best.l.id, rightID: best.r.id)
        guard maxD > .zero else { errorMessage = "These clips are too short for a transition."; return }
        let tr = Transition(kind: kind, leftID: best.l.id, rightID: best.r.id, duration: min(.s(1), maxD))
        let clips = trimmed.tracks[ti].clips
        mutate("Add Transition") { p in
            guard let i = p.tracks.firstIndex(where: { $0.id == best.track }) else { return }
            p.tracks[i].clips = clips
            p.tracks[i].transitions.removeAll { $0.leftID == best.l.id }
            p.tracks[i].transitions.append(tr)
        }
        selection = []; selectedTransition = tr.id
        seek(to: clips[li].end)
    }

    func updateTransition(_ id: UUID, coalescing: String? = nil, _ body: (inout Transition) -> Void) {
        mutate("Edit Transition", coalescing: coalescing) { p in
            for t in p.tracks.indices {
                if let i = p.tracks[t].transitions.firstIndex(where: { $0.id == id }) { body(&p.tracks[t].transitions[i]) }
            }
        }
    }

    func addText(_ string: String = "Your title", configure: (inout TextSpec, inout Clip) -> Void = { _, _ in }) {
        // With the playhead at or past the end, put the text over the last few seconds instead of over black.
        let end = project.duration
        let start = end > .zero && playhead >= end ? max(.zero, fps.quantize(end - .s(3))) : playhead
        var c = Clip(kind: .text, name: string, start: start, duration: .s(3))
        var spec = TextSpec(string)
        configure(&spec, &c)
        c.text = spec
        place(c, named: "Add Text")
        // Entrance animations start invisible, so show the text once it has arrived.
        seek(to: start + .s(1))
    }

    // MARK: Keyframes

    func toggleKeyframe(_ clip: Clip, key: String, value: Double) {
        let local = (playhead - clip.start).seconds
        guard local >= 0, local <= clip.duration.seconds else { errorMessage = "Move the playhead inside the clip to add a keyframe."; return }
        updateClip(clip.id, "Keyframe") { c in
            var t = c.animations[key] ?? KeyframeTrack()
            if t.keys.contains(where: { abs($0.time - local) < 0.02 }) { t.remove(at: local) } else { t.set(Keyframe(local, value, .easeInOut)) }
            c.animations[key] = t.keys.isEmpty ? nil : t
        }
    }
    /// Sets a property: writes a keyframe if the property is animated, otherwise the base value.
    func setProperty(_ clip: Clip, key: String, value: Double, base: @escaping (inout Clip, Double) -> Void) {
        let local = min(max(0, (playhead - clip.start).seconds), clip.duration.seconds)
        updateClip(clip.id, "Adjust", coalescing: "\(clip.id)\(key)") { c in
            if var t = c.animations[key] {
                let interp = t.keys.first { abs($0.time - local) < 0.02 }?.interpolation ?? .easeInOut
                t.set(Keyframe(local, value, interp), tolerance: 0.02)
                c.animations[key] = t
            } else { base(&c, value) }
        }
    }
    func jumpKeyframe(_ clip: Clip, forward: Bool) {
        let local = (playhead - clip.start).seconds
        let times = clip.animations.values.flatMap { $0.keys.map(\.time) }.sorted()
        if let t = forward ? times.first(where: { $0 > local + 0.02 }) : times.last(where: { $0 < local - 0.02 }) { seek(to: clip.start + .s(t)) }
    }

    // MARK: Background jobs

    func run(_ label: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { errorMessage = "Wait for the current task to finish first."; return }
        busy = label
        job = Task { [weak self] in
            do { try await work() } catch is CancellationError {} catch { self?.errorMessage = error.localizedDescription }
            self?.busy = nil
            if let self, self.duckMusicAfterCurrentJob { self.duckMusicAfterCurrentJob = false; self.duckMusic() }
        }
    }
    func cancelJob() { job?.cancel() }
}
