import CoreMedia
import Foundation

// MARK: Effects

public struct ParameterSpec: Sendable, Hashable {
    public let key: String
    public let name: String
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    init(_ key: String, _ name: String, _ range: ClosedRange<Double>, _ def: Double) {
        self.key = key; self.name = name; self.range = range; defaultValue = def
    }
}

public enum EffectCategory: String, CaseIterable, Sendable {
    case trending = "Trending", generative = "Generative", particles = "Particles & Data", vision = "Computer Vision", blender = "Blender", adobe = "Adobe", vfx = "VFX", basic = "Basic", blur = "Blur", cinematic = "Cinematic", creative = "Creative", professional = "Professional"
}

/// An effect definition. `shaderID` selects the branch in Effects.metal; `passes` describes its rendering needs.
public protocol Effect: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    var category: EffectCategory { get }
    var parameters: [ParameterSpec] { get }
    var shaderID: Int32 { get }
    var passes: Int { get }
    var supportsKeyframes: Bool { get }
}

public struct BuiltinEffect: Effect {
    public let identifier: String
    public let displayName: String
    public let category: EffectCategory
    public let parameters: [ParameterSpec]
    public let shaderID: Int32
    public let passes: Int
    public var supportsKeyframes: Bool { true }
}

public enum EffectLibrary {
    private static func fx(_ id: Int32, _ name: String, _ cat: EffectCategory, intensity: Double = 0.5,
                           signed: Bool = false, passes: Int = 1, _ extra: [ParameterSpec] = []) -> BuiltinEffect {
        BuiltinEffect(identifier: name.lowercased().replacingOccurrences(of: " ", with: "-"), displayName: name, category: cat,
                      parameters: [ParameterSpec("intensity", "Intensity", signed ? -1...1 : 0...1, intensity)] + extra,
                      shaderID: id, passes: passes)
    }
    private static func p(_ key: String, _ name: String, _ r: ClosedRange<Double> = 0...1, _ d: Double = 0.5) -> ParameterSpec {
        ParameterSpec(key, name, r, d)
    }
    private static let hue = p("p1", "Hue", 0...1, 0.33)

