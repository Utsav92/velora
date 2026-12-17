import CoreMedia
import Foundation

public struct ProjectSettings: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var frameRate: FrameRate
    public var background: RGBA
    public var colorSpace: ColorSpaceChoice
    public var sampleRate: Int
    public init(width: Int = 1920, height: Int = 1080, frameRate: FrameRate = .f30,
                background: RGBA = .black, colorSpace: ColorSpaceChoice = .rec709, sampleRate: Int = 48000) {
        self.width = width; self.height = height; self.frameRate = frameRate
        self.background = background; self.colorSpace = colorSpace; self.sampleRate = sampleRate
    }
}

public enum ColorSpaceChoice: String, Codable, CaseIterable, Sendable {
    case rec709 = "Rec. 709", displayP3 = "Display P3"
}

public struct RGBA: Codable, Hashable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let black = RGBA(0, 0, 0)
    public static let white = RGBA(1, 1, 1)
    public static let clear = RGBA(0, 0, 0, 0)
}

public enum MediaKind: String, Codable, Sendable { case video, image, audio }

public struct MediaItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: MediaKind
    /// Path relative to the project package.
    public var path: String
    public var duration: CMTime
    public var width: Int
    public var height: Int
    public var hasAudio: Bool
    public var codec: String
    public var fps: Double
    public var bytes: Int64
    public init(id: UUID = UUID(), name: String, kind: MediaKind, path: String, duration: CMTime = .zero,
                width: Int = 0, height: Int = 0, hasAudio: Bool = false, codec: String = "", fps: Double = 0, bytes: Int64 = 0) {
        self.id = id; self.name = name; self.kind = kind; self.path = path; self.duration = duration
        self.width = width; self.height = height; self.hasAudio = hasAudio; self.codec = codec; self.fps = fps; self.bytes = bytes
    }
}

public enum TrackKind: String, Codable, CaseIterable, Sendable {
    case video, audio, text, caption, adjustment
    public var isVisual: Bool { self != .audio }
}

public struct Track: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var kind: TrackKind
    public var name: String
    public var locked = false
    public var hidden = false
    public var muted = false
    public var solo = false
    public var height: Double = 56
    public var clips: [Clip] = []
    public var transitions: [Transition] = []
    public init(kind: TrackKind, name: String, clips: [Clip] = []) { self.kind = kind; self.name = name; self.clips = clips }
    public mutating func sortClips() { clips.sort { $0.start < $1.start } }
}

public enum ClipKind: String, Codable, Sendable { case video, image, audio, text, solid, adjustment }

public enum BlendMode: String, Codable, CaseIterable, Sendable {
    case normal = "Normal", multiply = "Multiply", screen = "Screen", overlay = "Overlay"
    case darken = "Darken", lighten = "Lighten", colorDodge = "Color Dodge", colorBurn = "Color Burn"
    case softLight = "Soft Light", hardLight = "Hard Light", difference = "Difference", exclusion = "Exclusion"
    public var index: Int { Self.allCases.firstIndex(of: self)! }
}

/// Spatial properties. Position is an offset from canvas centre in canvas-normalised units
/// (1.0 = full canvas width/height, +y is down); scale 1.0 = aspect-fit.
public struct Transform2D: Codable, Hashable, Sendable {
    public var x = 0.0, y = 0.0
    public var scale = 1.0
    public var rotation = 0.0        // degrees, clockwise
    public var opacity = 1.0
    public var anchorX = 0.5, anchorY = 0.5
    public var cropLeft = 0.0, cropRight = 0.0, cropTop = 0.0, cropBottom = 0.0
    public var flipH = false, flipV = false
    public var fill = false          // aspect-fill instead of aspect-fit
    public init() {}
}

