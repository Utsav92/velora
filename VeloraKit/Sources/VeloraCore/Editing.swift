import CoreMedia
import Foundation

public enum EditError: Error, LocalizedError, Equatable {
    case clipNotFound, trackNotFound, trackLocked, outOfRange, overlap, incompatibleTrack, insufficientMedia
    public var errorDescription: String? {
        switch self {
        case .clipNotFound: "That clip no longer exists."
        case .trackNotFound: "That track no longer exists."
        case .trackLocked: "The track is locked."
        case .outOfRange: "That position is outside the clip."
        case .overlap: "That would overlap another clip on this track."
        case .incompatibleTrack: "That kind of clip can't go on this track."
        case .insufficientMedia: "There isn't enough source media for that edit."
        }
    }
}

public enum Edge: Sendable { case leading, trailing }

/// Every timeline mutation. Pure value transforms on `Project`, so they are trivially undoable and testable.
public enum EditCommand: Sendable {
    case insert(Clip, track: UUID, ripple: Bool)
    case overwrite(Clip, track: UUID)
    case split(Set<UUID>, at: CMTime)
    case trim(UUID, Edge, to: CMTime)
    case move(UUID, to: CMTime, track: UUID)
    case delete(Set<UUID>, ripple: Bool)
    case duplicate(Set<UUID>)
    case removeGaps(track: UUID)
    case setSpeed(UUID, SpeedCurve, duration: CMTime)
    case freezeFrame(UUID, at: CMTime, duration: CMTime)
    case detachAudio(UUID)
    case rippleDeleteRanges([CMTimeRange])

    public var name: String {
        switch self {
        case .insert: "Insert Clip"
        case .overwrite: "Overwrite Clip"
        case .split: "Split"
        case .trim: "Trim"
        case .move: "Move Clip"
        case let .delete(_, ripple): ripple ? "Ripple Delete" : "Delete"
        case .duplicate: "Duplicate"
        case .removeGaps: "Remove Gaps"
        case .setSpeed: "Change Speed"
        case .freezeFrame: "Freeze Frame"
        case .detachAudio: "Detach Audio"
        case .rippleDeleteRanges: "Remove Sections"
        }
    }

    /// Applies atomically: on throw, `project` is unchanged.
    public func apply(to project: inout Project) throws {
        var p = project
        try perform(&p)
        p.normalizeTransitions()
        p.modified = Date()
        project = p
    }

