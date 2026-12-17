import CoreImage
import CoreText
import CoreVideo
import Metal
import VeloraCore
import simd

/// What the graph needs to draw one instant. Shared verbatim by preview and export.
public struct FrameRequest {
    public var project: Project
    public var time: CMTime
    /// Decoded, *unoriented* source frame for a clip, plus the track's preferred transform.
    public var source: (UUID) -> (CVPixelBuffer, CGAffineTransform)?
    public var packageURL: URL
    public init(project: Project, time: CMTime, packageURL: URL, source: @escaping (UUID) -> (CVPixelBuffer, CGAffineTransform)?) {
        self.project = project; self.time = time; self.packageURL = packageURL; self.source = source
    }
}

public struct RenderError: Error, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

struct FXParams { var id: Int32; var pass: Int32; var time: Float; var intensity: Float; var p1, p2, p3, p4, p5, p6, p7: Float }
struct GradeParams {
    var exposure, contrast, temperature, tint, saturation, vibrance, blacks, whites, highlights, shadows: Float
    var lutIntensity: Float; var lutSize: Int32
    var lift, gamma, gain, offset: SIMD4<Float>
}
struct LayerParams { var toLayer: simd_float3x3; var crop: SIMD4<Float>; var opacity: Float; var blend: Int32; var flipH: Int32; var flipV: Int32 }
struct TransParams { var id: Int32; var t: Float; var intensity: Float; var angle: Float; var color: SIMD4<Float> }
struct BGParams { var mode: Int32; var invert: Int32; var feather, expansion, blur, shadow: Float; var color: SIMD4<Float> }
struct MaskParams {
    var shape, op, invert, count: Int32
    var rect: SIMD4<Float>
    var rotation, feather, expansion, aspect: Float
    var pts: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
              SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
              SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
              SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
}

/// Recycles working textures between frames; a texture returns to the pool only after its command buffer completes.
final class TexturePool: @unchecked Sendable {
    private let device: MTLDevice
    private let lock = NSLock()
    private var free: [SIMD2<Int>: [MTLTexture]] = [:]
    init(_ device: MTLDevice) { self.device = device }
    func take(_ w: Int, _ h: Int) -> MTLTexture {
        let key = SIMD2(w, h)
        if let t = lock.withLock({ free[key]?.popLast() }) { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }
    func give(_ textures: [MTLTexture]) {
        lock.withLock {
            for t in textures where (free[SIMD2(t.width, t.height)]?.count ?? 0) < 6 { free[SIMD2(t.width, t.height), default: []].append(t) }
        }
    }
    func purge() { lock.withLock { free.removeAll() } }
}

/// The modular render graph: source -> grade -> effects -> masks/segmentation -> transform/transition -> composite -> output.
/// Calls are serialised internally; safe to share between threads.
public final class RenderGraph: @unchecked Sendable {
    public static let shared: RenderGraph = { try! RenderGraph() }()

