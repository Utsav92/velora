import CoreImage
import Foundation
import Metal
import SceneKit
import VeloraCore

#if os(macOS)
import AppKit
private typealias PlatformColor = NSColor
private typealias PlatformFont = NSFont
#else
import UIKit
private typealias PlatformColor = UIColor
private typealias PlatformFont = UIFont
#endif

/// Renders `Scene3D` clips offscreen with SceneKit. Only called under the render graph's lock.
final class Scene3DRenderer {
    private let renderer: SCNRenderer
    private var key: Scene3D?
    private var node = SCNNode()
    private var rig = SCNNode()

    init(device: MTLDevice) { renderer = SCNRenderer(device: device, options: nil) }

    func image(_ spec: Scene3D, time: Double, size: CGSize, packageURL: URL) -> CIImage? {
        if key != spec {
            guard let built = build(spec, packageURL: packageURL) else { return nil }
            renderer.scene = built
            renderer.pointOfView = rig.childNodes.first
            key = spec
        }
        let t = Float(time * spec.speed)
        var angles = SIMD3<Float>(0.22, -0.45, 0), orbit: Float = 0
        switch spec.motion {
        case .still: break
        case .turntable: angles.y += t * 1.1
        case .swing: angles.y = sin(t * 1.6) * 0.75
        case .tumble: angles += SIMD3(t * 0.7, t * 1.0, t * 0.35)
        case .orbit: orbit = t * 0.8
        }
        node.simdEulerAngles = angles
        rig.simdEulerAngles = SIMD3(0, orbit, 0)
        let shot = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        #if os(macOS)
        guard let cg = shot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let cg = shot.cgImage else { return nil }
        #endif
        let img = CIImage(cgImage: cg)
        return img.transformed(by: CGAffineTransform(scaleX: size.width / img.extent.width, y: size.height / img.extent.height))
    }

    private func build(_ spec: Scene3D, packageURL: URL) -> SCNScene? {
        let scene = SCNScene()
        scene.background.contents = PlatformColor.clear
        scene.lightingEnvironment.contents = Self.environment
        scene.lightingEnvironment.intensity = 1.6
        node = SCNNode()
        let content: SCNNode
        let s = CGFloat(1)
        switch spec.shape {
        case .model:
            guard let path = spec.modelPath, let loaded = try? SCNScene(url: packageURL.appending(path: path)) else { return nil }
            content = SCNNode()
            for child in loaded.rootNode.childNodes { content.addChildNode(child) }
        case .text:
            let g = SCNText(string: spec.text.isEmpty ? " " : spec.text, extrusionDepth: CGFloat(2 + spec.depth * 30))
            g.font = PlatformFont.systemFont(ofSize: 20, weight: .heavy)
            g.flatness = 0.15
            g.chamferRadius = 0.6
            content = SCNNode(geometry: g)
        case .cube: content = SCNNode(geometry: SCNBox(width: s, height: s, length: s, chamferRadius: 0.08))
        case .sphere: let g = SCNSphere(radius: s * 0.62); g.segmentCount = 96; content = SCNNode(geometry: g)
        case .torus: let g = SCNTorus(ringRadius: s * 0.55, pipeRadius: s * 0.22); g.ringSegmentCount = 96; g.pipeSegmentCount = 48; content = SCNNode(geometry: g)
        case .pyramid: content = SCNNode(geometry: SCNPyramid(width: s, height: s, length: s))
        case .capsule: content = SCNNode(geometry: SCNCapsule(capRadius: s * 0.32, height: s * 1.4))
        case .cylinder: content = SCNNode(geometry: SCNCylinder(radius: s * 0.5, height: s * 1.1))
        case .cone: content = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: s * 0.6, height: s * 1.2))
        }
        if let g = content.geometry {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            let c = spec.color
            m.diffuse.contents = PlatformColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
            switch spec.material {
            case .matte: m.roughness.contents = 0.75; m.metalness.contents = 0.0
            case .metal: m.roughness.contents = 0.22; m.metalness.contents = 0.95
            case .gold: m.diffuse.contents = PlatformColor(red: 1, green: 0.76, blue: 0.28, alpha: 1); m.roughness.contents = 0.2; m.metalness.contents = 1.0
            case .glass: m.roughness.contents = 0.04; m.metalness.contents = 0.2; m.transparency = 0.55; m.isDoubleSided = true
            case .neon: m.roughness.contents = 0.5; m.emission.contents = PlatformColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
            }
            g.materials = [m]
        }
        // Centre the content and scale it to a known size, whatever units it came in.
        let (lo, hi) = content.boundingBox
        let mid = SIMD3<Float>(Float(lo.x + hi.x), Float(lo.y + hi.y), Float(lo.z + hi.z)) / 2
        let extent = max(Float(hi.x - lo.x), Float(hi.y - lo.y), Float(hi.z - lo.z), 0.0001)
        let k = (spec.shape == .text ? 2.5 : 1.55) / extent
        content.simdScale = SIMD3(repeating: k)
        content.simdPosition = -mid * k
        node.addChildNode(content)
        scene.rootNode.addChildNode(node)

        rig = SCNNode()
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.fieldOfView = 40
        cam.camera?.zNear = 0.01
        cam.simdPosition = SIMD3(0, 0, 4.2)
        rig.addChildNode(cam)
        scene.rootNode.addChildNode(rig)
        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.light?.intensity = 900
        light.simdEulerAngles = SIMD3(-0.7, 0.6, 0)
        scene.rootNode.addChildNode(light)
        return scene
    }

    /// A soft studio gradient, so metal and glass have something to reflect.
    private static let environment: CGImage = {
        let w = 256, h = 128
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(gray: 0.06, alpha: 1), CGColor(gray: 0.45, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray
        ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.6, 1])!, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 40, y: 80, width: 60, height: 34))
        ctx.fillEllipse(in: CGRect(x: 170, y: 64, width: 44, height: 44))
        return ctx.makeImage()!
    }()
}