    public static let all: [BuiltinEffect] = [
        fx(100, "Shake", .trending),
        fx(101, "Zoom Pulse", .trending),
        fx(102, "Flash", .trending, intensity: 0.7),
        fx(103, "Strobe", .trending, intensity: 0.6),
        fx(104, "Spin", .trending, intensity: 0.4),
        fx(105, "Blink", .trending, intensity: 1),
        fx(106, "Swing", .trending),
        fx(107, "Split Screen 2", .trending, intensity: 1),
        fx(108, "Split Screen 4", .trending, intensity: 1),
        fx(109, "Split Screen 9", .trending, intensity: 1),
        fx(110, "Snow", .trending, intensity: 0.8),
        fx(111, "Rain", .trending, intensity: 0.7),
        fx(112, "Sparkles", .trending, intensity: 0.8),
        fx(113, "Confetti", .trending, intensity: 0.9),
        fx(114, "Bubbles", .trending, intensity: 0.8),
        fx(115, "Hearts", .trending, intensity: 0.9),
        fx(116, "Lens Flare", .trending, intensity: 0.7),
        fx(117, "Rainbow", .trending, intensity: 0.45),
        fx(118, "Disco Lights", .trending, intensity: 0.7),
        fx(119, "Thermal", .trending, intensity: 1),
        fx(120, "Night Vision", .trending, intensity: 1),
        fx(121, "Old TV", .trending, intensity: 0.8),
        fx(122, "Color Cycle", .trending, intensity: 1),
        fx(123, "Comic Dots", .trending, intensity: 0.8),
        fx(124, "Prism", .trending),
        fx(125, "Echo", .trending, intensity: 0.6),

        fx(140, "Noise Displace", .generative),
        fx(141, "Feedback Trails", .generative, intensity: 0.7),
        fx(142, "Scanline Terrain", .generative, intensity: 1),
        fx(143, "Point Cloud", .generative, intensity: 1),
        fx(144, "LED Wall", .generative, intensity: 1),
        fx(145, "ASCII", .generative, intensity: 1),
        fx(146, "Contour Lines", .generative, intensity: 0.9),
        fx(147, "Slit Scan", .generative),
        fx(148, "Pixel Stretch", .generative, intensity: 0.6),
        fx(149, "Liquid", .generative),
        fx(150, "Ripple", .generative),
        fx(151, "Tunnel", .generative, intensity: 1),
        fx(152, "Infinite Zoom", .generative, intensity: 1),
        fx(153, "Plasma", .generative, intensity: 0.6),
        fx(154, "Hologram", .generative, intensity: 0.9),
        fx(155, "Wireframe", .generative, intensity: 1, [hue]),
        fx(156, "Dither", .generative, intensity: 1),
        fx(157, "Datamosh", .generative, intensity: 0.7),
        fx(158, "Twirl", .generative),
        fx(159, "Glass Tiles", .generative, intensity: 0.7),

        fx(160, "Particle Dissolve", .particles, intensity: 0.8),
        fx(161, "Blob", .particles, intensity: 1),
        fx(162, "Heavy Glitch", .particles, intensity: 0.8),
        fx(163, "Data Morph", .particles, intensity: 0.8),
        fx(164, "Data Scatter", .particles, intensity: 0.7),
        fx(165, "Gaussian Splat", .particles, intensity: 1),
        fx(166, "Point Cloud 3D", .particles, intensity: 1),
        fx(167, "RGB Wave", .particles, intensity: 0.6),
        fx(168, "RGB Trails", .particles, intensity: 0.7),
        fx(169, "Voxels", .particles, intensity: 1),
        fx(170, "Shatter", .particles, intensity: 0.7),
        fx(171, "Pixel Sort", .particles, intensity: 0.8),

        fx(180, "X-Ray", .vision, intensity: 1),
        fx(181, "Object Tracker", .vision, intensity: 1),
        fx(182, "Depth Map", .vision, intensity: 1),
        fx(183, "Optical Flow", .vision, intensity: 1),
        fx(184, "Feature Points", .vision, intensity: 1),
        fx(185, "Mesh Scan", .vision, intensity: 1),
        fx(186, "LiDAR Scan", .vision, intensity: 1),
        fx(187, "Security Cam", .vision, intensity: 0.9),
        fx(188, "Infrared", .vision, intensity: 1),
        fx(189, "Segmentation Map", .vision, intensity: 0.9),

        fx(190, "Blob Particles", .generative, intensity: 1),
        fx(191, "Particle Flow", .generative, intensity: 0.9),
        fx(192, "Reaction Diffusion", .generative, intensity: 0.85),
        fx(193, "Fractal Clouds", .generative, intensity: 0.75),
        fx(194, "Color Ramp", .generative, intensity: 1),
        fx(195, "Slope Light", .generative, intensity: 1),
        fx(196, "Emboss", .generative, intensity: 1),
        fx(197, "Luma Blur", .generative, intensity: 0.8),
        fx(198, "Polar Warp", .generative, intensity: 1),
        fx(199, "Tile Array", .generative, intensity: 1),
        fx(200, "Displace Map", .generative, intensity: 0.7),
        fx(201, "Fireflies", .generative, intensity: 0.9),

        fx(210, "Glare", .blender, intensity: 0.7),
        fx(211, "Tilt Shift", .blender, intensity: 0.8),
        fx(212, "Toon Outline", .blender, intensity: 1),

        fx(220, "Light Rays", .adobe, intensity: 0.85),
        fx(221, "Turbulent Displace", .adobe, intensity: 0.85),
        fx(222, "Find Edges", .adobe, intensity: 0.85),
        fx(223, "Color Halftone", .adobe, intensity: 0.85),
        fx(224, "Venetian Blinds", .adobe, intensity: 0.85),
        fx(225, "Ball Action", .adobe, intensity: 0.85),
        fx(226, "Bulge", .adobe, intensity: 0.85),
        fx(227, "Tritone", .adobe, intensity: 0.85),
        fx(228, "Oil Paint", .adobe, intensity: 0.85),
        fx(229, "Cartoon", .adobe, intensity: 0.85),
        fx(230, "Bevel Edges", .adobe, intensity: 0.85),
        fx(231, "Photo Filter", .adobe, intensity: 0.85),

        fx(240, "Fire", .vfx, intensity: 0.85),
        fx(241, "Smoke", .vfx, intensity: 0.85),
        fx(242, "Lightning", .vfx, intensity: 0.85),
        fx(243, "Explosion", .vfx, intensity: 0.85),
        fx(244, "Shockwave", .vfx, intensity: 0.85),
        fx(245, "Sparks", .vfx, intensity: 0.85),
        fx(246, "Portal", .vfx, intensity: 0.85),
        fx(247, "Force Field", .vfx, intensity: 0.85),
        fx(248, "Energy Beam", .vfx, intensity: 0.85),
        fx(249, "Muzzle Flash", .vfx, intensity: 0.85),
        fx(250, "Fog", .vfx, intensity: 0.85),
        fx(251, "Meteor Shower", .vfx, intensity: 0.85),

        fx(0, "Brightness", .basic, intensity: 0.2, signed: true),
        fx(1, "Contrast", .basic, intensity: 0.3, signed: true),
        fx(2, "Saturation", .basic, intensity: 0.3, signed: true),
        fx(3, "Exposure", .basic, intensity: 0.25, signed: true),
        fx(4, "Gamma", .basic, intensity: 0.2, signed: true),
        fx(5, "Highlights", .basic, intensity: -0.3, signed: true),
        fx(6, "Shadows", .basic, intensity: 0.3, signed: true),
        fx(7, "Temperature", .basic, intensity: 0.3, signed: true),
        fx(8, "Tint", .basic, intensity: 0.2, signed: true),
        fx(9, "Vibrance", .basic, intensity: 0.4, signed: true),
        fx(10, "Fade", .basic, intensity: 0.3),

        fx(20, "Gaussian Blur", .blur, intensity: 0.3, passes: 2),
        fx(21, "Motion Blur", .blur, intensity: 0.3),
        fx(22, "Directional Blur", .blur, intensity: 0.3, [p("p1", "Angle", 0...1, 0.125)]),
        fx(23, "Radial Blur", .blur, intensity: 0.3),
        fx(24, "Zoom Blur", .blur, intensity: 0.3),
        fx(25, "Background Blur", .blur, intensity: 0.5, [p("p1", "Focus radius", 0...1, 0.35)]),

        fx(40, "Film Grain", .cinematic, intensity: 0.35),
        fx(41, "Vignette", .cinematic),
        fx(42, "Bloom", .cinematic, intensity: 0.4, [p("p1", "Threshold", 0...1, 0.65)]),
        fx(43, "Glow", .cinematic, intensity: 0.4),
        fx(44, "Chromatic Aberration", .cinematic, intensity: 0.3),
        fx(45, "Lens Distortion", .cinematic, intensity: 0.3, signed: true),
        fx(46, "Light Leaks", .cinematic, intensity: 0.5),
        fx(47, "Film Scratches", .cinematic, intensity: 0.5),
        fx(48, "Letterbox", .cinematic, intensity: 1, [p("p1", "Aspect", 1.5...3, 2.39)]),
        fx(49, "Halation", .cinematic, intensity: 0.4),

        fx(60, "Glitch", .creative),
        fx(61, "RGB Split", .creative, intensity: 0.3),
        fx(62, "VHS", .creative, intensity: 0.6),
        fx(63, "Pixelation", .creative, intensity: 0.3),
        fx(64, "Mosaic", .creative, intensity: 0.4),
        fx(65, "Posterization", .creative, intensity: 0.6),
        fx(66, "Invert", .creative, intensity: 1),
        fx(67, "Duotone", .creative, intensity: 1, [p("p1", "Shadow hue", 0...1, 0.7), p("p2", "Highlight hue", 0...1, 0.1)]),
        fx(68, "Sketch", .creative, intensity: 1),
        fx(69, "Edge Detection", .creative, intensity: 1),
        fx(70, "Neon Outline", .creative, intensity: 0.8, [hue]),
        fx(71, "Kaleidoscope", .creative, intensity: 1, [p("p1", "Segments", 3...16, 6)]),
        fx(72, "Mirror", .creative, intensity: 1),
        fx(73, "Fisheye", .creative),
        fx(74, "Wave Distortion", .creative, intensity: 0.3),

        fx(80, "Sharpen", .professional),
        fx(81, "Noise Reduction", .professional),
        fx(82, "Unsharp Mask", .professional, passes: 1, [p("p1", "Radius", 0.5...8, 2)]),
        fx(83, "Chroma Key", .professional, intensity: 1,
           [hue, p("p2", "Similarity", 0...1, 0.4), p("p3", "Softness", 0...1, 0.15), p("p4", "Spill suppression", 0...1, 0.6),
            p("p5", "Shadow preservation", 0...1, 0), p("p6", "Invert", 0...1, 0), p("p7", "Show matte", 0...1, 0)]),
        fx(84, "Luma Key", .professional, intensity: 1, [p("p1", "Threshold", 0...1, 0.2), p("p2", "Softness", 0...1, 0.1), p("p6", "Invert", 0...1, 0)]),
        fx(85, "Color Replacement", .professional, intensity: 1, [p("p1", "Source hue", 0...1, 0), p("p2", "Target hue", 0...1, 0.6), p("p3", "Range", 0.01...0.5, 0.08)]),
        fx(86, "Selective Color", .professional, intensity: 0.5, signed: true, [p("p1", "Hue", 0...1, 0), p("p3", "Range", 0.01...0.5, 0.1)]),
    ]
    public static func effect(_ identifier: String) -> BuiltinEffect? { all.first { $0.identifier == identifier } }
    // LUT application is part of ColorGrade (lutPath / lutIntensity).
}

