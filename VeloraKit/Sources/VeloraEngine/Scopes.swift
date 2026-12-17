import AVFoundation
import MetalKit
import VeloraCore

/// Video scopes, binned on the GPU from a rendered timeline frame.
public struct ScopeImages: Sendable {
    public let histogram, waveform, parade, vectorscope: CGImage

    public static func measure(_ project: Project, packageURL: URL, at time: CMTime) async throws -> ScopeImages {
        let built = try await CompositionBuilder.build(project, packageURL: packageURL, renderScale: 0.25)
        let gen = AVAssetImageGenerator(asset: built.composition)
        gen.videoComposition = built.videoComposition
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        let frame = try await gen.image(at: max(.zero, time)).image
        return try RenderGraph.shared.scopes(frame)
    }
}

extension RenderGraph {
    func scopes(_ image: CGImage) throws -> ScopeImages {
        let tex = try MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: true])
        let count = 768 + 32768 * 4 + 65536
        guard let buf = device.makeBuffer(length: count * 4, options: .storageModeShared), let cb = queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { throw RenderError("Could not allocate scope buffers.") }
        memset(buf.contents(), 0, count * 4)
        var grid = SIMD2<UInt32>(512, 288)
        e.setComputePipelineState(scopePipeline)
        e.setTexture(tex, index: 0)
        e.setBuffer(buf, offset: 0, index: 0)
        e.setBytes(&grid, length: 8, index: 1)
        e.dispatchThreads(MTLSize(width: 512, height: 288, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()   // on-demand measurement, not the playback path
        let bins = Array(UnsafeBufferPointer(start: buf.contents().assumingMemoryBound(to: UInt32.self), count: count))

        func make(_ w: Int, _ h: Int, _ px: (Int, Int) -> (Double, Double, Double)) -> CGImage {
            var data = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h { for x in 0..<w {
                let c = px(x, y), i = (y * w + x) * 4
                data[i] = UInt8(min(1, c.0) * 255); data[i + 1] = UInt8(min(1, c.1) * 255); data[i + 2] = UInt8(min(1, c.2) * 255)
            } }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        }
        func density(_ n: UInt32) -> Double { n == 0 ? 0 : min(1, 0.25 + log2(Double(n)) / 6) }
        let peak = Double(max(1, bins[1..<255].max() ?? 1, bins[257..<511].max() ?? 1, bins[513..<767].max() ?? 1))
        let hist = make(256, 160) { x, y in
            func on(_ c: Int) -> Double { Double(bins[c * 256 + x]) / peak * 160 > Double(160 - y) ? 0.9 : 0 }
            return (on(0), on(1), on(2))
        }
        let wave = make(256, 128) { x, y in
            let d = density(bins[768 + (127 - y) * 256 + x]); return (d * 0.7, d, d * 0.75)
        }
        let parade = make(768, 128) { x, y in
            let ch = x / 256, d = density(bins[768 + 32768 * (1 + ch) + (127 - y) * 256 + x % 256])
            return ch == 0 ? (d, d * 0.2, d * 0.2) : ch == 1 ? (d * 0.2, d, d * 0.2) : (d * 0.3, d * 0.45, d)
        }
        let vec = make(256, 256) { x, y in
            let d = density(bins[768 + 32768 * 4 + (255 - y) * 256 + x])
            let grid = x == 128 || y == 128 ? 0.15 : 0.0
            return (d * 0.6 + grid, d + grid, d * 0.8 + grid)
        }
        return ScopeImages(histogram: hist, waveform: wave, parade: parade, vectorscope: vec)
    }
}
