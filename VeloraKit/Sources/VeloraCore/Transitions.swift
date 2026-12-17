import CoreMedia
import Foundation

public enum TransitionKind: String, Codable, CaseIterable, Sendable {
    // Order is the shader ID in Transitions.metal.
    case crossDissolve = "Cross dissolve", fadeBlack = "Fade to black", fadeWhite = "Fade to white", dipColor = "Dip to color"
    case pushLeft = "Push left", pushRight = "Push right", slideUp = "Slide up", slideDown = "Slide down", wipe = "Wipe", zoom = "Zoom"
    case motionBlur = "Motion blur", filmBurn = "Film burn", lightLeak = "Light leak", lensFlare = "Lens flare", whipPan = "Whip pan"
    case cameraShake = "Camera shake", smoothZoom = "Smooth zoom", defocus = "Defocus", flash = "Flash"
    case glitch = "Glitch", rgbSplit = "RGB split", pixelDissolve = "Pixel dissolve", circle = "Circular reveal", radial = "Radial wipe"
    case spin = "Spin", flip = "Flip", pageCurl = "Page curl", mosaic = "Mosaic", liquid = "Liquid distortion"
    public var shaderID: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }
    public var group: String {
        switch shaderID { case ..<10: "Basic"; case ..<19: "Cinematic"; default: "Creative" }
    }
}

/// A transition sits on the cut between two adjacent clips, centred on it. It borrows source handles from
/// both clips, so adding one never changes clip positions or project duration.
public struct Transition: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var kind: TransitionKind
    public var leftID: UUID
    public var rightID: UUID
    public var duration: CMTime
    public var intensity = 0.5
    public var direction = 0.0     // turns, 0 = rightward
    public var reverse = false
    public var easing = Interpolation.easeInOut
    public var audioCrossfade = true
    public var color = RGBA(0.55, 0.36, 0.96)
    public init(kind: TransitionKind, leftID: UUID, rightID: UUID, duration: CMTime) {
        self.kind = kind; self.leftID = leftID; self.rightID = rightID; self.duration = duration
    }
}

extension Project {
    /// Longest legal duration for a transition between two adjacent clips (limited by handles and clip lengths).
    public func maxTransitionDuration(leftID: UUID, rightID: UUID) -> CMTime {
        guard let l = clip(leftID), let r = clip(rightID), l.end == r.start else { return .zero }
        func handle(_ c: Clip, tail: Bool) -> Double {
            guard c.kind == .video, !c.freezeFrame, let m = media(c.mediaID) else { return .infinity }
            let afterSource = (m.duration - c.sourceStart - c.sourceDuration).seconds
            let beforeSource = c.sourceStart.seconds
            let speed = c.speed.speed(at: tail ? c.duration.seconds : 0)
            return max(0, (tail != c.reversed ? afterSource : beforeSource) / speed)
        }
        let half = min(handle(l, tail: true), handle(r, tail: false), l.duration.seconds / 2, r.duration.seconds / 2)
        return settings.frameRate.time(ofFrame: Int64((half * settings.frameRate.fps + 1e-6).rounded(.down)) * 2)
    }

    /// Drops transitions whose clips no longer touch, and clamps the rest to what is currently legal.
    public mutating func normalizeTransitions() {
        for t in tracks.indices {
            var seen = Set<UUID>()
            tracks[t].transitions = tracks[t].transitions.compactMap { tr in
                let maxD = maxTransitionDuration(leftID: tr.leftID, rightID: tr.rightID)
                guard maxD > .zero, tracks[t].clips.contains(where: { $0.id == tr.leftID }),
                      seen.insert(tr.leftID).inserted else { return nil }
                var out = tr
                out.duration = min(tr.duration, maxD)
                return out.duration > .zero ? out : nil
            }
        }
    }
}
