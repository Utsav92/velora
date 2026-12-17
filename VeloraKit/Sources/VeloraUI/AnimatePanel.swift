import AVFoundation
import SwiftUI
import VeloraCore

extension EditorModel {
    var animationTarget: Clip? {
        if let c = selectedClip, c.kind != .audio, c.kind != .adjustment { return c }
        return effectTarget
    }
    func applyAnimation(_ preset: AnimationPreset) {
        guard let c = animationTarget else { errorMessage = "Add a video, photo or text first, then pick an animation."; return }
        selection = [c.id]; selectedTransition = nil
        updateClip(c.id, preset.rawValue) { clip in
            for (key, track) in preset.tracks(for: clip) { clip.animations[key] = track }
        }
        // Play it straight away: many animations start invisible, so a still first frame looks broken.
        seek(to: c.start)
        guard Prefs.bool(Prefs.autoplayAnimations, true) else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if let self, !self.isPlaying { self.togglePlay() }
        }
    }
    func clearAnimations() {
        guard let c = animationTarget else { return }
        updateClip(c.id, "Remove Animation") { clip in
            for key in AnimationPreset.keys { clip.animations[key] = nil }
            clip.tiltX = nil; clip.tiltY = nil
        }
    }
}

private extension AnimationPreset {
    var icon: String {
        switch self {
        case .bounceIn: "arrow.up.and.down.circle"
        case .pop: "burst"
        case .slideLeft: "arrow.right.to.line"
        case .slideRight: "arrow.left.to.line"
        case .drop: "arrow.down.to.line"
        case .spinIn: "arrow.clockwise"
        case .flipIn: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .fadeIn: "circle.lefthalf.filled"
        case .fadeOut: "circle.righthalf.filled"
        case .zoomOut: "minus.magnifyingglass"
        case .float: "cloud"
        case .wiggle: "scribble"
        case .pendulum: "metronome"
        case .orbit: "circle.dashed"
        case .kenBurns: "plus.magnifyingglass"
        case .tilt3D: "rotate.3d"
        }
    }
}

struct AnimatePanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        let c = model.animationTarget
        if let c {
            Text("Animating **\(c.name)**. Animations combine; each one becomes keyframes you can edit below.").font(.caption).foregroundStyle(Palette.text2)
        } else {
            Text("Add a video, photo or text to the timeline first.").font(.caption).foregroundStyle(Palette.text2)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 140), spacing: 10)], spacing: 10) {
            ForEach(AnimationPreset.allCases, id: \.self) { p in
                Button { model.applyAnimation(p) } label: {
                    VStack(spacing: 8) {
                        Image(systemName: p.icon).font(.system(size: 24, weight: .light)).frame(height: 30).foregroundStyle(Palette.accent2)
                        Text(p.rawValue).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Palette.text)
                    }
                    .frame(maxWidth: .infinity, minHeight: 76).padding(.horizontal, 4)
                    .background(Palette.elevated, in: .rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08)))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(c == nil).accessibilityLabel(p.rawValue)
            }
        }
        if let c {
            SectionCard(title: "3D rotate") {
                tilt(c, "Tilt up / down", key: "tiltX", base: \.tiltX)
                tilt(c, "Turn left / right", key: "tiltY", base: \.tiltY)
            }
            SectionCard(title: "Graph editor") { GraphEditor(model: model, clip: c) }
            Chip(title: "Remove all animation") { model.clearAnimations() }
        }
    }
    private func tilt(_ c: Clip, _ title: String, key: String, base: WritableKeyPath<Clip, Double?> & Sendable) -> some View {
        let value = c.value(key, at: model.playhead, default: c[keyPath: base] ?? 0)
        return ParameterSlider(title: title, value: Binding(get: { value }, set: { v in
            model.selection = [c.id]
            model.setProperty(c, key: key, value: v) { $0[keyPath: base] = $1 == 0 ? nil : $1 }
        }), range: -75...75, onEnd: { model.endInteraction() }) {
            KeyframeButton(model: model, clip: c, key: key, value: value)
        }
    }
}

/// Animation curve for one property. Drag a key to change when it happens and its value.
struct GraphEditor: View {
    let model: EditorModel
    let clip: Clip
    @State private var property = "scale"
    @State private var selected: Int?
    @State private var drag: (index: Int, lo: Double, hi: Double)?

    private static let names = ["x": "Position X", "y": "Position Y", "scale": "Scale", "rotation": "Rotation", "opacity": "Opacity", "tiltX": "Tilt up / down", "tiltY": "Turn left / right"]

