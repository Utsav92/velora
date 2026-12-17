/// One-tap looks: a named combination of built-in effects with tuned intensities.
public struct EffectStyle: Identifiable, Sendable {
    public let name: String
    public let parts: [(effect: String, intensity: Double)]
    public var id: String { name }

    public func instances() -> [EffectInstance] {
        parts.compactMap { part in
            guard let def = EffectLibrary.all.first(where: { $0.displayName == part.effect }) else { return nil }
            var e = EffectInstance(def)
            e.values["intensity"] = part.intensity
            return e
        }
    }

    public static let all: [EffectStyle] = [
        .init(name: "Cinematic", parts: [("Letterbox", 1), ("Contrast", 0.22), ("Vignette", 0.45), ("Film Grain", 0.2)]),
        .init(name: "Retro VHS", parts: [("VHS", 0.6), ("Chromatic Aberration", 0.3), ("Fade", 0.2)]),
        .init(name: "Dreamy", parts: [("Bloom", 0.5), ("Glow", 0.3), ("Temperature", 0.2)]),
        .init(name: "Cyberpunk", parts: [("RGB Split", 0.22), ("Saturation", 0.45), ("Tint", 0.4), ("Glow", 0.3)]),
        .init(name: "Old Film", parts: [("Saturation", -0.8), ("Film Scratches", 0.6), ("Film Grain", 0.55), ("Vignette", 0.6)]),
        .init(name: "Comic", parts: [("Posterization", 0.65), ("Saturation", 0.5), ("Contrast", 0.3)]),
    ]
}