public struct EffectInstance: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var effect: String
    public var enabled = true
    public var values: [String: Double]
    public init(_ def: some Effect) {
        effect = def.identifier
        values = Dictionary(uniqueKeysWithValues: def.parameters.map { ($0.key, $0.defaultValue) })
    }
    public func animationKey(_ param: String) -> String { "fx.\(id.uuidString).\(param)" }
}

// MARK: Color grade

public struct CurvePoint: Codable, Hashable, Sendable {
    public var x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// One color wheel: chroma offset per channel plus a master level. All zero = neutral.
public struct Wheel: Codable, Hashable, Sendable {
    public var r = 0.0, g = 0.0, b = 0.0, master = 0.0
    public init() {}
}

public struct ColorGrade: Codable, Hashable, Sendable {
    public var exposure = 0.0, contrast = 0.0, temperature = 0.0, tint = 0.0
    public var saturation = 0.0, vibrance = 0.0, blacks = 0.0, whites = 0.0, highlights = 0.0, shadows = 0.0
    public var lift = Wheel(), gamma = Wheel(), gain = Wheel(), offset = Wheel()
    public var master: [CurvePoint] = [], red: [CurvePoint] = [], green: [CurvePoint] = [], blue: [CurvePoint] = []
    /// Periodic/lookup curves. y = 0.5 is neutral.
    public var hueVsHue: [CurvePoint] = [], hueVsSat: [CurvePoint] = [], lumaVsSat: [CurvePoint] = []
    public var lutPath: String?
    public var lutIntensity = 1.0
    public init() {}
    public var isIdentity: Bool { self == ColorGrade() }

