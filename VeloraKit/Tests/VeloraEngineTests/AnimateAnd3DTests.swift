import CoreImage
import CoreVideo
import Foundation
import Testing
import VeloraCore
@testable import VeloraEngine

@Suite(.serialized) struct AnimateAnd3DTests {
    /// Fraction of pixels that are clearly not the black background.
    private func coverage(_ configure: (inout Clip) -> Void, at t: Double = 0.5) async throws -> Double {
        var p = Project(name: "t", settings: ProjectSettings(width: 160, height: 90))
        var c = Clip(kind: .solid, name: "s", start: .zero, duration: .s(3))
        c.solidColor = RGBA(1, 1, 1)
        configure(&c)
        let v = p.tracks.firstIndex { $0.name == "V1" }!
        p.tracks[v].clips = [c]
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let out = SendableBox(pb!)
        let req = SendableBox(FrameRequest(project: p, time: .s(t), packageURL: URL.temporaryDirectory) { _ in nil })
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            RenderGraph.shared.render(req.value, into: out.value) { e in if let e { k.resume(throwing: e) } else { k.resume() } }
        }
        CVPixelBufferLockBaseAddress(out.value, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(out.value, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(out.value)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(out.value)
        var lit = 0
        for y in 0..<90 { for x in 0..<160 {
            let i = y * row + x * 4
            if Int(base[i]) + Int(base[i + 1]) + Int(base[i + 2]) > 60 { lit += 1 }
        } }
        return Double(lit) / Double(160 * 90)
    }

    @Test func tiltForeshortens() async throws {
        let flat = try await coverage { $0.transform.scale = 0.6 }
        let tilted = try await coverage { $0.transform.scale = 0.6; $0.tiltY = 60 }
        #expect(abs(flat - 0.36) < 0.03)
        #expect(tilted > 0.1 && tilted < flat * 0.8)
    }

    @Test(arguments: Scene3D.Shape.allCases.filter { $0 != .model }) func shapeDraws(_ shape: Scene3D.Shape) async throws {
        let area = try await coverage { c in
            var s = Scene3D(shape); s.material = .neon; s.color = RGBA(1, 1, 1)
            c.solidColor = RGBA(0, 0, 0, 0); c.scene3D = s
        }
        #expect(area > 0.02 && area < 0.85, "\(shape) covered \(area)")
    }

    @Test(arguments: AnimationPreset.allCases) func presetChangesTheClip(_ preset: AnimationPreset) {
        let clip = Clip(kind: .text, name: "t", start: .zero, duration: .s(3))
        let tracks = preset.tracks(for: clip)
        #expect(!tracks.isEmpty)
        for (key, track) in tracks {
            #expect(AnimationPreset.keys.contains(key))
            #expect(Set(track.keys.map(\.value)).count > 1)
            #expect(track.keys.allSatisfy { $0.value.isFinite && $0.time >= 0 && $0.time <= 3.001 })
        }
    }

    @Test func clipsSavedBeforeTiltStillDecode() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Clip(kind: .video, name: "old", start: .zero, duration: .s(1)))) as? [String: Any])
        for k in ["tiltX", "tiltY", "scene3D"] { json[k] = nil }
        let clip = try JSONDecoder().decode(Clip.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(clip.tiltX == nil && clip.scene3D == nil)
    }
}
