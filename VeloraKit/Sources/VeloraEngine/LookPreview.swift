import CoreImage
import CoreVideo
import Foundation
import VeloraCore

/// Small previews of effects and color looks, drawn on a frame of the user's own footage.
public actor LookPreview {
    public static let shared = LookPreview()
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []
    private var frameFiles: [String: String] = [:]
    private let dir = URL.temporaryDirectory.appending(path: "VeloraLookPreview-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let context = CIContext()

    public func image(frame: CGImage, frameKey: String, effects: [EffectInstance] = [], grade: ColorGrade = ColorGrade()) async -> CGImage? {
        var h = Hasher()
        h.combine(frameKey); h.combine(grade); h.combine(effects.map(\.effect)); h.combine(effects.map(\.values))
        let key = String(h.finalize())
        if let c = cache[key] { return c }
        if Task.isCancelled { return nil }
        let name: String
        if let n = frameFiles[frameKey] { name = n } else {
            name = "\(UUID().uuidString).png"
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try context.writePNGRepresentation(of: CIImage(cgImage: frame), to: dir.appending(path: name), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            } catch { return nil }
            frameFiles[frameKey] = name
        }
        let w = 240, ht = max(2, Int(240.0 * Double(frame.height) / Double(max(frame.width, 1))) / 2 * 2)
        var p = Project(name: "preview", settings: ProjectSettings(width: w, height: ht))
        let m = MediaItem(name: "frame", kind: .image, path: name)
        p.media = [m]
        guard let v = p.tracks.firstIndex(where: { $0.kind == .video }) else { return nil }
        var clip = Clip(kind: .image, name: "frame", mediaID: m.id, start: .zero, duration: .s(3))
        clip.effects = effects; clip.grade = grade
        p.tracks[v].clips = [clip]
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, ht, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        let out = SendableBox(pb)
        let req = SendableBox(FrameRequest(project: p, time: .s(0.83), packageURL: dir) { _ in nil })
        let ok: Bool = await withCheckedContinuation { k in
            RenderGraph.shared.render(req.value, into: out.value) { e in k.resume(returning: e == nil) }
        }
        let ci = CIImage(cvPixelBuffer: out.value)
        guard ok, let img = context.createCGImage(ci, from: ci.extent) else { return nil }
        cache[key] = img; order.append(key)
        while order.count > 400 { cache[order.removeFirst()] = nil }
        return img
    }
}
