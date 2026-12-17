import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Illustrated placeholder pictures for the built-in templates. Drawn in code, so there is nothing to bundle or license.
enum TemplateArt {
    enum Motif: CaseIterable { case mountains, skyline, waves, dunes, forest, bokeh, burst, synthwave, orbs, house }

    static func image(_ motif: Motif, colors: [UInt32], variant: Int, width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = CGFloat(width), h = CGFloat(height), u = min(w, h)
        func color(_ hex: UInt32, _ a: CGFloat = 1, shade: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [min(1, CGFloat(hex >> 16 & 255) / 255 * shade), min(1, CGFloat(hex >> 8 & 255) / 255 * shade), min(1, CGFloat(hex & 255) / 255 * shade), a])!
        }
        let dark = colors[0], mid = colors[1], light = colors[2]
        var state = UInt64(variant + 1) &* 0x9E3779B97F4A7C15
        func rnd() -> CGFloat {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return CGFloat(state >> 11) / CGFloat(UInt64(1) << 53)
        }
        for _ in 0..<4 { _ = rnd() }
        let sky = CGGradient(colorsSpace: space, colors: [color(light), color(mid), color(dark)] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: w * 0.25, y: h), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        func glow(_ p: CGPoint, _ r: CGFloat, _ hex: UInt32, _ a: CGFloat) {
            let g = CGGradient(colorsSpace: space, colors: [color(hex, a), color(hex, 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
        }
        func disc(_ p: CGPoint, _ r: CGFloat, _ c: CGColor) {
            ctx.setFillColor(c); ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        func poly(_ pts: [CGPoint], _ c: CGColor) {
            ctx.setFillColor(c); ctx.addLines(between: pts); ctx.closePath(); ctx.fillPath()
        }
        let sun = CGPoint(x: w * (0.25 + 0.5 * rnd()), y: h * (0.62 + 0.16 * rnd()))
        func drawSun() { glow(sun, u * 0.85, light, 0.75); disc(sun, u * 0.12, color(light, 1, shade: 1.25)) }
        func ridge(base: CGFloat, amp: CGFloat, freq: CGFloat, c: CGColor) {
            let phase = rnd() * 9
            var pts = [CGPoint(x: 0, y: 0)]
            for i in 0...96 {
                let x = CGFloat(i) / 96
                pts.append(CGPoint(x: x * w, y: h * (base + amp * (sin(x * freq + phase) * 0.7 + sin(x * freq * 2.3 + phase * 1.7) * 0.3))))
            }
            pts.append(CGPoint(x: w, y: 0)); poly(pts, c)
        }
        switch motif {
        case .mountains:
            drawSun()
            for layer in 0..<3 {
                let k = CGFloat(layer), base = 0.38 - k * 0.12
                var pts = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: h * base)]
                var x: CGFloat = 0
                while x < 1 {
                    let step = 0.12 + 0.16 * rnd()
                    pts.append(CGPoint(x: (x + step / 2) * w, y: h * (base + 0.14 + 0.24 * rnd())))
                    x += step
                    pts.append(CGPoint(x: x * w, y: h * (base - 0.03 + 0.06 * rnd())))
                }
                pts.append(CGPoint(x: x * w, y: 0)); poly(pts, color(dark, 1, shade: 1.25 - k * 0.38))
            }
        case .skyline:
            drawSun()
            for layer in 0..<2 {
                var x: CGFloat = -0.02 * w
                while x < w {
                    let bw = u * (0.1 + 0.12 * rnd()), bh = h * (0.2 + (layer == 0 ? 0.5 : 0.32) * rnd())
                    ctx.setFillColor(color(dark, 1, shade: layer == 0 ? 1.15 : 0.55)); ctx.fill(CGRect(x: x, y: 0, width: bw, height: bh))
                    if layer == 1 {
                        var wy = u * 0.04
                        while wy < bh - u * 0.04 {
                            var wx = x + u * 0.022
                            while wx < x + bw - u * 0.03 {
                                if rnd() > 0.45 { ctx.setFillColor(color(light, 0.9, shade: 1.2)); ctx.fill(CGRect(x: wx, y: wy, width: u * 0.02, height: u * 0.028)) }
                                wx += u * 0.042
                            }
                            wy += u * 0.058
                        }
                    }
                    x += bw + u * 0.015
                }
            }
        case .waves:
            drawSun()
            for layer in 0..<5 {
                let k = CGFloat(layer)
                ridge(base: 0.48 - k * 0.11, amp: 0.035, freq: 7 + k, c: color(layer % 2 == 0 ? mid : dark, 1, shade: 1.05 - k * 0.14))
            }
        case .dunes:
            drawSun()
            for layer in 0..<4 {
                let k = CGFloat(layer)
                ridge(base: 0.45 - k * 0.12, amp: 0.1, freq: 3.2 + k * 0.6, c: color(mid, 1, shade: 0.95 - k * 0.22))
            }
        case .forest:
            drawSun()
            for layer in 0..<3 {
                let k = CGFloat(layer), base = h * (0.32 - k * 0.12)
                let c = color(dark, 1, shade: 1.3 - k * 0.42)
                ctx.setFillColor(c); ctx.fill(CGRect(x: 0, y: 0, width: w, height: base))
                var x: CGFloat = 0
                while x < w + u * 0.1 {
                    let th = u * (0.22 + 0.22 * rnd()) * (1 + k * 0.15), tw = th * 0.45
                    for tier in 0..<3 {
                        let t = CGFloat(tier), y = base + th * t * 0.22
                        poly([CGPoint(x: x - tw * (0.6 - t * 0.14), y: y), CGPoint(x: x, y: y + th * (0.62 - t * 0.04)), CGPoint(x: x + tw * (0.6 - t * 0.14), y: y)], c)
                    }
                    x += u * (0.08 + 0.09 * rnd())
                }
            }
        case .bokeh:
            glow(sun, u, light, 0.45)
            for _ in 0..<46 {
                let p = CGPoint(x: rnd() * w, y: rnd() * h), r = u * (0.025 + 0.12 * rnd() * rnd())
                glow(p, r * 2.2, light, 0.28); disc(p, r, color(rnd() > 0.5 ? light : mid, 0.2 + 0.4 * rnd(), shade: 1.3))
            }
        case .burst:
            let c = CGPoint(x: w / 2, y: h * 0.46), n = 28, turn = rnd()
            for i in stride(from: 0, to: n, by: 2) {
                let a0 = (CGFloat(i) + turn) / CGFloat(n) * 2 * .pi, a1 = a0 + 2 * .pi / CGFloat(n), r = w + h
                poly([c, CGPoint(x: c.x + cos(a0) * r, y: c.y + sin(a0) * r), CGPoint(x: c.x + cos(a1) * r, y: c.y + sin(a1) * r)], color(light, 0.2))
            }
            glow(c, u * 0.8, light, 0.8)
            for _ in 0..<70 {
                ctx.saveGState()
                ctx.translateBy(x: rnd() * w, y: rnd() * h); ctx.rotate(by: rnd() * 6)
                ctx.setFillColor(color([dark, mid, light][Int(rnd() * 2.99)], 0.9, shade: 1.2))
                ctx.fill(CGRect(x: 0, y: 0, width: u * 0.035, height: u * 0.014))
                ctx.restoreGState()
            }
        case .synthwave:
            let horizon = h * 0.38, s = CGPoint(x: w / 2, y: horizon + u * 0.2)
            glow(s, u * 0.9, light, 0.75); disc(s, u * 0.27, color(light, 1, shade: 1.2))
            for i in 0..<6 {
                ctx.setFillColor(color(mid)); ctx.fill(CGRect(x: 0, y: horizon + u * (0.02 + CGFloat(i) * 0.045), width: w, height: u * (0.022 - CGFloat(i) * 0.003)))
            }
            ctx.setFillColor(color(dark, 1, shade: 0.6)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: horizon))
            ctx.setStrokeColor(color(light, 0.75, shade: 1.3)); ctx.setLineWidth(max(1, u * 0.004))
            for i in -14...14 {
                ctx.move(to: CGPoint(x: w / 2 + CGFloat(i) * u * 0.035, y: horizon)); ctx.addLine(to: CGPoint(x: w / 2 + CGFloat(i) * u * 0.32, y: 0))
            }
            for i in 0..<9 {
                let y = horizon * pow(CGFloat(i) / 9, 1.8)
                ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y))
            }
            ctx.strokePath()
        case .orbs:
            for i in 0..<6 {
                let r = u * (0.12 + 0.2 * rnd()), p = CGPoint(x: rnd() * w, y: rnd() * h)
                glow(p, r * 2.4, i % 2 == 0 ? light : mid, 0.5)
                ctx.saveGState()
                ctx.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)); ctx.clip()
                let g = CGGradient(colorsSpace: space, colors: [color(light, 1, shade: 1.3), color(mid), color(dark)] as CFArray, locations: [0, 0.55, 1])!
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: p.x - r * 0.35, y: p.y + r * 0.4), startRadius: 0, endCenter: p, endRadius: r * 1.25, options: [.drawsAfterEndLocation])
                ctx.restoreGState()
            }
        case .house:
            drawSun()
            ridge(base: 0.3, amp: 0.035, freq: 3, c: color(dark, 1, shade: 1.15))
            let cx = w * (0.38 + 0.24 * rnd()), hw = u * 0.62, y0 = h * 0.17, wall = u * 0.33
            ctx.setFillColor(color(light, 1, shade: 1.1)); ctx.fill(CGRect(x: cx - hw / 2, y: y0, width: hw, height: wall))
            poly([CGPoint(x: cx - hw * 0.6, y: y0 + wall), CGPoint(x: cx, y: y0 + wall + u * 0.25), CGPoint(x: cx + hw * 0.6, y: y0 + wall)], color(dark, 1, shade: 0.6))
            ctx.setFillColor(color(dark, 1, shade: 0.75)); ctx.fill(CGRect(x: cx - u * 0.055, y: y0, width: u * 0.11, height: u * 0.2))
            for dx in [-0.21, 0.21] as [CGFloat] {
                let r = CGRect(x: cx + u * dx - u * 0.065, y: y0 + u * 0.13, width: u * 0.13, height: u * 0.12)
                glow(CGPoint(x: r.midX, y: r.midY), u * 0.22, mid, 0.55)
                ctx.setFillColor(color(mid, 1, shade: 1.25)); ctx.fill(r)
            }
            ctx.setFillColor(color(dark, 1, shade: 0.7)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: y0))
        }
        return ctx.makeImage()!
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
    }
}
