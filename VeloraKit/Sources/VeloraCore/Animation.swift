import Foundation

/// Timing model: keyframe times are **clip-local timeline seconds** (0 = the clip's left edge on the
/// timeline, after speed changes). Moving a clip moves its animation with it; splitting rebases it.
public enum Interpolation: Codable, Hashable, Sendable {
    case linear, easeIn, easeOut, easeInOut, hold
    case bezier(Double, Double, Double, Double)

    public func map(_ u: Double) -> Double {
        switch self {
        case .linear: u
        case .hold: 0
        case .easeIn: Self.solve(u, 0.42, 0, 1, 1)
        case .easeOut: Self.solve(u, 0, 0, 0.58, 1)
        case .easeInOut: Self.solve(u, 0.42, 0, 0.58, 1)
        case let .bezier(a, b, c, d): Self.solve(u, a, b, c, d)
        }
    }

    /// CSS-style cubic bezier. Fixed-iteration bisection keeps it deterministic.
    static func solve(_ x: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        func f(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let m = 1 - t
            return 3 * m * m * t * p1 + 3 * m * t * t * p2 + t * t * t
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if f(mid, min(max(x1, 0), 1), min(max(x2, 0), 1)) < x { lo = mid } else { hi = mid }
        }
        return f((lo + hi) / 2, y1, y2)
    }
}

public struct Keyframe: Codable, Hashable, Sendable {
    public var time: Double
    public var value: Double
    /// Interpolation from this keyframe to the next.
    public var interpolation: Interpolation
    public init(_ time: Double, _ value: Double, _ interpolation: Interpolation = .linear) {
        self.time = time; self.value = value; self.interpolation = interpolation
    }
}

public struct KeyframeTrack: Codable, Hashable, Sendable {
    public private(set) var keys: [Keyframe]
    public init(_ keys: [Keyframe] = []) { self.keys = keys.sorted { $0.time < $1.time } }

    public func value(at t: Double) -> Double? {
        guard let first = keys.first, let last = keys.last else { return nil }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].time <= t { lo = mid } else { hi = mid }
        }
        let a = keys[lo], b = keys[hi]
        return a.value + (b.value - a.value) * a.interpolation.map((t - a.time) / (b.time - a.time))
    }

    public mutating func set(_ key: Keyframe, tolerance: Double = 0.001) {
        keys.removeAll { abs($0.time - key.time) < tolerance }
        keys.append(key)
        keys.sort { $0.time < $1.time }
    }
    public mutating func remove(at time: Double, tolerance: Double = 0.02) {
        keys.removeAll { abs($0.time - time) < tolerance }
    }
    /// Rebase for a clip whose left edge moved right by `offset`, keeping the value at the new origin.
    public func rebased(by offset: Double) -> KeyframeTrack {
        var out = keys.map { Keyframe($0.time - offset, $0.value, $0.interpolation) }
        if let v = value(at: offset), offset > 0, !out.contains(where: { abs($0.time) < 0.001 }) {
            out.append(Keyframe(0, v, keys.last { $0.time <= offset }?.interpolation ?? .linear))
        }
        return KeyframeTrack(out)
    }
}

/// Playback speed as a piecewise-linear function of clip-local timeline seconds.
/// Source position is the exact integral of this curve.
public struct SpeedCurve: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public var time: Double
        public var speed: Double
        public init(_ time: Double, _ speed: Double) { self.time = time; self.speed = speed }
    }
    public static let range = 0.1...10.0
    public private(set) var points: [Point]

    public init(_ points: [Point]) {
        let p = points.map { Point($0.time, min(max($0.speed, Self.range.lowerBound), Self.range.upperBound)) }
            .sorted { $0.time < $1.time }
        self.points = p.isEmpty ? [Point(0, 1)] : p
    }
    public static func constant(_ s: Double) -> SpeedCurve { SpeedCurve([Point(0, s)]) }
    public var isConstant: Bool { points.allSatisfy { $0.speed == points[0].speed } }

    public func speed(at t: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if t <= first.time { return first.speed }
        if t >= last.time { return last.speed }
        let i = points.lastIndex { $0.time <= t }!
        let a = points[i], b = points[i + 1]
        return a.speed + (b.speed - a.speed) * (t - a.time) / (b.time - a.time)
    }

    /// ∫₀ᵗ speed — seconds of source consumed after `t` seconds of timeline.
    public func sourceOffset(at t: Double) -> Double {
        var cuts = [0.0] + points.map(\.time).filter { $0 > 0 && $0 < t }
        cuts.append(t)
        var total = 0.0
        for (a, b) in zip(cuts, cuts.dropFirst()) { total += (speed(at: a) + speed(at: b)) / 2 * (b - a) }
        return total
    }

    /// Inverse of `sourceOffset`. Monotonic because speed > 0.
    public func timelineTime(forSourceOffset s: Double) -> Double {
        var lo = 0.0, hi = s / Self.range.lowerBound
        for _ in 0..<60 {
            let mid = (lo + hi) / 2
            if sourceOffset(at: mid) < s { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    public func rebased(by offset: Double) -> SpeedCurve {
        if isConstant { return self }
        return SpeedCurve([Point(0, speed(at: offset))] +
            points.filter { $0.time > offset }.map { Point($0.time - offset, $0.speed) })
    }

    public enum Preset: String, CaseIterable, Sendable {
        case montage = "Montage", hero = "Hero", bulletTime = "Bullet time", flash = "Flash"
        case accelerate = "Smooth acceleration", decelerate = "Smooth deceleration"
        var shape: [(Double, Double)] {
            switch self {
            case .montage: [(0, 2), (0.3, 0.6), (0.7, 0.6), (1, 2)]
            case .hero: [(0, 1.5), (0.35, 1.5), (0.5, 0.35), (0.65, 0.35), (0.8, 1.5), (1, 1.5)]
            case .bulletTime: [(0, 3), (0.35, 0.2), (0.65, 0.2), (1, 3)]
            case .flash: [(0, 1), (0.4, 1), (0.5, 5), (0.6, 1), (1, 1)]
            case .accelerate: [(0, 0.5), (1, 2.5)]
            case .decelerate: [(0, 2.5), (1, 0.5)]
            }
        }
    }
    /// Builds a preset that consumes exactly `sourceSeconds`; returns the curve and new timeline duration.
    public static func preset(_ p: Preset, sourceSeconds: Double) -> (curve: SpeedCurve, duration: Double) {
        let unit = SpeedCurve(p.shape.map { Point($0.0, $0.1) })
        let duration = sourceSeconds / unit.sourceOffset(at: 1)
        return (SpeedCurve(p.shape.map { Point($0.0 * duration, $0.1) }), duration)
    }
}