    var body: some View {
        let keys = AnimationPreset.keys.filter { clip.animations[$0] != nil }
        if keys.isEmpty {
            Text("Pick an animation above, or tap a diamond to add your first keyframe. Its curve shows up here.").font(.caption2).foregroundStyle(Palette.text2)
        } else {
            let key = keys.contains(property) ? property : keys[0]
            let track = clip.animations[key] ?? KeyframeTrack()
            Picker("Property", selection: Binding(get: { key }, set: { property = $0; selected = nil })) {
                ForEach(keys, id: \.self) { Text(Self.names[$0] ?? $0).tag($0) }
            }
            .font(.caption)
            GeometryReader { geo in
                let bounds = drag.map { ($0.lo, $0.hi) } ?? range(track)
                Canvas { ctx, size in
                    for i in 1..<4 {
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: size.height * Double(i) / 4)); line.addLine(to: CGPoint(x: size.width, y: size.height * Double(i) / 4))
                        ctx.stroke(line, with: .color(Palette.divider.opacity(0.6)), lineWidth: 0.5)
                    }
                    var path = Path()
                    for i in 0...200 {
                        let t = duration * Double(i) / 200
                        let p = point(t, track.value(at: t) ?? 0, size, bounds)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    ctx.stroke(path, with: .color(Palette.accent2), lineWidth: 2)
                    let head = (model.playhead - clip.start).seconds
                    if head >= 0, head <= duration {
                        var line = Path()
                        let x = point(head, 0, size, bounds).x
                        line.move(to: CGPoint(x: x, y: 0)); line.addLine(to: CGPoint(x: x, y: size.height))
                        ctx.stroke(line, with: .color(Palette.playhead), lineWidth: 1)
                    }
                    for (i, k) in track.keys.enumerated() {
                        let p = point(k.time, k.value, size, bounds), r: Double = i == selected ? 7 : 5
                        let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                        ctx.fill(dot, with: .color(i == selected ? .white : Palette.accent))
                        ctx.stroke(dot, with: .color(Palette.accent), lineWidth: 2)
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let size = geo.size
                        if drag == nil {
                            let b = range(track)
                            let hits = track.keys.enumerated().map { i, k in
                                let p = point(k.time, k.value, size, b)
                                return (i, hypot(p.x - v.startLocation.x, p.y - v.startLocation.y))
                            }
                            guard let best = hits.min(by: { $0.1 < $1.1 }), best.1 < 28 else { selected = nil; return }
                            selected = best.0; drag = (best.0, b.0, b.1)
                        }
                        guard let d = drag, hypot(v.translation.width, v.translation.height) > 3, track.keys.indices.contains(d.index) else { return }
                        var all = track.keys
                        let before = d.index > 0 ? all[d.index - 1].time + 0.02 : 0
                        let after = d.index + 1 < all.count ? all[d.index + 1].time - 0.02 : duration
                        let t = (v.location.x - inset) / max(size.width - inset * 2, 1) * duration
                        all[d.index].time = min(max(t, before), max(before, after))
                        var value = d.lo + (1 - (v.location.y - inset) / max(size.height - inset * 2, 1)) * (d.hi - d.lo)
                        if key == "opacity" { value = min(max(value, 0), 1) }
                        if key == "scale" { value = max(value, 0.01) }
                        all[d.index].value = value
                        let next = KeyframeTrack(all)
                        model.updateClip(clip.id, "Move Keyframe", coalescing: "graph-\(clip.id)-\(key)") { $0.animations[key] = next }
                    }
                    .onEnded { _ in drag = nil; model.endInteraction() })
            }
            .frame(height: 170)
            .background(Palette.background, in: .rect(cornerRadius: 12))
            .accessibilityElement()
            .accessibilityLabel("Animation curve")
            if let i = selected, track.keys.indices.contains(i) {
                let k = track.keys[i]
                Text(String(format: "Keyframe at %.2f s, value %.2f", k.time, k.value)).font(.caption2.monospacedDigit()).foregroundStyle(Palette.text2)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                    easing("Linear", .linear, key, k)
                    easing("Ease in", .easeIn, key, k)
                    easing("Ease out", .easeOut, key, k)
                    easing("Ease in-out", .easeInOut, key, k)
                    easing("Hold", .hold, key, k)
                    Chip(title: "Delete keyframe") {
                        var all = track.keys; all.remove(at: i); selected = nil
                        let next = all.isEmpty ? nil : KeyframeTrack(all)
                        model.updateClip(clip.id, "Delete Keyframe") { $0.animations[key] = next }
                    }
                }
            } else {
                Text("Drag a point to move it. Tap a point to change its easing.").font(.caption2).foregroundStyle(Palette.text2)
            }
        }
    }
    private var duration: Double { max(clip.duration.seconds, 0.001) }
    private var inset: Double { 14 }
    private func range(_ track: KeyframeTrack) -> (Double, Double) {
        let v = track.keys.map(\.value), lo = v.min() ?? 0, hi = v.max() ?? 1
        let pad = max((hi - lo) * 0.2, 0.05)
        return (lo - pad, hi + pad)
    }
    private func point(_ t: Double, _ v: Double, _ size: CGSize, _ b: (Double, Double)) -> CGPoint {
        CGPoint(x: inset + (size.width - inset * 2) * t / duration, y: inset + (size.height - inset * 2) * (1 - (v - b.0) / (b.1 - b.0)))
    }
    private func easing(_ title: String, _ i: Interpolation, _ key: String, _ k: Keyframe) -> some View {
        Chip(title: title, selected: k.interpolation == i) {
            model.updateClip(clip.id, "Easing") { $0.animations[key]?.set(Keyframe(k.time, k.value, i)) }
        }
    }
}

/// The route the selected clip's centre travels, drawn over the preview.
struct MotionPathOverlay: View {
    let model: EditorModel
    let canvas: CGRect
    var body: some View {
        if let c = model.selectedClip, c.animations["x"] != nil || c.animations["y"] != nil, c.range.containsTime(model.playhead), !model.isPlaying {
            Canvas { ctx, _ in
                func at(_ time: CMTime) -> CGPoint {
                    let t = c.transform(at: time)
                    return CGPoint(x: canvas.midX + t.x * canvas.width, y: canvas.midY + t.y * canvas.height)
                }
                var path = Path()
                for i in 0...120 {
                    let p = at(c.start + .s(c.duration.seconds * Double(i) / 120))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.stroke(path, with: .color(Palette.accent2.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                let p = at(model.playhead)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(Palette.accent))
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(.white), lineWidth: 1.5)
            }
            .allowsHitTesting(false)
        }
    }
}
