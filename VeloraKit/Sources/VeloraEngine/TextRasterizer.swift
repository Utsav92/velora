import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import VeloraCore

/// Rasterises text with Core Text at the final output resolution, including entrance/loop/exit animation.
final class TextRasterizer {
    func image(_ spec: TextSpec, clip: Clip, time: CMTime, canvas: CGSize) -> CIImage? {
        let local = (time - clip.start).seconds, dur = clip.duration.seconds
        let ad = min(spec.animationDuration, dur / 2)
        let inP = ad > 0 ? min(1, local / ad) : 1
        let outP = ad > 0 ? min(1, max(0, (local - (dur - ad)) / ad)) : 0
        let e = Interpolation.easeOut.map(inP), x = Interpolation.easeIn.map(outP)

        var alpha = 1.0, scale = 1.0, dx = 0.0, dy = 0.0, blur = 0.0
        var visible = spec.string.count
        switch spec.entrance {
        case .none: break
        case .fade: alpha = e
        case .slide: alpha = e; dx = -(1 - e) * canvas.width * 0.25
        case .typewriter, .reveal: visible = Int((Double(spec.string.count) * inP).rounded())
        case .zoom: alpha = e; scale = 0.6 + 0.4 * e
        case .bounce: alpha = min(1, inP * 3); scale = 1 + 0.25 * sin(inP * .pi * 2.5) * (1 - inP) - (inP < 0.2 ? (0.2 - inP) * 2 : 0)
        }
        switch spec.loop {
        case .none: break
        case .pulse: scale *= 1 + 0.04 * sin(local * 4)
        case .float: dy = sin(local * 2) * canvas.height * 0.012
        case .shimmer: alpha *= 0.82 + 0.18 * sin(local * 6)
        case .wave: dy = sin(local * 5) * canvas.height * 0.008; dx += cos(local * 5) * canvas.width * 0.004
        case .flicker: alpha *= Int(local * 12) % 7 == 3 ? 0.35 : 1
        }
        switch spec.exit {
        case .none: break
        case .fade, .dissolve: alpha *= 1 - x
        case .slide: alpha *= 1 - x; dx += x * canvas.width * 0.25
        case .shrink: alpha *= 1 - x; scale *= 1 - 0.5 * x
        case .blur: alpha *= 1 - x; blur = x * canvas.height * 0.02
        }
        guard alpha > 0.001 else { return nil }

        let w = Int(canvas.width), h = Int(canvas.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let px = spec.size * canvas.height
        var font = CTFontCreateWithName(spec.font as CFString, px, nil)
        if spec.bold, let b = CTFontCreateCopyWithSymbolicTraits(font, px, nil, .traitBold, .traitBold) { font = b }

        func cg(_ c: RGBA) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        let str = NSMutableAttributedString(string: spec.string)
        let full = NSRange(location: 0, length: str.length)
        var align: CTTextAlignment = spec.align == .left ? .left : spec.align == .right ? .right : .center
        var mult = CGFloat(spec.lineSpacing)
        let para = withUnsafeBytes(of: &align) { a in
            withUnsafeBytes(of: &mult) { m in
                let settings = [CTParagraphStyleSetting(spec: .alignment, valueSize: a.count, value: a.baseAddress!),
                                CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: m.count, value: m.baseAddress!)]
                return CTParagraphStyleCreate(settings, 2)
            }
        }
        str.addAttributes([.init(kCTFontAttributeName as String): font,
                           .init(kCTForegroundColorAttributeName as String): cg(spec.color),
                           .init(kCTParagraphStyleAttributeName as String): para,
                           .init(kCTKernAttributeName as String): spec.tracking * px / 40], range: full)
        if spec.highlightWords, let word = spec.words.last(where: { local >= $0.start && local < $0.end }) {
            // Locate the n-th recognised word in the string.
            let ns = spec.string as NSString
            var search = NSRange(location: 0, length: ns.length)
            for wd in spec.words {
                let r = ns.range(of: wd.text, options: [], range: search)
                guard r.location != NSNotFound else { break }
                if wd == word { str.addAttribute(.init(kCTForegroundColorAttributeName as String), value: cg(spec.highlightColor), range: r); break }
                search = NSRange(location: NSMaxRange(r), length: ns.length - NSMaxRange(r))
            }
        }
        if visible < spec.string.count {
            // Hide, rather than remove, unrevealed characters so layout stays stable.
            let start = spec.string.index(spec.string.startIndex, offsetBy: visible)
            str.addAttribute(.init(kCTForegroundColorAttributeName as String), value: CGColor(gray: 0, alpha: 0), range: NSRange(start..., in: spec.string))
        }

        let setter = CTFramesetterCreateWithAttributedString(str)
        let maxW = canvas.width * spec.wrapWidth
        var size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: maxW, height: .greatestFiniteMagnitude), nil)
        size = CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2)
        let rect = CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2, width: size.width, height: size.height)
        if spec.background.a > 0 {
            ctx.setFillColor(cg(spec.background))
            let pad = px * 0.3
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: -pad, dy: -pad * 0.6), cornerWidth: px * 0.18, cornerHeight: px * 0.18, transform: nil))
            ctx.fillPath()
        }
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil)
        if spec.outline > 0 {
            let stroke = NSMutableAttributedString(attributedString: str)
            stroke.addAttributes([.init(kCTStrokeWidthAttributeName as String): spec.outline * 100,
                                  .init(kCTStrokeColorAttributeName as String): cg(spec.outlineColor)], range: full)
            let sf = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(stroke), CFRange(), CGPath(rect: rect, transform: nil), nil)
            ctx.saveGState(); ctx.setLineJoin(.round); CTFrameDraw(sf, ctx); ctx.restoreGState()
        }
        ctx.saveGState()
        if spec.glow > 0 { ctx.setShadow(offset: .zero, blur: px * spec.glow, color: cg(spec.color)) }
        else if spec.shadow > 0 { ctx.setShadow(offset: CGSize(width: 0, height: -px * 0.04), blur: px * 0.15, color: CGColor(gray: 0, alpha: spec.shadow)) }
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
        guard let base = ctx.makeImage() else { return nil }
        var img = CIImage(cgImage: base)
        if let to = spec.gradientTo {
            let g = CIFilter.linearGradient()
            g.point0 = CGPoint(x: rect.minX, y: 0); g.point1 = CGPoint(x: rect.maxX, y: 0)
            g.color0 = CIColor(cgColor: cg(spec.color)); g.color1 = CIColor(cgColor: cg(to))
            if let grad = g.outputImage {
                img = grad.cropped(to: img.extent).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
            }
        }
        if blur > 0.3 { img = img.applyingGaussianBlur(sigma: blur) }
        let c = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        if scale != 1 || dx != 0 || dy != 0 {
            img = img.transformed(by: CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: c.x + dx, y: c.y - dy)))
        }
        if alpha < 0.999 {
            img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
        }
        return img.cropped(to: CGRect(origin: .zero, size: canvas))
    }
}