    private func perform(_ p: inout Project) throws {
        let rate = p.settings.frameRate
        func editableTrack(_ id: UUID) throws -> Int {
            guard let i = p.tracks.firstIndex(where: { $0.id == id }) else { throw EditError.trackNotFound }
            if p.tracks[i].locked { throw EditError.trackLocked }
            return i
        }
        func locate(_ id: UUID) throws -> (track: Int, clip: Int) {
            guard let l = p.location(of: id) else { throw EditError.clipNotFound }
            if p.tracks[l.track].locked { throw EditError.trackLocked }
            return l
        }
        func check(_ clip: Clip, fits kind: TrackKind) throws {
            let ok = switch clip.kind {
            case .video, .image, .solid: kind == .video
            case .audio: kind == .audio
            case .text: kind == .text || kind == .caption
            case .adjustment: kind == .adjustment
            }
            if !ok { throw EditError.incompatibleTrack }
            if clip.duration <= .zero || clip.start < .zero { throw EditError.outOfRange }
        }

        switch self {
        case let .insert(clip, trackID, ripple):
            let t = try editableTrack(trackID)
            try check(clip, fits: p.tracks[t].kind)
            if ripple {
                if let hit = p.tracks[t].clips.first(where: { $0.start < clip.start && clip.start < $0.end }) {
                    Self.splitClip(&p, track: t, id: hit.id, at: clip.start)
                }
                for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].start >= clip.start {
                    p.tracks[t].clips[i].start = p.tracks[t].clips[i].start + clip.duration
                }
            } else if p.tracks[t].clips.contains(where: { $0.start < clip.end && clip.start < $0.end }) {
                throw EditError.overlap
            }
            p.tracks[t].clips.append(clip)
            p.tracks[t].sortClips()

        case let .overwrite(clip, trackID):
            let t = try editableTrack(trackID)
            try check(clip, fits: p.tracks[t].kind)
            Self.clear(&p, track: t, range: clip.range)
            p.tracks[t].clips.append(clip)
            p.tracks[t].sortClips()

        case let .split(ids, time):
            let at = rate.quantize(time)
            var didSplit = false
            var newLinks: [UUID: UUID] = [:]
            for id in ids {
                let l = try locate(id)
                let c = p.tracks[l.track].clips[l.clip]
                guard at > c.start, at < c.end else { continue }
                let rightID = Self.splitClip(&p, track: l.track, id: id, at: at)
                if let link = c.linkID, let r = p.location(of: rightID) {
                    let fresh = newLinks[link] ?? UUID()
                    newLinks[link] = fresh
                    p.tracks[r.track].clips[r.clip].linkID = fresh
                }
                didSplit = true
            }
            if !didSplit { throw EditError.outOfRange }

        case let .trim(id, edge, time):
            let l = try locate(id)
            var c = p.tracks[l.track].clips[l.clip]
            let to = rate.quantize(time)
            let mediaDuration = c.usesSource ? p.media(c.mediaID)?.duration : nil
            let others = p.tracks[l.track].clips.filter { $0.id != id }
            switch edge {
            case .leading:
                guard to < c.end, to >= .zero else { throw EditError.outOfRange }
                if others.contains(where: { $0.end > to && $0.start < c.start }) { throw EditError.overlap }
                let delta = (to - c.start).seconds
                if let md = mediaDuration, !c.freezeFrame {
                    let used = delta >= 0 ? c.speed.sourceOffset(at: delta) : delta * c.speed.speed(at: 0)
                    if c.reversed {
                        if (c.sourceStart + c.sourceDuration - .s(used)) > md + .s(0.001) { throw EditError.insufficientMedia }
                    } else {
                        let s = c.sourceStart + .s(used)
                        if s < .s(-0.001) { throw EditError.insufficientMedia }
                        c.sourceStart = max(.zero, s)
                    }
                }
                c.animations = c.animations.mapValues { $0.rebased(by: delta) }
                c.speed = c.speed.rebased(by: delta)
                c.duration = c.end - to
                c.start = to
            case .trailing:
                guard to > c.start else { throw EditError.outOfRange }
                if others.contains(where: { $0.start < to && $0.start >= c.end }) { throw EditError.overlap }
                let newDuration = to - c.start
                if let md = mediaDuration, !c.freezeFrame {
                    let need = c.speed.sourceOffset(at: newDuration.seconds)
                    if c.reversed {
                        let s = c.sourceStart + c.sourceDuration - .s(need)
                        if s < .s(-0.001) { throw EditError.insufficientMedia }
                        c.sourceStart = max(.zero, s)
                    } else if c.sourceStart.seconds + need > md.seconds + 0.001 {
                        throw EditError.insufficientMedia
                    }
                }
                c.duration = newDuration
            }
            p.tracks[l.track].clips[l.clip] = c
            p.tracks[l.track].sortClips()

        case let .move(id, time, trackID):
            let l = try locate(id)
            let dest = try editableTrack(trackID)
            var c = p.tracks[l.track].clips[l.clip]
            let delta = max(.zero, rate.quantize(time)) - c.start
            c.start = c.start + delta
            try check(c, fits: p.tracks[dest].kind)
            p.tracks[l.track].clips.remove(at: l.clip)
            if p.tracks[dest].clips.contains(where: { $0.start < c.end && c.start < $0.end }) { throw EditError.overlap }
            p.tracks[dest].clips.append(c)
            p.tracks[dest].sortClips()
            // Linked partners keep their relative position.
            if let link = c.linkID {
                for t in p.tracks.indices {
                    for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].linkID == link && p.tracks[t].clips[i].id != id {
                        if p.tracks[t].locked { throw EditError.trackLocked }
                        p.tracks[t].clips[i].start = p.tracks[t].clips[i].start + delta
                        let moved = p.tracks[t].clips[i]
                        if moved.start < .zero || p.tracks[t].clips.contains(where: { $0.id != moved.id && $0.start < moved.end && moved.start < $0.end }) {
                            throw EditError.overlap
                        }
                    }
                    p.tracks[t].sortClips()
                }
            }

