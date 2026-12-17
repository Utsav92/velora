import CoreImage
import CoreMedia
import Metal
import VeloraCore
import Vision

/// Vision person segmentation with temporal smoothing and a bounded mask cache.
/// This is a person model. It does not segment arbitrary objects.
final class PersonSegmenter: @unchecked Sendable {
    static func configure(_ request: VNRequest) {
        #if targetEnvironment(simulator)
        // The Simulator has no Neural Engine or usable GPU path for Vision's models.
        if let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
            }
        }
        #endif
    }

    /// Probed once. False means background removal cannot run on this device.
    static let isAvailable: Bool = {
        let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = ctx?.makeImage() else { return false }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .fast
        configure(request)
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
            print("Person segmentation unavailable: \(error)")
            return false
        }
        return request.results?.first != nil
    }()

    private struct State { var time: Double; var values: [UInt8]; var w: Int; var h: Int }
    private var history: [UUID: State] = [:]
    private var cache: [String: MTLTexture] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    func mask(for image: CIImage, clipID: UUID, time: CMTime, quality: SegmentationQuality, context: CIContext, device: MTLDevice) -> MTLTexture? {
        lock.lock(); defer { lock.unlock() }
        let key = "\(clipID)|\(Int((time.seconds * 600).rounded()))|\(quality)|\(Int(image.extent.width))"
        if let t = cache[key] { return t }

        let limit: CGFloat = quality == .fast ? 512 : quality == .balanced ? 960 : 1920
        let k = min(1, limit / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
        guard let cg = context.createCGImage(small, from: small.extent) else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = quality == .fast ? .fast : quality == .balanced ? .balanced : .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        Self.configure(request)
        do { try VNImageRequestHandler(cgImage: cg).perform([request]) } catch { return nil }
        guard let pb = request.results?.first?.pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var values = [UInt8](repeating: 0, count: w * h)
        if let base = CVPixelBufferGetBaseAddress(pb) {
            values.withUnsafeMutableBytes { dst in
                for y in 0..<h { memcpy(dst.baseAddress! + y * w, base + y * row, w) }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)

        // Temporal smoothing against the previous frame of the same clip; reset on seeks and scene cuts.
        if let prev = history[clipID], prev.w == w, prev.h == h, time.seconds > prev.time, time.seconds - prev.time < 0.12 {
            var diff = 0
            for i in stride(from: 0, to: values.count, by: 7) { diff += abs(Int(values[i]) - Int(prev.values[i])) }
            if diff / max(1, values.count / 7) < 60 {
                for i in values.indices { values[i] = UInt8((Int(values[i]) * 7 + Int(prev.values[i]) * 3) / 10) }
            }
        }
        history[clipID] = State(time: time.seconds, values: values, w: w, h: h)

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: values, bytesPerRow: w)
        cache[key] = tex
        order.append(key)
        while order.count > 90 { cache[order.removeFirst()] = nil }
        return tex
    }
}
