@_exported import CoreMedia

// CMTime is the authoritative representation of every timeline position.
extension CMTime: @retroactive Codable {
    enum CodingKeys: String, CodingKey { case value = "v", timescale = "s" }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let scale = try c.decode(Int32.self, forKey: .timescale)
        guard scale > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .timescale, in: c, debugDescription: "timescale must be > 0")
        }
        self.init(value: try c.decode(Int64.self, forKey: .value), timescale: scale)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let t = isNumeric ? self : .zero
        try c.encode(t.value, forKey: .value)
        try c.encode(t.timescale, forKey: .timescale)
    }
}

/// A frame rate as an exact rational, e.g. 30000/1001 for 29.97.
public struct FrameRate: Codable, Hashable, Sendable {
    public var numerator: Int32
    public var denominator: Int32
    public init(_ numerator: Int32, _ denominator: Int32 = 1) {
        self.numerator = numerator
        self.denominator = denominator
    }
    public static let f23_976 = FrameRate(24000, 1001)
    public static let f24 = FrameRate(24)
    public static let f25 = FrameRate(25)
    public static let f29_97 = FrameRate(30000, 1001)
    public static let f30 = FrameRate(30)
    public static let f50 = FrameRate(50)
    public static let f59_94 = FrameRate(60000, 1001)
    public static let f60 = FrameRate(60)
    public static let f120 = FrameRate(120)
    public static let all: [FrameRate] = [.f23_976, .f24, .f25, .f29_97, .f30, .f50, .f59_94, .f60, .f120]

    public var frameDuration: CMTime { CMTime(value: Int64(denominator), timescale: numerator) }
    public var fps: Double { Double(numerator) / Double(denominator) }
    public var label: String {
        denominator == 1 ? "\(numerator)" : String(format: fps < 25 ? "%.3f" : "%.2f", fps)
    }
    public func time(ofFrame n: Int64) -> CMTime {
        CMTime(value: n * Int64(denominator), timescale: numerator)
    }
    /// Nearest frame index, computed in integer arithmetic.
    public func frame(at t: CMTime) -> Int64 {
        let num = t.value * Int64(numerator)
        let den = Int64(t.timescale) * Int64(denominator)
        return num >= 0 ? (num + den / 2) / den : -((-num + den / 2) / den)
    }
    public func quantize(_ t: CMTime) -> CMTime { time(ofFrame: frame(at: t)) }

    /// Non-drop-frame timecode HH:MM:SS:FF.
    public func timecode(_ t: CMTime) -> String {
        let base = Int64(fps.rounded())
        let f = max(0, frame(at: t))
        let s = f / base
        return String(format: "%02lld:%02lld:%02lld:%02lld", s / 3600, s / 60 % 60, s % 60, f % base)
    }
}

extension CMTime {
    public static func s(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }
}

/// Reusable time <-> x transform for the timeline. Display only.
public struct TimelineScale: Equatable, Sendable {
    public var pointsPerSecond: Double
    public init(pointsPerSecond: Double) { self.pointsPerSecond = pointsPerSecond }
    public func x(_ t: CMTime) -> Double { t.seconds * pointsPerSecond }
    public func time(x: Double, rate: FrameRate) -> CMTime { rate.quantize(.s(max(0, x) / pointsPerSecond)) }
}
