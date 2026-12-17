import Foundation

/// One-tap animations. Each produces ordinary keyframes, so the result can be edited in the graph editor.
public enum AnimationPreset: String, CaseIterable, Sendable {
    case bounceIn = "Bounce In", pop = "Pop", slideLeft = "Slide from Left", slideRight = "Slide from Right"
    case drop = "Drop", spinIn = "Spin In", flipIn = "3D Flip In", fadeIn = "Fade In"
    case fadeOut = "Fade Out", zoomOut = "Zoom Out", float = "Float", wiggle = "Wiggle"
    case pendulum = "Pendulum", orbit = "Orbit", kenBurns = "Ken Burns", tilt3D = "3D Sway"

    public static let keys = ["x", "y", "scale", "rotation", "opacity", "tiltX", "tiltY"]

    public func tracks(for clip: Clip) -> [String: KeyframeTrack] {
        let t = clip.transform, d = clip.duration.seconds
        let a = min(0.9, d * 0.45)
        func track(_ keys: [(Double, Double)], _ i: Interpolation = .easeInOut) -> KeyframeTrack {
            KeyframeTrack(keys.map { Keyframe($0.0, $0.1, i) })
        }
        func wave(_ amplitude: Double, period: Double, base: Double, phase: Double = 0) -> KeyframeTrack {
            let n = max(8, min(240, Int(d / period * 8)))
            return track((0...n).map { i in
                let time = d * Double(i) / Double(n)
                return (time, base + amplitude * sin(2 * .pi * time / period + phase))
            }, .linear)
        }
        switch self {
        case .bounceIn: return ["scale": track([(0, t.scale * 0.05), (a * 0.5, t.scale * 1.22), (a * 0.75, t.scale * 0.92), (a, t.scale)]), "opacity": track([(0, 0), (a * 0.3, t.opacity)])]
        case .pop: return ["scale": track([(0, t.scale * 0.6), (a * 0.6, t.scale * 1.1), (a, t.scale)], .easeOut), "opacity": track([(0, 0), (a * 0.4, t.opacity)])]
        case .slideLeft: return ["x": track([(0, t.x - 1.1), (a, t.x)], .easeOut)]
        case .slideRight: return ["x": track([(0, t.x + 1.1), (a, t.x)], .easeOut)]
        case .drop: return ["y": track([(0, t.y - 1.1), (a * 0.55, t.y + 0.05), (a * 0.78, t.y - 0.025), (a, t.y)])]
        case .spinIn: return ["rotation": track([(0, t.rotation - 360), (a, t.rotation)], .easeOut), "scale": track([(0, t.scale * 0.05), (a, t.scale)], .easeOut)]
        case .flipIn: return ["tiltY": track([(0, 88), (a, 0)], .easeOut), "opacity": track([(0, 0), (a * 0.35, t.opacity)])]
        case .fadeIn: return ["opacity": track([(0, 0), (a, t.opacity)])]
        case .fadeOut: return ["opacity": track([(d - a, t.opacity), (d, 0)])]
        case .zoomOut: return ["scale": track([(0, t.scale * 1.6), (a, t.scale)], .easeOut)]
        case .float: return ["y": wave(0.035, period: 2.4, base: t.y)]
        case .wiggle: return ["rotation": wave(5, period: 0.55, base: t.rotation), "x": wave(0.012, period: 0.37, base: t.x)]
        case .pendulum: return ["rotation": wave(14, period: 1.8, base: t.rotation)]
        case .orbit: return ["x": wave(0.14, period: 3, base: t.x, phase: .pi / 2), "y": wave(0.14, period: 3, base: t.y)]
        case .kenBurns: return ["scale": track([(0, t.scale), (d, t.scale * 1.25)]), "x": track([(0, t.x), (d, t.x - 0.04)]), "y": track([(0, t.y), (d, t.y - 0.03)])]
        case .tilt3D: return ["tiltY": wave(28, period: 3, base: 0), "tiltX": wave(10, period: 3, base: 0, phase: .pi / 2)]
        }
    }
}
