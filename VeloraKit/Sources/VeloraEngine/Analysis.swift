import AVFoundation
import CoreImage
import Vision
import VeloraCore

/// Video analysis. Everything here measures real frames; when nothing is found, it says so rather than guessing.
public enum VideoAnalysis {
    /// Streams upright, downscaled frames from a source time range at roughly `fps`.
    static func forEachFrame(_ url: URL, range: CMTimeRange, fps: Double, maxSide: CGFloat,
                             _ body: (Double, CGImage) throws -> Bool) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        let tol = CMTime.s(0.4 / fps)
        gen.requestedTimeToleranceBefore = tol; gen.requestedTimeToleranceAfter = tol
        let n = max(1, Int(range.duration.seconds * fps))
        let times = (0..<n).map { range.start + .s(Double($0) / fps) }
        for await r in gen.images(for: times) {
            try Task.checkCancellation()
            guard case let .success(req, image, _) = r else { continue }
            if try !body(req.seconds, image) { gen.cancelAllCGImageGeneration(); break }
        }
    }

    static func thumbnailBytes(_ img: CGImage, w: Int = 64, h: Int = 36) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: w * h * 4)
        d.withUnsafeMutableBytes {
            let c = CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return d
    }

    static func histogram(_ px: [UInt8]) -> [Float] {
        var h = [Float](repeating: 0, count: 48)
        for i in stride(from: 0, to: px.count, by: 4) {
            for c in 0..<3 { h[c * 16 + Int(px[i + c]) / 16] += 1 }
        }
        let n = Float(px.count / 4)
        return h.map { $0 / n }
    }
    static func distance(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / 6 }

    /// Source times (seconds) of shot boundaries. A candidate only counts if the picture is *still* different
    /// a few samples later, which rejects single-frame flashes.
    public static func sceneCuts(_ url: URL, range: CMTimeRange, threshold: Float = 0.35) async throws -> [Double] {
        var samples: [(t: Double, h: [Float])] = []
        try await forEachFrame(url, range: range, fps: 12, maxSide: 160) { t, img in
            samples.append((t, histogram(thumbnailBytes(img))))
            return true
        }
        guard samples.count > 4 else { return [] }
        var cuts: [Double] = []
        for i in 1..<samples.count {
            guard distance(samples[i - 1].h, samples[i].h) > threshold else { continue }
            let later = samples[min(samples.count - 1, i + 3)].h
            guard distance(samples[i - 1].h, later) > threshold else { continue }
            // ...and must not merely be the return from a flash.
            guard distance(samples[max(0, i - 3)].h, samples[i].h) > threshold else { continue }
            if let last = cuts.last, samples[i].t - last < 0.5 { continue }
            cuts.append(samples[i].t)
        }
        return cuts
    }

    /// Crop-path keyframes (clip-source seconds -> x offset in canvas widths) that keep the main person in frame.
    /// Returns nil if no face or person was detected at all.
    public static func reframePath(_ url: URL, range: CMTimeRange, sourceAspect: Double, canvasAspect: Double) async throws -> [(t: Double, x: Double)]? {
        var raw: [(Double, Double?)] = []
        try await forEachFrame(url, range: range, fps: 4, maxSide: 640) { t, img in
            let faces = VNDetectFaceRectanglesRequest(), people = VNDetectHumanRectanglesRequest()
            people.upperBodyOnly = false
            try? VNImageRequestHandler(cgImage: img).perform([faces, people])
            let boxes = (faces.results?.map(\.boundingBox) ?? []) + (faces.results?.isEmpty == false ? [] : people.results?.map(\.boundingBox) ?? [])
            raw.append((t, boxes.max { $0.width * $0.height < $1.width * $1.height }.map { Double($0.midX) }))
            return true
        }
        guard raw.contains(where: { $0.1 != nil }) else { return nil }
        var last = raw.first { $0.1 != nil }!.1!
        let filled = raw.map { item -> (Double, Double) in
            if let v = item.1 { last = v }
            return (item.0, last)
        }
        // With aspect-fill, the picture is this many canvas-widths wide.
        let drawn = max(1, sourceAspect / canvasAspect), limit = (drawn - 1) / 2
        return filled.indices.map { i in
            let lo = max(0, i - 3), hi = min(filled.count - 1, i + 3)
            let mean = filled[lo...hi].map(\.1).reduce(0, +) / Double(hi - lo + 1)
            return (filled[i].0, min(limit, max(-limit, (0.5 - mean) * drawn)))
        }
    }

    public struct TrackSample: Sendable { public let t: Double; public let box: CGRect; public let confidence: Float }

    /// Tracks a user-selected box (normalised, top-left origin, in the upright source frame).
    /// Stops at the first frame where Vision loses the object; the caller sees a short result.
    public static func track(_ url: URL, range: CMTimeRange, box: CGRect) async throws -> [TrackSample] {
        let handler = VNSequenceRequestHandler()
        var observation = VNDetectedObjectObservation(boundingBox: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        var out: [TrackSample] = []
        try await forEachFrame(url, range: range, fps: 15, maxSide: 640) { t, img in
            let req = VNTrackObjectRequest(detectedObjectObservation: observation)
            req.trackingLevel = .accurate
            do { try handler.perform([req], on: img) } catch { return false }
            guard let o = req.results?.first as? VNDetectedObjectObservation, o.confidence > 0.3 else { return false }
            observation = o
            let b = o.boundingBox
            out.append(TrackSample(t: t, box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height), confidence: o.confidence))
            return true
        }
        return out
    }

    public struct Stabilization: Sendable {
        public let offsets: [(t: Double, x: Double, y: Double)]
        public let scale: Double
    }

    /// Translation-only stabilisation. Offsets are fractions of frame width/height (+y down); `scale` hides the edges.
    public static func stabilize(_ url: URL, range: CMTimeRange, strength: Double) async throws -> Stabilization {
        var prev: CGImage?, prevHist: [Float] = []
        var path: [(t: Double, x: Double, y: Double, segment: Int)] = []
        var x = 0.0, y = 0.0, segment = 0
        try await forEachFrame(url, range: range, fps: 15, maxSide: 480) { t, img in
            let h = histogram(thumbnailBytes(img))
            if let p = prev {
                if distance(prevHist, h) > 0.35 { segment += 1; x = 0; y = 0 }
                else {
                    let req = VNTranslationalImageRegistrationRequest(targetedCGImage: img, options: [:])
                    try? VNImageRequestHandler(cgImage: p).perform([req])
                    if let a = req.results?.first?.alignmentTransform {
                        x -= a.tx / Double(img.width)
                        y += a.ty / Double(img.height)
                    }
                }
            }
            prev = img; prevHist = h
            path.append((t, x, y, segment))
            return true
        }
        var out: [(Double, Double, Double)] = []
        let radius = 12, maxOffset = 0.065
        for i in path.indices {
            var sx = 0.0, sy = 0.0, ws = 0.0
            for j in max(0, i - radius)...min(path.count - 1, i + radius) where path[j].segment == path[i].segment {
                let w = exp(-Double((i - j) * (i - j)) / 50)
                sx += path[j].x * w; sy += path[j].y * w; ws += w
            }
            out.append((path[i].t, min(maxOffset, max(-maxOffset, (sx / ws - path[i].x) * strength)), min(maxOffset, max(-maxOffset, (sy / ws - path[i].y) * strength))))
        }
        let worst = out.map { max(abs($0.1), abs($0.2)) }.max() ?? 0
        return Stabilization(offsets: out.map { (t: $0.0, x: $0.1, y: $0.2) }, scale: 1 + 2 * worst)
    }

    /// Exposure, white balance and contrast suggestions measured from sampled frames.
    public static func autoEnhance(_ url: URL, range: CMTimeRange, isImage: Bool = false) async throws -> ColorGrade {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        var lumas: [Int] = []
        func add(_ img: CGImage) {
            let px = thumbnailBytes(img)
            for i in stride(from: 0, to: px.count, by: 4) {
                r += Double(px[i]); g += Double(px[i + 1]); b += Double(px[i + 2]); n += 1
                lumas.append((Int(px[i]) * 54 + Int(px[i + 1]) * 183 + Int(px[i + 2]) * 19) / 256)
            }
        }
        if isImage {
            guard let ci = CIImage(contentsOf: url), let cg = CIContext().createCGImage(ci, from: ci.extent) else { throw RenderError("Could not read the image.") }
            add(cg)
        } else {
            try await forEachFrame(url, range: range, fps: max(0.5, min(2, 12 / max(range.duration.seconds, 0.1))), maxSide: 160) { _, img in add(img); return true }
        }
        guard n > 0 else { throw RenderError("No frames could be analysed.") }
        lumas.sort()
        let p05 = Double(lumas[lumas.count / 20]) / 255, p50 = Double(lumas[lumas.count / 2]) / 255, p95 = Double(lumas[lumas.count * 19 / 20]) / 255
        var out = ColorGrade()
        out.exposure = min(1, max(-1, log2(0.45 / max(p50, 0.05)) * 0.6))
        out.contrast = min(0.35, max(0, (0.75 - (p95 - p05)) * 0.6))
        out.temperature = min(0.3, max(-0.3, (b - r) / max(r + b, 1) * 0.8))
        out.tint = min(0.2, max(-0.2, (g - (r + b) / 2) / max(g, 1) * 0.5))
        return out
    }

    /// Picks the highest-motion, well-exposed windows of a source range, up to `target` seconds, in source order.
    public static func highlights(_ url: URL, range: CMTimeRange, target: Double, window: Double = 3) async throws -> [ClosedRange<Double>] {
        var samples: [(t: Double, motion: Double, luma: Double)] = []
        var prev: [UInt8]?
        try await forEachFrame(url, range: range, fps: 4, maxSide: 160) { t, img in
            let px = thumbnailBytes(img)
            var diff = 0, luma = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                if let p = prev { diff += abs(Int(px[i + 1]) - Int(p[i + 1])) }
                luma += Int(px[i + 1])
            }
            let n = Double(px.count / 4)
            samples.append((t, Double(diff) / n / 255, Double(luma) / n / 255))
            prev = px
            return true
        }
        let start = range.start.seconds, end = range.end.seconds
        var windows: [(r: ClosedRange<Double>, score: Double)] = []
        var a = start
        while a + 0.5 < end {
            let b = min(end, a + window)
            let s = samples.filter { $0.t >= a && $0.t < b }
            if !s.isEmpty {
                let motion = s.map(\.motion).reduce(0, +) / Double(s.count), luma = s.map(\.luma).reduce(0, +) / Double(s.count)
                windows.append((a...b, motion * (luma > 0.08 && luma < 0.92 ? 1 : 0.2)))
            }
            a = b
        }
        var picked: [ClosedRange<Double>] = [], total = 0.0
        for w in windows.sorted(by: { $0.score > $1.score }) where total < target {
            let len = min(w.r.upperBound - w.r.lowerBound, target - total)
            guard len >= 0.5 else { break }
            picked.append(w.r.lowerBound...(w.r.lowerBound + len))
            total += len
        }
        return picked.sorted { $0.lowerBound < $1.lowerBound }
    }
}