public struct Clip: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var kind: ClipKind
    public var name: String
    public var mediaID: UUID?
    /// Project timeline time.
    public var start: CMTime
    public var duration: CMTime
    /// Source media time of the earliest source frame this clip uses.
    public var sourceStart: CMTime = .zero
    public var speed = SpeedCurve.constant(1)
    public var reversed = false
    public var freezeFrame = false
    public var preservePitch = true
    public var linkID: UUID?
    public var transform = Transform2D()
    public var blend = BlendMode.normal
    public var effects: [EffectInstance] = []
    public var grade = ColorGrade()
    public var masks: [Mask] = []
    public var background = BackgroundRemoval()
    public var audio = AudioSettings()
    public var text: TextSpec?
    public var solidColor = RGBA.black
    /// Perspective rotation in degrees. Optional so projects saved before it existed still decode.
    public var tiltX: Double?
    public var tiltY: Double?
    public var scene3D: Scene3D?
    /// Keyed by property path ("x", "scale", "volume", "fx.<uuid>.intensity"). Times are clip-local timeline time.
    public var animations: [String: KeyframeTrack] = [:]

    public init(kind: ClipKind, name: String, mediaID: UUID? = nil, start: CMTime, duration: CMTime, sourceStart: CMTime = .zero) {
        self.kind = kind; self.name = name; self.mediaID = mediaID
        self.start = start; self.duration = duration; self.sourceStart = sourceStart
    }
    public var end: CMTime { start + duration }
    public var range: CMTimeRange { CMTimeRange(start: start, duration: duration) }
    public var usesSource: Bool { kind == .video || kind == .audio }

    /// Amount of source media this clip consumes.
    public var sourceDuration: CMTime {
        freezeFrame ? CMTime(value: 1, timescale: 600) : .s(speed.sourceOffset(at: duration.seconds))
    }

    /// Project time -> source media time.
    public func sourceTime(at projectTime: CMTime) -> CMTime {
        if freezeFrame { return sourceStart }
        let local = min(max(0, (projectTime - start).seconds), duration.seconds)
        let off = speed.sourceOffset(at: local)
        return sourceStart + .s(reversed ? speed.sourceOffset(at: duration.seconds) - off : off)
    }

    public func value(_ key: String, at projectTime: CMTime, default base: Double) -> Double {
        animations[key]?.value(at: (projectTime - start).seconds) ?? base
    }

    public func transform(at t: CMTime) -> Transform2D {
        guard !animations.isEmpty else { return transform }
        var r = transform
        r.x = value("x", at: t, default: r.x)
        r.y = value("y", at: t, default: r.y)
        r.scale = value("scale", at: t, default: r.scale)
        r.rotation = value("rotation", at: t, default: r.rotation)
        r.opacity = value("opacity", at: t, default: r.opacity)
        r.anchorX = value("anchorX", at: t, default: r.anchorX)
        r.anchorY = value("anchorY", at: t, default: r.anchorY)
        r.cropLeft = value("cropLeft", at: t, default: r.cropLeft)
        r.cropRight = value("cropRight", at: t, default: r.cropRight)
        r.cropTop = value("cropTop", at: t, default: r.cropTop)
        r.cropBottom = value("cropBottom", at: t, default: r.cropBottom)
        return r
    }
}

public struct Marker: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var time: CMTime
    public var name: String
    public init(time: CMTime, name: String) { self.time = time; self.name = name }
}

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public static let currentSchema = 1
    public var schemaVersion = Project.currentSchema
    public var id = UUID()
    public var name: String
    public var settings: ProjectSettings
    public var media: [MediaItem] = []
    public var tracks: [Track]
    public var markers: [Marker] = []
    public var modified = Date()

    public init(name: String, settings: ProjectSettings = ProjectSettings()) {
        self.name = name
        self.settings = settings
        tracks = [Track(kind: .caption, name: "Captions"), Track(kind: .text, name: "T1"),
                  Track(kind: .adjustment, name: "FX1"),
                  Track(kind: .video, name: "V2"), Track(kind: .video, name: "V1"),
                  Track(kind: .audio, name: "A1"), Track(kind: .audio, name: "A2")]
    }

    public var duration: CMTime { tracks.flatMap(\.clips).map(\.end).max() ?? .zero }
    public func media(_ id: UUID?) -> MediaItem? { media.first { $0.id == id } }
    public func location(of clipID: UUID) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == clipID }) { return (t, c) }
        }
        return nil
    }
    public func clip(_ id: UUID) -> Clip? { location(of: id).map { tracks[$0.track].clips[$0.clip] } }
}