        case let .delete(ids, ripple):
            var all = ids
            for id in ids {
                _ = try locate(id)
                if let link = p.clip(id)?.linkID {
                    all.formUnion(p.tracks.flatMap(\.clips).filter { $0.linkID == link }.map(\.id))
                }
            }
            for t in p.tracks.indices {
                let removed = p.tracks[t].clips.filter { all.contains($0.id) }
                guard !removed.isEmpty else { continue }
                if p.tracks[t].locked { throw EditError.trackLocked }
                p.tracks[t].clips.removeAll { all.contains($0.id) }
                if ripple {
                    for r in removed.sorted(by: { $0.start > $1.start }) {
                        for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].start >= r.end {
                            p.tracks[t].clips[i].start = p.tracks[t].clips[i].start - r.duration
                        }
                    }
                }
            }

        case let .duplicate(ids):
            for id in ids {
                let l = try locate(id)
                var c = p.tracks[l.track].clips[l.clip]
                c.id = UUID()
                c.linkID = nil
                // First free slot at or after the original's end.
                var start = c.end
                for o in p.tracks[l.track].clips where o.end > start {
                    if o.start < start + c.duration { start = o.end }
                }
                c.start = start
                p.tracks[l.track].clips.append(c)
                p.tracks[l.track].sortClips()
            }

        case let .removeGaps(trackID):
            let t = try editableTrack(trackID)
            var cursor = CMTime.zero
            for i in p.tracks[t].clips.indices {
                p.tracks[t].clips[i].start = cursor
                cursor = p.tracks[t].clips[i].end
            }

        case let .setSpeed(id, curve, duration):
            let l = try locate(id)
            let link = p.tracks[l.track].clips[l.clip].linkID
            let d = max(rate.frameDuration, rate.quantize(duration))
            for t in p.tracks.indices {
                for i in p.tracks[t].clips.indices {
                    var c = p.tracks[t].clips[i]
                    guard c.id == id || (link != nil && c.linkID == link) else { continue }
                    c.speed = curve
                    c.duration = d
                    if let md = p.media(c.mediaID)?.duration, c.sourceStart + c.sourceDuration > md + .s(0.05) {
                        throw EditError.insufficientMedia
                    }
                    if p.tracks[t].clips.contains(where: { $0.id != c.id && $0.start < c.end && c.start < $0.end }) {
                        throw EditError.overlap
                    }
                    p.tracks[t].clips[i] = c
                }
            }

        case let .freezeFrame(id, time, duration):
            let l = try locate(id)
            let c = p.tracks[l.track].clips[l.clip]
            guard c.kind == .video else { throw EditError.incompatibleTrack }
            let at = rate.quantize(time)
            guard at >= c.start, at < c.end else { throw EditError.outOfRange }
            var frozen = c
            frozen.id = UUID()
            frozen.name = c.name + " (freeze)"
            frozen.linkID = nil
            frozen.sourceStart = c.sourceTime(at: at)
            frozen.freezeFrame = true
            frozen.reversed = false
            frozen.speed = .constant(1)
            frozen.animations = [:]
            frozen.start = at
            frozen.duration = duration
            if at > c.start { Self.splitClip(&p, track: l.track, id: id, at: at) }
            for i in p.tracks[l.track].clips.indices where p.tracks[l.track].clips[i].start >= at {
                p.tracks[l.track].clips[i].start = p.tracks[l.track].clips[i].start + duration
            }
            p.tracks[l.track].clips.append(frozen)
            p.tracks[l.track].sortClips()

        case let .detachAudio(id):
            let l = try locate(id)
            var c = p.tracks[l.track].clips[l.clip]
            guard c.kind == .video, !c.freezeFrame, p.media(c.mediaID)?.hasAudio == true, !c.audio.muted else { throw EditError.incompatibleTrack }
            var a = c
            a.id = UUID()
            a.kind = .audio
            a.effects = []; a.masks = []; a.grade = ColorGrade(); a.background = BackgroundRemoval()
            a.animations = c.animations.filter { $0.key == "volume" }
            a.linkID = nil
            c.audio.muted = true
            p.tracks[l.track].clips[l.clip] = c
            if let t = p.tracks.indices.first(where: { i in
                p.tracks[i].kind == .audio && !p.tracks[i].locked && !p.tracks[i].clips.contains { $0.start < a.end && a.start < $0.end }
            }) {
                p.tracks[t].clips.append(a)
                p.tracks[t].sortClips()
            } else {
                let n = p.tracks.filter { $0.kind == .audio }.count + 1
                p.tracks.append(Track(kind: .audio, name: "A\(n)", clips: [a]))
            }

        case let .rippleDeleteRanges(ranges):
            if p.tracks.contains(where: { $0.locked && !$0.clips.isEmpty }) { throw EditError.trackLocked }
            // Right-to-left so earlier ranges stay valid. Applies to all tracks to preserve sync.
            var merged: [CMTimeRange] = []
            for r in ranges.sorted(by: { $0.start < $1.start }) {
                let q = CMTimeRange(start: rate.quantize(r.start), end: rate.quantize(r.end))
                guard q.duration > .zero else { continue }
                if let last = merged.last, last.end >= q.start {
                    merged[merged.count - 1] = last.union(q)
                } else { merged.append(q) }
            }
            for r in merged.reversed() {
                for t in p.tracks.indices {
                    Self.clear(&p, track: t, range: r)
                    for i in p.tracks[t].clips.indices where p.tracks[t].clips[i].start >= r.end {
                        p.tracks[t].clips[i].start = p.tracks[t].clips[i].start - r.duration
                    }
                }
                p.markers = p.markers.compactMap {
                    var m = $0
                    if r.containsTime(m.time) { return nil }
                    if m.time >= r.end { m.time = m.time - r.duration }
                    return m
                }
            }
        }
    }

    /// Splits clip `id` at project time `at` (strictly inside it) and returns the right half's id.
    @discardableResult
    static func splitClip(_ p: inout Project, track t: Int, id: UUID, at: CMTime) -> UUID {
        let i = p.tracks[t].clips.firstIndex { $0.id == id }!
        let c = p.tracks[t].clips[i]
        let cut = (at - c.start).seconds
        var left = c, right = c
        right.id = UUID()
        left.duration = at - c.start
        right.start = at
        right.duration = c.end - at
        right.animations = c.animations.mapValues { $0.rebased(by: cut) }
        right.speed = c.speed.rebased(by: cut)
        if c.usesSource && !c.freezeFrame {
            if c.reversed {
                left.sourceStart = c.sourceStart + c.sourceDuration - .s(c.speed.sourceOffset(at: cut))
            } else {
                right.sourceStart = c.sourceStart + .s(c.speed.sourceOffset(at: cut))
            }
        }
        left.audio.fadeOut = 0
        right.audio.fadeIn = 0
        if var text = c.text, !text.words.isEmpty {
            text.words = c.text!.words.filter { $0.start < cut }
            left.text = text
            text.words = c.text!.words.filter { $0.start >= cut }.map { CaptionWord($0.text, $0.start - cut, $0.end - cut) }
            right.text = text
        }
        for j in p.tracks[t].transitions.indices where p.tracks[t].transitions[j].leftID == id {
            p.tracks[t].transitions[j].leftID = right.id
        }
        p.tracks[t].clips[i] = left
        p.tracks[t].clips.insert(right, at: i + 1)
        return right.id
    }

    /// Removes all clip material inside `range` on one track, splitting at the boundaries.
    static func clear(_ p: inout Project, track t: Int, range: CMTimeRange) {
        for edge in [range.start, range.end] {
            if let hit = p.tracks[t].clips.first(where: { $0.start < edge && edge < $0.end }) {
                splitClip(&p, track: t, id: hit.id, at: edge)
            }
        }
        p.tracks[t].clips.removeAll { $0.start >= range.start && $0.end <= range.end }
    }
}