    public let device: MTLDevice
    let queue: MTLCommandQueue
    let ci: CIContext
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private let pool: TexturePool
    private var textureCache: CVMetalTextureCache!
    private let lock = NSLock()
    private var stills: [String: CIImage] = [:]
    private var luts: [String: MTLTexture] = [:]
    private var curveCache: [ColorGrade: (MTLTexture, MTLTexture)] = [:]
    private let identityLUT: MTLTexture
    private let textRenderer = TextRasterizer()
    let segmenter = PersonSegmenter()
    private lazy var scene3D = Scene3DRenderer(device: device)
    private var pressure: DispatchSourceMemoryPressure?
    static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw RenderError("Metal is not available on this device.") }
        self.device = device; self.queue = queue
        pool = TexturePool(device)
        ci = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: Self.linearSpace, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        // All pipeline states are compiled here, never in the per-frame path.
        let names = ["Common", "Effects", "Grade", "Composite", "Mask", "Transitions", "Scopes"]
        let source = try names.map { name -> String in
            guard let url = Bundle.module.url(forResource: name, withExtension: "metal", subdirectory: "Shaders") else { throw RenderError("Missing shader \(name).metal") }
            return try String(contentsOf: url, encoding: .utf8)
        }.joined(separator: "\n")
        let lib = try device.makeLibrary(source: source, options: nil)
        for f in ["effect", "grade", "composite", "fillColor", "masks", "background", "transition", "scopes"] {
            pipelines[f] = try device.makeComputePipelineState(function: lib.makeFunction(name: f)!)
        }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .rgba32Float; d.width = 1; d.height = 1; d.depth = 1
        identityLUT = device.makeTexture(descriptor: d)!
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
        src.setEventHandler { [weak self] in self?.purgeCaches() }
        src.resume()
        pressure = src
    }

    var scopePipeline: MTLComputePipelineState { pipelines["scopes"]! }

    public func purgeCaches() {
        pool.purge()
        lock.withLock { stills.removeAll(); luts.removeAll(); curveCache.removeAll() }
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    // MARK: Frame

    /// Renders one frame into `output` (32BGRA). `completion` fires when the GPU is done; the caller never blocks on it.
    public func render(_ req: FrameRequest, into output: CVPixelBuffer, completion: @escaping @Sendable (Error?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let w = CVPixelBufferGetWidth(output), h = CVPixelBufferGetHeight(output)
        guard let cb = queue.makeCommandBuffer() else { return completion(RenderError("Could not create a Metal command buffer.")) }
        var used: [MTLTexture] = []
        func temp(_ w: Int, _ h: Int) -> MTLTexture { let t = pool.take(w, h); used.append(t); return t }

        var canvas = temp(w, h)
        var bg = req.project.settings.background
        var color = SIMD4<Float>(Float(bg.r), Float(bg.g), Float(bg.b), Float(bg.a))
        dispatch(cb, "fillColor", [canvas], bytes: &color)
        bg = .clear

        let t = req.time
        // Tracks are stored top-most first; draw bottom-up.
        for track in req.project.tracks.reversed() where track.kind.isVisual && !track.hidden {
            if let (tr, left, right, progress) = activeTransition(track, at: t) {
                let a = temp(w, h), b = temp(w, h), mixed = temp(w, h), clearA = temp(w, h), clearB = temp(w, h)
                var zero = SIMD4<Float>(0, 0, 0, 0)
                dispatch(cb, "fillColor", [clearA], bytes: &zero)
                dispatch(cb, "fillColor", [clearB], bytes: &zero)
                draw(left, req, cb, onto: clearA, into: a, temp: temp)
                draw(right, req, cb, onto: clearB, into: b, temp: temp)
                var p = TransParams(id: tr.kind.shaderID, t: Float(tr.reverse ? 1 - progress : progress), intensity: Float(tr.intensity),
                                    angle: Float(tr.direction * 2 * .pi), color: SIMD4(Float(tr.color.r), Float(tr.color.g), Float(tr.color.b), 1))
                dispatch(cb, "transition", tr.reverse ? [b, a, mixed] : [a, b, mixed], bytes: &p)
                let next = temp(w, h)
                var lp = LayerParams(toLayer: simd_float3x3(diagonal: SIMD3(1 / Float(w), 1 / Float(h), 1)), crop: .zero, opacity: 1, blend: 0, flipH: 0, flipV: 0)
                dispatch(cb, "composite", [mixed, canvas, next], bytes: &lp)
                canvas = next
                continue
            }
            for clip in track.clips where clip.range.containsTime(t) {
                if clip.kind == .adjustment {
                    let processed = applyLook(clip, req, cb, to: canvas, temp: temp)
                    let next = temp(w, h)
                    var lp = LayerParams(toLayer: simd_float3x3(diagonal: SIMD3(1 / Float(w), 1 / Float(h), 1)), crop: .zero,
                                         opacity: Float(clip.transform(at: t).opacity), blend: 0, flipH: 0, flipV: 0)
                    dispatch(cb, "composite", [processed, canvas, next], bytes: &lp)
                    canvas = next
                } else {
                    let next = temp(w, h)
                    if draw(clip, req, cb, onto: canvas, into: next, temp: temp) { canvas = next }
                }
            }
        }

        // Output colour conversion, zero-copy into the destination pixel buffer.
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, output, nil, .bgra8Unorm, w, h, 0, &cvTex)
        guard let cvTex, let outTex = CVMetalTextureGetTexture(cvTex) else { cb.commit(); return completion(RenderError("Could not map the output pixel buffer.")) }
        let space = Self.outputSpace(req.project.settings.colorSpace)
        let image = CIImage(mtlTexture: canvas, options: [.colorSpace: Self.linearSpace])!
        let dest = CIRenderDestination(width: w, height: h, pixelFormat: .bgra8Unorm, commandBuffer: cb) { outTex }
        dest.colorSpace = space
        dest.isFlipped = false
        dest.alphaMode = .premultiplied
        do { _ = try ci.startTask(toRender: image, to: dest) } catch { cb.commit(); return completion(error) }
        CVBufferSetAttachment(output, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, req.project.settings.colorSpace == .displayP3 ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)

        let release = used
        let keep = SendableBox(cvTex)
        cb.addCompletedHandler { [pool] buf in
            withExtendedLifetime(keep) {}
            pool.give(release)
            completion(buf.error)
        }
        cb.commit()
    }

    /// The colour space CoreVideo assigns to buffers with these tags. Video tagged 709 is decoded by Apple's stack with a
    /// ~1.961 gamma, not the textbook 709 OETF; encoding with anything else makes exports lighter than the preview.
    static func outputSpace(_ choice: ColorSpaceChoice) -> CGColorSpace {
        if choice == .displayP3 { return CGColorSpace(name: CGColorSpace.displayP3)! }
        let tags: [CFString: CFString] = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                                          kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                                          kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2]
        return CVImageBufferCreateColorSpaceFromAttachments(tags as CFDictionary)?.takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.itur_709)!
    }

    func activeTransition(_ track: Track, at t: CMTime) -> (Transition, Clip, Clip, Double)? {
        for tr in track.transitions {
            guard let l = track.clips.first(where: { $0.id == tr.leftID }), let r = track.clips.first(where: { $0.id == tr.rightID }) else { continue }
            let half = CMTimeMultiplyByRatio(tr.duration, multiplier: 1, divisor: 2)
            let start = l.end - half
            if t >= start && t < l.end + half {
                // Sample at the centre of the frame so the first and last frames are both mid-transition.
                let fd = 0.5 / 600.0
                return (tr, l, r, tr.easing.map(min(1, ((t - start).seconds + fd) / tr.duration.seconds)))
            }
        }
        return nil
    }

    // MARK: Clip

    @discardableResult
    private func draw(_ clip: Clip, _ req: FrameRequest, _ cb: MTLCommandBuffer, onto base: MTLTexture, into dst: MTLTexture, temp: (Int, Int) -> MTLTexture) -> Bool {
        let cw = dst.width, ch = dst.height
        let tf = clip.transform(at: req.time)
        var layer: MTLTexture
        var fullCanvas = false

        switch clip.kind {
        case .video:
            guard let (pb, pref) = req.source(clip.id) else { passthrough(cb, base, dst); return true }
            var img = CIImage(cvPixelBuffer: pb)
            if !pref.isIdentity {
                // preferredTransform is defined in a top-left coordinate space; Core Image is bottom-left.
                let h0 = img.extent.height
                let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h0)
                img = img.transformed(by: flip.concatenating(pref))
                img = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
            }
            layer = upload(img, cb, maxW: cw, maxH: ch, zoom: tf.scale, temp: temp)
        case .image:
            guard let m = req.project.media(clip.mediaID), let img = still(req.packageURL.appending(path: m.path)) else { passthrough(cb, base, dst); return true }
            layer = upload(img, cb, maxW: cw, maxH: ch, zoom: tf.scale, temp: temp)
        case .solid where clip.scene3D != nil:
            let size = CGSize(width: cw, height: ch)
            guard let spec = clip.scene3D, let img = scene3D.image(spec, time: (req.time - clip.start).seconds, size: size, packageURL: req.packageURL) else { passthrough(cb, base, dst); return true }
            layer = temp(cw, ch)
            var zero = SIMD4<Float>(0, 0, 0, 0)
            dispatch(cb, "fillColor", [layer], bytes: &zero)
            ci.render(img, to: layer, commandBuffer: cb, bounds: CGRect(origin: .zero, size: size), colorSpace: Self.linearSpace)
            layer = flipped(layer, cb, temp: temp)
            fullCanvas = true
        case .solid:
            layer = temp(cw, ch)
            var c = SIMD4<Float>(Float(clip.solidColor.r), Float(clip.solidColor.g), Float(clip.solidColor.b), Float(clip.solidColor.a))
            dispatch(cb, "fillColor", [layer], bytes: &c)
            fullCanvas = true
        case .text:
            guard let spec = clip.text, let img = textRenderer.image(spec, clip: clip, time: req.time, canvas: CGSize(width: cw, height: ch)) else { passthrough(cb, base, dst); return true }
            layer = temp(cw, ch)
            ci.render(img, to: layer, commandBuffer: cb, bounds: CGRect(x: 0, y: 0, width: cw, height: ch), colorSpace: Self.linearSpace)
            layer = flipped(layer, cb, temp: temp)
            fullCanvas = true
        case .audio, .adjustment:
            return false
        }

        layer = applyLook(clip, req, cb, to: layer, temp: temp)

        // Canvas pixel -> layer uv.
        let lw = Double(layer.width), lh = Double(layer.height)
        let fit = fullCanvas ? 1 : (tf.fill ? max(Double(cw) / lw, Double(ch) / lh) : min(Double(cw) / lw, Double(ch) / lh))
        let s = max(tf.scale, 0.0001) * fit
        let dw = lw * s, dh = lh * s
        let ax = (tf.anchorX - 0.5) * dw, ay = (tf.anchorY - 0.5) * dh
        let cx = Double(cw) * (0.5 + tf.x) + ax, cy = Double(ch) * (0.5 + tf.y) + ay
        let rad = tf.rotation * .pi / 180
        let cs = cos(rad), sn = sin(rad)
        // uv = ((R^-1 (p - c)) + a) / d + 0.5
        let m = simd_double3x3(rows: [
            SIMD3(cs / dw, sn / dw, (-cs * cx - sn * cy + ax) / dw + 0.5),
            SIMD3(-sn / dh, cs / dh, (sn * cx - cs * cy + ay) / dh + 0.5),
            SIMD3(0, 0, 1)])
        var full = m
        let ta = clip.value("tiltX", at: req.time, default: clip.tiltX ?? 0) * .pi / 180
        let tb = clip.value("tiltY", at: req.time, default: clip.tiltY ?? 0) * .pi / 180
        if ta != 0 || tb != 0 {
            let f = 1.6 * max(dw, dh)
            let h = simd_double3x3(rows: [SIMD3(f * cos(tb), f * sin(ta) * sin(tb), 0), SIMD3(0, f * cos(ta), 0), SIMD3(-sin(tb), sin(ta) * cos(tb), f)])
            func shift(_ x: Double, _ y: Double) -> simd_double3x3 { simd_double3x3(rows: [SIMD3(1, 0, x), SIMD3(0, 1, y), SIMD3(0, 0, 1)]) }
            // Edge-on has no inverse; draw nothing for that instant.
            guard abs(h.determinant) > f * f * f * 1e-4 else { passthrough(cb, base, dst); return true }
            full = m * shift(cx, cy) * (h.inverse * f) * shift(-cx, -cy)
        }
        var p = LayerParams(toLayer: simd_float3x3(SIMD3<Float>(full.columns.0), SIMD3<Float>(full.columns.1), SIMD3<Float>(full.columns.2)),
                            crop: SIMD4(Float(tf.cropLeft), Float(tf.cropTop), Float(tf.cropRight), Float(tf.cropBottom)),
                            opacity: Float(min(max(tf.opacity, 0), 1)), blend: Int32(clip.blend.index), flipH: tf.flipH ? 1 : 0, flipV: tf.flipV ? 1 : 0)
        dispatch(cb, "composite", [layer, base, dst], bytes: &p)
        return true
    }

    private func passthrough(_ cb: MTLCommandBuffer, _ from: MTLTexture, _ to: MTLTexture) {
        guard let b = cb.makeBlitCommandEncoder() else { return }
        b.copy(from: from, to: to)
        b.endEncoding()
    }

    private func upload(_ image: CIImage, _ cb: MTLCommandBuffer, maxW: Int, maxH: Int, zoom: Double, temp: (Int, Int) -> MTLTexture) -> MTLTexture {
        var img = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        // Decode no larger than what can be seen; keeps preview cheap without touching export quality.
        let need = max(Double(maxW) / img.extent.width, Double(maxH) / img.extent.height) * max(zoom, 1)
        let k = min(1, need, 8192 / max(img.extent.width, img.extent.height))
        if k < 0.999 { img = img.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true) }
        let w = max(1, Int(img.extent.width.rounded())), h = max(1, Int(img.extent.height.rounded()))
        // Core Image is bottom-up; flip so row 0 of the texture is the top of the picture.
        img = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
        let tex = temp(w, h)
        ci.render(img, to: tex, commandBuffer: cb, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: Self.linearSpace)
        return tex
    }

    private func flipped(_ tex: MTLTexture, _ cb: MTLCommandBuffer, temp: (Int, Int) -> MTLTexture) -> MTLTexture {
        let out = temp(tex.width, tex.height)
        var zero = SIMD4<Float>(0, 0, 0, 0)
        let clear = temp(tex.width, tex.height)
        dispatch(cb, "fillColor", [clear], bytes: &zero)
        var p = LayerParams(toLayer: simd_float3x3(diagonal: SIMD3(1 / Float(tex.width), 1 / Float(tex.height), 1)), crop: .zero, opacity: 1, blend: 0, flipH: 0, flipV: 1)
        dispatch(cb, "composite", [tex, clear, out], bytes: &p)
        return out
    }

    private func applyLook(_ clip: Clip, _ req: FrameRequest, _ cb: MTLCommandBuffer, to input: MTLTexture, temp: (Int, Int) -> MTLTexture) -> MTLTexture {
        var tex = input
        let t = req.time
        var g = clip.grade
        if !clip.animations.isEmpty {
            g.exposure = clip.value("grade.exposure", at: t, default: g.exposure)
            g.contrast = clip.value("grade.contrast", at: t, default: g.contrast)
            g.saturation = clip.value("grade.saturation", at: t, default: g.saturation)
            g.temperature = clip.value("grade.temperature", at: t, default: g.temperature)
        }
        if !g.isIdentity {
            let lut = g.lutPath.flatMap { lutTexture(req.packageURL.appending(path: $0)) }
            let (a, b) = curves(g)
            func v(_ w: Wheel) -> SIMD4<Float> { SIMD4(Float(w.r), Float(w.g), Float(w.b), Float(w.master)) }
            var p = GradeParams(exposure: Float(g.exposure), contrast: Float(g.contrast), temperature: Float(g.temperature), tint: Float(g.tint),
                                saturation: Float(g.saturation), vibrance: Float(g.vibrance), blacks: Float(g.blacks), whites: Float(g.whites),
                                highlights: Float(g.highlights), shadows: Float(g.shadows), lutIntensity: Float(g.lutIntensity), lutSize: Int32(lut?.width ?? 0),
                                lift: v(g.lift), gamma: v(g.gamma), gain: v(g.gain), offset: v(g.offset))
            let out = temp(tex.width, tex.height)
            dispatch(cb, "grade", [tex, out, a, b, lut ?? identityLUT], bytes: &p)
            tex = out
        }
        for fx in clip.effects where fx.enabled {
            guard let def = EffectLibrary.effect(fx.effect) else { continue }
            func val(_ k: String) -> Float { Float(clip.value(fx.animationKey(k), at: t, default: fx.values[k] ?? 0)) }
            for pass in 0..<def.passes {
                var p = FXParams(id: def.shaderID, pass: Int32(pass), time: Float((t - clip.start).seconds), intensity: val("intensity"),
                                 p1: val("p1"), p2: val("p2"), p3: val("p3"), p4: val("p4"), p5: val("p5"), p6: val("p6"), p7: val("p7"))
                let out = temp(tex.width, tex.height)
                dispatch(cb, "effect", [tex, out], bytes: &p)
                tex = out
            }
        }
        if clip.background.mode != .off, clip.kind == .video || clip.kind == .image {
            var pixels: CIImage?
            if clip.kind == .video, let (pb, pref) = req.source(clip.id) {
                var img = CIImage(cvPixelBuffer: pb)
                if !pref.isIdentity {
                    let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: img.extent.height)
                    img = img.transformed(by: flip.concatenating(pref)).transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
                }
                pixels = img
            } else if let m = req.project.media(clip.mediaID) { pixels = still(req.packageURL.appending(path: m.path)) }
            if let pixels, let mask = segmenter.mask(for: pixels, clipID: clip.id, time: t, quality: clip.background.quality, context: ci, device: device) {
                let b = clip.background
                var p = BGParams(mode: Int32(BackgroundMode.allCases.firstIndex(of: b.mode)!), invert: b.invert ? 1 : 0, feather: Float(b.feather),
                                 expansion: Float(b.expansion), blur: Float(b.blur), shadow: Float(b.shadow), color: SIMD4(Float(b.color.r), Float(b.color.g), Float(b.color.b), 1))
                var bgTex = mask
                if b.mode == .image, let path = b.imagePath, let img = still(req.packageURL.appending(path: path)) {
                    let e = img.extent, k = max(CGFloat(tex.width) / e.width, CGFloat(tex.height) / e.height)
                    var f = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
                    f = f.transformed(by: CGAffineTransform(translationX: (CGFloat(tex.width) - f.extent.width) / 2 - f.extent.minX, y: (CGFloat(tex.height) - f.extent.height) / 2 - f.extent.minY))
                    f = f.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(tex.height)))
                    bgTex = temp(tex.width, tex.height)
                    ci.render(f, to: bgTex, commandBuffer: cb, bounds: CGRect(x: 0, y: 0, width: tex.width, height: tex.height), colorSpace: Self.linearSpace)
                }
                let out = temp(tex.width, tex.height)
                dispatch(cb, "background", [tex, out, mask, bgTex], bytes: &p)
                tex = out
            }
        }
        if !clip.masks.isEmpty {
            var list = clip.masks.map { m -> MaskParams in
                var p = MaskParams(shape: Int32(MaskShape.allCases.firstIndex(of: m.shape)!), op: Int32(MaskOp.allCases.firstIndex(of: m.op)!),
                                   invert: m.invert ? 1 : 0, count: Int32(min(m.points.count, 32)),
                                   rect: SIMD4(Float(clip.value("mask.x", at: t, default: m.x)), Float(clip.value("mask.y", at: t, default: m.y)), Float(m.width), Float(m.height)),
                                   rotation: Float(m.rotation * .pi / 180), feather: Float(clip.value("mask.feather", at: t, default: m.feather)),
                                   expansion: Float(m.expansion), aspect: Float(tex.width) / Float(tex.height),
                                   pts: (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero,
                                         .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero))
                withUnsafeMutableBytes(of: &p.pts) { raw in
                    let dst = raw.bindMemory(to: SIMD2<Float>.self)
                    for (i, pt) in m.points.prefix(32).enumerated() { dst[i] = SIMD2(Float(pt.x), Float(pt.y)) }
                }
                return p
            }
            let out = temp(tex.width, tex.height)
            if let buf = device.makeBuffer(bytes: &list, length: MemoryLayout<MaskParams>.stride * list.count), let e = cb.makeComputeCommandEncoder() {
                var n = Int32(list.count)
                e.setBuffer(buf, offset: 0, index: 0)
                e.setBytes(&n, length: 4, index: 1)
                run(e, "masks", [tex, out], out)
                tex = out
            }
        }
        return tex
    }

    // MARK: Helpers

    private func dispatch<T>(_ cb: MTLCommandBuffer, _ name: String, _ textures: [MTLTexture], bytes: inout T) {
        guard let e = cb.makeComputeCommandEncoder() else { return }
        e.setBytes(&bytes, length: MemoryLayout<T>.stride, index: 0)
        let out = textures[name == "fillColor" ? 0 : (name == "composite" || name == "transition" ? 2 : 1)]
        run(e, name, textures, out)
    }
    private func run(_ e: MTLComputeCommandEncoder, _ name: String, _ textures: [MTLTexture], _ out: MTLTexture) {
        let p = pipelines[name]!
        e.setComputePipelineState(p)
        for (i, t) in textures.enumerated() { e.setTexture(t, index: i) }
        e.dispatchThreads(MTLSize(width: out.width, height: out.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
    }

    private func still(_ url: URL) -> CIImage? {
        if let s = stills[url.path] { return s }
        guard let img = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        if stills.count > 24 { stills.removeAll() }
        stills[url.path] = img
        return img
    }

    private func lutTexture(_ url: URL) -> MTLTexture? {
        if let t = luts[url.path] { return t }
        guard let text = try? String(contentsOf: url, encoding: .utf8), let lut = try? CubeLUT(text: text) else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .rgba32Float; d.width = lut.size; d.height = lut.size; d.depth = lut.size
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        lut.data.withUnsafeBytes {
            t.replace(region: MTLRegionMake3D(0, 0, 0, lut.size, lut.size, lut.size), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: lut.size * 16, bytesPerImage: lut.size * lut.size * 16)
        }
        luts[url.path] = t
        return t
    }

    private func curves(_ g: ColorGrade) -> (MTLTexture, MTLTexture) {
        var key = ColorGrade()
        key.master = g.master; key.red = g.red; key.green = g.green; key.blue = g.blue
        key.hueVsHue = g.hueVsHue; key.hueVsSat = g.hueVsSat; key.lumaVsSat = g.lumaVsSat
        if let c = curveCache[key] { return c }
        func make(_ rows: [[Float]]) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 256, height: 1, mipmapped: false)
            let t = device.makeTexture(descriptor: d)!
            var data = [Float](repeating: 0, count: 1024)
            for i in 0..<256 { for c in 0..<4 { data[i * 4 + c] = rows[c][i] } }
            t.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0, withBytes: data, bytesPerRow: 4096)
            return t
        }
        let half: (Double) -> Double = { _ in 0.5 }
        let out = (make([ColorGrade.sample(g.master), ColorGrade.sample(g.red), ColorGrade.sample(g.green), ColorGrade.sample(g.blue)]),
                   make([ColorGrade.sample(g.hueVsHue, neutral: half), ColorGrade.sample(g.hueVsSat, neutral: half), ColorGrade.sample(g.lumaVsSat, neutral: half), ColorGrade.sample([], neutral: half)]))
        if curveCache.count > 64 { curveCache.removeAll() }
        curveCache[key] = out
        return out
    }
}

struct SendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