    /// Monotone-x piecewise cubic through the control points, sampled for the GPU.
    public static func sample(_ points: [CurvePoint], count: Int = 256, neutral: (Double) -> Double = { $0 }) -> [Float] {
        guard !points.isEmpty else { return (0..<count).map { Float(neutral(Double($0) / Double(count - 1))) } }
        var p = points.sorted { $0.x < $1.x }
        if p.first!.x > 0 { p.insert(CurvePoint(0, neutral(0)), at: 0) }
        if p.last!.x < 1 { p.append(CurvePoint(1, neutral(1))) }
        return (0..<count).map { i in
            let x = Double(i) / Double(count - 1)
            let j = min(max((p.lastIndex { $0.x <= x } ?? 0), 0), p.count - 2)
            let a = p[j], b = p[j + 1]
            let u = b.x > a.x ? (x - a.x) / (b.x - a.x) : 0
            let s = u * u * (3 - 2 * u)
            let blend = p.count == 2 ? u : (u + s) / 2
            return Float(min(max(a.y + (b.y - a.y) * blend, 0), 1))
        }
    }
}

// MARK: Masks & background

public enum MaskShape: String, Codable, CaseIterable, Sendable {
    case rectangle = "Rectangle", circle = "Circle", linear = "Linear gradient", polygon = "Polygon"
}
public enum MaskOp: String, Codable, CaseIterable, Sendable { case add = "Add", subtract = "Subtract", intersect = "Intersect" }

/// Coordinates are normalised to the clip's frame, origin top-left. Freehand and Bezier masks are stored as polygons.
public struct Mask: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var shape: MaskShape
    public var op = MaskOp.add
    public var x = 0.5, y = 0.5, width = 0.6, height = 0.6
    public var rotation = 0.0, feather = 0.05, expansion = 0.0
    public var invert = false
    public var points: [CurvePoint] = []
    public init(_ shape: MaskShape) {
        self.shape = shape
        if shape == .polygon { points = [CurvePoint(0.5, 0.15), CurvePoint(0.85, 0.85), CurvePoint(0.15, 0.85)] }
    }
}

