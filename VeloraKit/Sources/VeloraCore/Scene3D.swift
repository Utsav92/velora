import Foundation

/// A 3D title or object drawn over the video.
public struct Scene3D: Codable, Hashable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case text = "3D Title", cube = "Cube", sphere = "Sphere", torus = "Torus", pyramid = "Pyramid", capsule = "Capsule", cylinder = "Cylinder", cone = "Cone", model = "Imported model"
    }
    public enum Material: String, Codable, CaseIterable, Sendable {
        case matte = "Matte", metal = "Metal", gold = "Gold", glass = "Glass", neon = "Neon"
    }
    public enum Motion: String, Codable, CaseIterable, Sendable {
        case still = "Still", turntable = "Turntable", swing = "Swing", tumble = "Tumble", orbit = "Camera orbit"
    }
    public var shape: Shape
    public var text: String
    public var material = Material.metal
    public var motion = Motion.turntable
    public var color = RGBA(0.55, 0.36, 0.96)
    public var speed = 1.0
    public var depth = 0.35
    public var modelPath: String?
    public init(_ shape: Shape, text: String = "VELORA") { self.shape = shape; self.text = text }
}
