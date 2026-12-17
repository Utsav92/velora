import CoreMedia
import Foundation
import Testing
@testable import VeloraCore

func t(_ s: Double) -> CMTime { .s(s) }

func fixture(clips: Int = 2) -> (Project, UUID) {
    var p = Project(name: "T")
    let m = MediaItem(name: "a", kind: .video, path: "a.mov", duration: t(100), hasAudio: true)
    p.media = [m]
    let v = p.tracks.firstIndex { $0.name == "V1" }!
    p.tracks[v].clips = (0..<clips).map {
        Clip(kind: .video, name: "c\($0)", mediaID: m.id, start: t(Double($0) * 10), duration: t(10), sourceStart: t(20 + Double($0) * 30))
    }
    return (p, p.tracks[v].id)
}
func clips(_ p: Project, _ track: UUID) -> [Clip] { p.tracks.first { $0.id == track }!.clips }

@Suite struct TimeTests {
    @Test func fractionalRatesAreExact() {
        let r = FrameRate.f29_97
        #expect(r.time(ofFrame: 30000) == CMTime(value: 1001, timescale: 1))
        for f: Int64 in [0, 1, 7, 1799, 107_892] { #expect(r.frame(at: r.time(ofFrame: f)) == f) }
    }
    @Test func timecode() { #expect(FrameRate.f25.timecode(t(3723.2)) == "01:02:03:05") }
    @Test func scaleRoundTrip() {
        let s = TimelineScale(pointsPerSecond: 87)
        #expect(s.time(x: s.x(FrameRate.f24.time(ofFrame: 99)), rate: .f24) == FrameRate.f24.time(ofFrame: 99))
    }
    @Test func cmtimeCodable() throws {
        let x = CMTime(value: 1001, timescale: 30000)
        #expect(try JSONDecoder().decode(CMTime.self, from: JSONEncoder().encode(x)) == x)
    }
}

@Suite struct EditTests {
    @Test func splitKeepsSourceContinuity() throws {
        var (p, v) = fixture(clips: 1)
        let id = clips(p, v)[0].id
        try EditCommand.split([id], at: t(4)).apply(to: &p)
        let c = clips(p, v)
        #expect(c.count == 2)
        #expect(c[0].end == c[1].start)
        #expect(abs(c[1].sourceStart.seconds - 24) < 1e-4)
    }
    @Test func splitReversedClip() throws {
        var (p, v) = fixture(clips: 1)
        p.tracks[p.tracks.firstIndex { $0.id == v }!].clips[0].reversed = true
        let orig = clips(p, v)[0]
        try EditCommand.split([orig.id], at: t(4)).apply(to: &p)
        let c = clips(p, v)
        for x in [1.0, 3.5, 6, 9] {
            let owner = c.first { $0.range.containsTime(t(x)) }!
            #expect(abs(owner.sourceTime(at: t(x)).seconds - orig.sourceTime(at: t(x)).seconds) < 1e-3)
        }
    }
    @Test func splitRampPreservesMapping() throws {
        var (p, v) = fixture(clips: 1)
        p.tracks[p.tracks.firstIndex { $0.id == v }!].clips[0].speed = SpeedCurve([.init(0, 0.5), .init(10, 2)])
        let orig = clips(p, v)[0]
        try EditCommand.split([orig.id], at: t(6)).apply(to: &p)
        let right = clips(p, v)[1]
        #expect(abs(right.sourceTime(at: t(8.5)).seconds - orig.sourceTime(at: t(8.5)).seconds) < 1e-3)
    }
    @Test func rippleDelete() throws {
        var (p, v) = fixture(clips: 3)
        try EditCommand.delete([clips(p, v)[0].id], ripple: true).apply(to: &p)
        #expect(clips(p, v).map(\.start) == [t(0), t(10)])
    }
    @Test func insertRippleSplitsUnderlyingClip() throws {
        var (p, v) = fixture(clips: 1)
        let n = Clip(kind: .solid, name: "s", start: t(5), duration: t(2))
        try EditCommand.insert(n, track: v, ripple: true).apply(to: &p)
        #expect(clips(p, v).map(\.start.seconds) == [0, 5, 7])
        #expect(p.duration == t(12))
    }
    @Test func insertWithoutRippleRejectsOverlap() {
        var (p, v) = fixture(clips: 1)
        let before = p
        let n = Clip(kind: .solid, name: "s", start: t(5), duration: t(2))
        #expect(throws: EditError.overlap) { try EditCommand.insert(n, track: v, ripple: false).apply(to: &p) }
        #expect(p == before)
    }
    @Test func overwritePunchesHole() throws {
        var (p, v) = fixture(clips: 1)
        try EditCommand.overwrite(Clip(kind: .solid, name: "s", start: t(3), duration: t(2)), track: v).apply(to: &p)
        #expect(clips(p, v).map(\.duration.seconds) == [3, 2, 5])
    }
    @Test func trimRespectsMediaBounds() throws {
        var (p, v) = fixture(clips: 1)
        let id = clips(p, v)[0].id
        #expect(throws: EditError.insufficientMedia) { try EditCommand.trim(id, .trailing, to: t(95)).apply(to: &p) }
        try EditCommand.trim(id, .leading, to: t(2)).apply(to: &p)
        #expect(abs(clips(p, v)[0].sourceStart.seconds - 22) < 1e-4)
    }
    @Test func lockedTrack() {
        var (p, v) = fixture(clips: 1)
        p.tracks[p.tracks.firstIndex { $0.id == v }!].locked = true
        let id = clips(p, v)[0].id
        #expect(throws: EditError.trackLocked) { try EditCommand.delete([id], ripple: false).apply(to: &p) }
    }
    @Test func moveRejectsIncompatibleTrack() {
        var (p, v) = fixture(clips: 1)
        let a = p.tracks.first { $0.kind == .audio }!.id
        let before = p
        #expect(throws: EditError.incompatibleTrack) { try EditCommand.move(clips(p, v)[0].id, to: t(0), track: a).apply(to: &p) }
        #expect(p == before)
    }
    @Test func linkedClipsMoveTogether() throws {
        var (p, v) = fixture(clips: 1)
        let link = UUID()
        let vi = p.tracks.firstIndex { $0.id == v }!
        p.tracks[vi].clips[0].linkID = link
        var a = Clip(kind: .audio, name: "a", mediaID: p.media[0].id, start: t(0), duration: t(10))
        a.linkID = link
        let ai = p.tracks.firstIndex { $0.kind == .audio }!
        p.tracks[ai].clips = [a]
        try EditCommand.move(p.tracks[vi].clips[0].id, to: t(7), track: v).apply(to: &p)
        #expect(p.tracks[ai].clips[0].start == t(7))
    }
    @Test func removeGaps() throws {
        var (p, v) = fixture(clips: 3)
        try EditCommand.delete([clips(p, v)[1].id], ripple: false).apply(to: &p)
        try EditCommand.removeGaps(track: v).apply(to: &p)
        #expect(clips(p, v).map(\.start) == [t(0), t(10)])
    }
    @Test func freezeFrameInsertsHold() throws {
        var (p, v) = fixture(clips: 1)
        try EditCommand.freezeFrame(clips(p, v)[0].id, at: t(4), duration: t(2)).apply(to: &p)
        let c = clips(p, v)
        #expect(c.map(\.start.seconds) == [0, 4, 6])
        #expect(c[1].freezeFrame)
        #expect(abs(c[1].sourceStart.seconds - 24) < 1e-3)
    }
    @Test func detachAudio() throws {
        var (p, v) = fixture(clips: 1)
        try EditCommand.detachAudio(clips(p, v)[0].id).apply(to: &p)
        #expect(clips(p, v)[0].audio.muted)
        #expect(p.tracks.filter { $0.kind == .audio }.flatMap(\.clips).count == 1)
    }
    @Test func rippleDeleteRangesKeepsSync() throws {
        var (p, v) = fixture(clips: 2)
        let ai = p.tracks.firstIndex { $0.kind == .audio }!
        p.tracks[ai].clips = [Clip(kind: .audio, name: "a", mediaID: p.media[0].id, start: t(0), duration: t(20))]
        p.markers = [Marker(time: t(15), name: "m")]
        try EditCommand.rippleDeleteRanges([CMTimeRange(start: t(2), end: t(4)), CMTimeRange(start: t(12), end: t(13))]).apply(to: &p)
        #expect(abs(p.duration.seconds - 17) < 1e-6)
        #expect(abs(clips(p, v).last!.end.seconds - 17) < 1e-6)
        #expect(abs(p.markers[0].time.seconds - 12) < 1e-6)
    }
    @Test func undoRedo() throws {
        let (p, v) = fixture(clips: 2)
        var h = EditHistory(p)
        try h.perform(.delete([clips(p, v)[0].id], ripple: true))
        let after = h.project
        h.undo()
        #expect(h.project == p)
        h.redo()
        #expect(h.project == after)
    }
    @Test func sliderDragIsOneUndoStep() {
        let (p, _) = fixture()
        var h = EditHistory(p)
        for i in 1...20 { h.mutate("Volume", coalescing: "vol") { $0.tracks[4].clips[0].audio.volume = Double(i) / 40 } }
        h.undo()
        #expect(h.project == p)
    }
}

@Suite struct TransitionTests {
    @Test func clampedToHandles() {
        var (p, v) = fixture(clips: 2)
        let i = p.tracks.firstIndex { $0.id == v }!
        p.tracks[i].clips[1].sourceStart = t(0.5)
        let c = p.tracks[i].clips
        #expect(abs(p.maxTransitionDuration(leftID: c[0].id, rightID: c[1].id).seconds - 1) < 0.04)
    }
    @Test func droppedWhenClipsSeparate() throws {
        var (p, v) = fixture(clips: 2)
        let i = p.tracks.firstIndex { $0.id == v }!
        let c = p.tracks[i].clips
        p.tracks[i].transitions = [Transition(kind: .wipe, leftID: c[0].id, rightID: c[1].id, duration: t(1))]
        try EditCommand.move(c[1].id, to: t(15), track: v).apply(to: &p)
        #expect(p.tracks[i].transitions.isEmpty)
    }
    @Test func survivesSplitOfLeftClip() throws {
        var (p, v) = fixture(clips: 2)
        let i = p.tracks.firstIndex { $0.id == v }!
        let c = p.tracks[i].clips
        p.tracks[i].transitions = [Transition(kind: .wipe, leftID: c[0].id, rightID: c[1].id, duration: t(1))]
        try EditCommand.split([c[0].id], at: t(5)).apply(to: &p)
        #expect(p.tracks[i].transitions.first?.leftID == p.tracks[i].clips[1].id)
    }
    @Test func noNegativeDuration() {
        var (p, v) = fixture(clips: 2)
        let i = p.tracks.firstIndex { $0.id == v }!
        let c = p.tracks[i].clips
        p.tracks[i].transitions = [Transition(kind: .wipe, leftID: c[0].id, rightID: c[1].id, duration: t(-1))]
        p.normalizeTransitions()
        #expect(p.tracks[i].transitions.isEmpty)
    }
}

@Suite struct AnimationTests {
    @Test func interpolation() {
        let k = KeyframeTrack([Keyframe(0, 0), Keyframe(2, 10, .hold), Keyframe(4, 20)])
        #expect(k.value(at: 1) == 5)
        #expect(k.value(at: 3) == 10)
        #expect(k.value(at: 9) == 20)
    }
    @Test func easeInOutIsSymmetric() {
        #expect(abs(Interpolation.easeInOut.map(0.5) - 0.5) < 1e-6)
        #expect(Interpolation.easeIn.map(0.25) < 0.25)
    }
    @Test func integralOfLinearRamp() {
        let s = SpeedCurve([.init(0, 1), .init(4, 3)])
        #expect(abs(s.sourceOffset(at: 4) - 8) < 1e-9)
        #expect(abs(s.sourceOffset(at: 6) - 14) < 1e-9)
        #expect(abs(s.timelineTime(forSourceOffset: 8) - 4) < 1e-6)
    }
    @Test(arguments: SpeedCurve.Preset.allCases) func presetsConsumeExactSource(_ p: SpeedCurve.Preset) {
        let r = SpeedCurve.preset(p, sourceSeconds: 7)
        #expect(abs(r.curve.sourceOffset(at: r.duration) - 7) < 1e-6)
    }
}

@Suite struct FormatTests {
    @Test func cube() throws {
        let body = (0..<8).map { "\($0 & 1) \(($0 >> 1) & 1) \($0 >> 2)" }.joined(separator: "\n")
        #expect(try CubeLUT(text: "TITLE \"x\"\nLUT_3D_SIZE 2\n" + body).data.count == 32)
        #expect(throws: CubeLUT.ParseError.self) { try CubeLUT(text: "LUT_3D_SIZE 3\n" + body) }
        #expect(throws: CubeLUT.ParseError.self) { try CubeLUT(text: "LUT_3D_SIZE 2\nDOMAIN_MAX 4 4 4\n" + body) }
        #expect(throws: CubeLUT.ParseError.self) { try CubeLUT(text: body) }
    }
    @Test func srtAndVtt() {
        var p = Project(name: "c")
        var c = Clip(kind: .text, name: "c", start: t(1.5), duration: t(2.25))
        c.text = TextSpec("Hello <world>")
        p.tracks[0].clips = [c]
        #expect(Captions.srt(p) == "1\n00:00:01,500 --> 00:00:03,750\nHello <world>\n")
        #expect(Captions.webVTT(p).contains("00:00:01.500 --> 00:00:03.750\nHello &lt;world&gt;"))
    }
    @Test func segmentation() {
        let w = [TimedWord("Hello", 0, 0.4), TimedWord("there.", 0.4, 0.8), TimedWord("New", 0.9, 1.1), TimedWord("line", 1.1, 1.4), TimedWord("later", 3, 3.4)]
        #expect(Captions.segment(w).map { $0.map(\.text).joined(separator: " ") } == ["Hello there.", "New line", "later"])
    }
    @Test func projectRoundTrip() throws {
        var (p, _) = fixture()
        p.tracks[4].clips[0].effects = [EffectInstance(EffectLibrary.effect("film-grain")!)]
        p.tracks[4].clips[0].animations["x"] = KeyframeTrack([Keyframe(0, 0, .bezier(0.2, 0, 0.8, 1)), Keyframe(2, 1)])
        p.modified = Date(timeIntervalSince1970: 1000)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
    }
    @Test func effectIdentifiersUnique() {
        #expect(Set(EffectLibrary.all.map(\.identifier)).count == EffectLibrary.all.count)
        #expect(Set(EffectLibrary.all.map(\.shaderID)).count == EffectLibrary.all.count)
    }
}