/// Undo/redo history. Snapshots are cheap because `Project` is a copy-on-write value.
public struct EditHistory: Sendable {
    private var undoStack: [(name: String, state: Project)] = []
    private var redoStack: [(name: String, state: Project)] = []
    private var coalesceKey: String?
    public private(set) var project: Project
    public init(_ project: Project) { self.project = project }

    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }

    public mutating func perform(_ command: EditCommand) throws {
        let before = project
        try command.apply(to: &project)
        record(command.name, before)
    }
    /// Free-form property edit. Consecutive edits with the same `coalescing` key (a slider drag) form one undo step.
    public mutating func mutate(_ name: String, coalescing key: String? = nil, _ body: (inout Project) throws -> Void) rethrows {
        let before = project
        var p = project
        try body(&p)
        guard p != before else { return }
        p.modified = Date()
        project = p
        if let key, key == coalesceKey { redoStack.removeAll(); return }
        record(name, before)
        coalesceKey = key
    }
    public mutating func endCoalescing() { coalesceKey = nil }
    private mutating func record(_ name: String, _ before: Project) {
        coalesceKey = nil
        undoStack.append((name, before))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    public mutating func undo() {
        guard let e = undoStack.popLast() else { return }
        coalesceKey = nil
        redoStack.append((e.name, project))
        project = e.state
    }
    public mutating func redo() {
        guard let e = redoStack.popLast() else { return }
        coalesceKey = nil
        undoStack.append((e.name, project))
        project = e.state
    }
}

/// Magnetic snapping against clip edges, markers and the playhead.
public enum Snapping {
    public static func snap(_ t: CMTime, in p: Project, excluding: Set<UUID> = [], playhead: CMTime?, tolerance: CMTime) -> CMTime {
        var candidates: [CMTime] = [.zero] + p.markers.map(\.time)
        if let playhead { candidates.append(playhead) }
        for c in p.tracks.flatMap(\.clips) where !excluding.contains(c.id) { candidates += [c.start, c.end] }
        guard let best = candidates.min(by: { abs(($0 - t).seconds) < abs(($1 - t).seconds) }),
              abs((best - t).seconds) <= tolerance.seconds else { return t }
        return best
    }
}