public enum SegmentationQuality: String, Codable, CaseIterable, Sendable { case fast = "Fast", balanced = "Balanced", accurate = "Accurate" }
public enum BackgroundMode: String, Codable, CaseIterable, Sendable {
    case off = "Off", transparent = "Transparent", color = "Solid color", blur = "Blur", image = "Image"
}
public struct BackgroundRemoval: Codable, Hashable, Sendable {
    public var mode = BackgroundMode.off
    public var quality = SegmentationQuality.balanced
    public var color = RGBA(0.05, 0.8, 0.3)
    public var imagePath: String?
    public var blur = 0.5
    public var feather = 0.15, expansion = 0.0
    public var invert = false
    public var shadow = 0.0
    public init() {}
}

// MARK: Audio

public struct AudioSettings: Codable, Hashable, Sendable {
    public var volume = 1.0
    public var muted = false
    public var fadeIn = 0.0, fadeOut = 0.0   // seconds
    public var pan = 0.0
    public var lowGain = 0.0, midGain = 0.0, highGain = 0.0   // dB
    public var midFrequency = 1000.0
    public var highPass = 0.0, lowPass = 0.0   // Hz, 0 = off
    public var compressor = false, limiter = false
    public var gateThreshold = -100.0   // dBFS, <= -100 = off
    public var reverb = 0.0, delay = 0.0   // wet 0...1
    public var pitch = 0.0   // semitones
    public var voiceEnhance = false
    public init() {}
    /// True when the clip needs an offline DSP pass (volume and fades are applied by AVAudioMix).
    public var needsProcessing: Bool {
        pan != 0 || lowGain != 0 || midGain != 0 || highGain != 0 || highPass > 0 || lowPass > 0 || compressor || limiter
            || gateThreshold > -100 || reverb > 0 || delay > 0 || pitch != 0 || voiceEnhance
    }
}

// MARK: Text

public enum TextAlign: String, Codable, CaseIterable, Sendable { case left = "Left", center = "Center", right = "Right" }
public enum TextEntrance: String, Codable, CaseIterable, Sendable {
    case none = "None", fade = "Fade in", slide = "Slide in", typewriter = "Typewriter", zoom = "Zoom in", bounce = "Bounce", reveal = "Character reveal"
}
public enum TextLoop: String, Codable, CaseIterable, Sendable {
    case none = "None", pulse = "Pulse", float = "Floating", shimmer = "Shimmer", wave = "Wave", flicker = "Flicker"
}
public enum TextExit: String, Codable, CaseIterable, Sendable {
    case none = "None", fade = "Fade out", slide = "Slide out", shrink = "Shrink", blur = "Blur out", dissolve = "Dissolve"
}

public struct CaptionWord: Codable, Hashable, Sendable {
    public var text: String
    /// Clip-local seconds, as reported by the recogniser. Never synthesised.
    public var start, end: Double
    public init(_ text: String, _ start: Double, _ end: Double) { self.text = text; self.start = start; self.end = end }
}

public struct TextSpec: Codable, Hashable, Sendable {
    public var string: String
    public var font = "Helvetica Neue"
    public var bold = true
    public var size = 0.08              // fraction of canvas height
    public var tracking = 0.0, lineSpacing = 1.1
    public var align = TextAlign.center
    public var color = RGBA.white
    public var gradientTo: RGBA?
    public var background = RGBA.clear
    public var outline = 0.0
    public var outlineColor = RGBA.black
    public var shadow = 0.3
    public var glow = 0.0
    public var wrapWidth = 0.86         // fraction of canvas width
    public var entrance = TextEntrance.none
    public var loop = TextLoop.none
    public var exit = TextExit.none
    public var animationDuration = 0.6
    public var words: [CaptionWord] = []
    public var highlightWords = false
    public var highlightColor = RGBA(0.55, 0.36, 0.96)
    public init(_ string: String) { self.string = string }
}
