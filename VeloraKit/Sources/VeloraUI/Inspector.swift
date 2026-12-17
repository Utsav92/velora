import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

struct InspectorPanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let id = model.selectedTransition, let tr = model.project.tracks.flatMap(\.transitions).first(where: { $0.id == id }) {
                    TransitionInspector(model: model, tr: tr)
                } else if let clip = model.selectedClip {
                    ClipInspector(model: model, clip: clip).id(clip.id)
                } else {
                    EmptyStateView(icon: "cursorarrow.click", title: model.selection.count > 1 ? "\(model.selection.count) clips selected" : "Nothing selected",
                                   message: "Select a clip or transition on the timeline to edit its properties.")
                }
            }
            .padding(12)
        }
        .background(Palette.panel)
    }
}

struct TransitionInspector: View {
    let model: EditorModel
    let tr: Transition
    var body: some View {
        let maxD = max(0.1, model.project.maxTransitionDuration(leftID: tr.leftID, rightID: tr.rightID).seconds)
        SectionCard(title: "Transition") {
            Picker("Type", selection: Binding(get: { tr.kind }, set: { v in model.updateTransition(tr.id) { $0.kind = v } })) {
                ForEach(TransitionKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.font(.caption)
            ParameterSlider("Duration (s)", value: bind(\.durationSeconds), range: min(0.1, maxD)...maxD, reset: min(1, maxD), onEnd: model.endInteraction)
            ParameterSlider("Intensity", value: bind(\.intensity), range: 0...1, reset: 0.5, onEnd: model.endInteraction)
            ParameterSlider("Direction", value: bind(\.direction), range: 0...1, onEnd: model.endInteraction)
            Picker("Easing", selection: Binding(get: { tr.easing }, set: { v in model.updateTransition(tr.id) { $0.easing = v } })) {
                Text("Linear").tag(Interpolation.linear); Text("Ease in").tag(Interpolation.easeIn)
                Text("Ease out").tag(Interpolation.easeOut); Text("Ease in-out").tag(Interpolation.easeInOut)
            }.font(.caption)
            Toggle("Reverse direction", isOn: Binding(get: { tr.reverse }, set: { v in model.updateTransition(tr.id) { $0.reverse = v } })).font(.caption)
            Toggle("Audio crossfade", isOn: Binding(get: { tr.audioCrossfade }, set: { v in model.updateTransition(tr.id) { $0.audioCrossfade = v } })).font(.caption)
            if tr.kind == .dipColor { RGBAPicker(title: "Color", value: Binding(get: { tr.color }, set: { v in model.updateTransition(tr.id, coalescing: "trc") { $0.color = v } })) }
            HStack {
                Button("Preview") {
                    guard let l = model.project.clip(tr.leftID) else { return }
                    model.seek(to: l.end - tr.duration)
                    if !model.isPlaying { model.togglePlay() }
                }.buttonStyle(.glass)
                Button("Remove", role: .destructive) { model.deleteSelection() }.buttonStyle(.glass)
            }
        }
    }
    func bind(_ kp: WritableKeyPath<Transition, Double>) -> Binding<Double> {
        Binding(get: { tr[keyPath: kp] }, set: { v in model.updateTransition(tr.id, coalescing: "tr\(kp.hashValue)") { $0[keyPath: kp] = v } })
    }
}

extension Transition {
    var durationSeconds: Double {
        get { duration.seconds }
        set { duration = .s(newValue) }
    }
}

struct ClipInspector: View {
    let model: EditorModel
    let clip: Clip
    enum Page: String, CaseIterable { case video = "Video", text = "Text", color = "Color", effects = "Effects", mask = "Mask", speed = "Speed", audio = "Audio", keys = "Keys" }
    @State private var page: Page?

    var pages: [Page] {
        switch clip.kind {
        case .video: [.video, .color, .effects, .mask, .speed, .audio, .keys]
        case .image: [.video, .color, .effects, .mask, .keys]
        case .solid: [.video, .color, .effects, .mask, .keys]
        case .adjustment: [.color, .effects, .keys]
        case .text: [.text, .video, .keys]
        case .audio: [.audio, .speed, .keys]
        }
    }

    var body: some View {
        let current = page.flatMap { pages.contains($0) ? $0 : nil } ?? pages[0]
        Text(clip.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(pages, id: \.self) { p in Chip(title: p.rawValue, selected: p == current) { page = p } }
        }
        switch current {
        case .video: TransformSection(model: model, clip: clip)
        case .text: TextSection(model: model, clip: clip)
        case .color: ColorSection(model: model, clip: clip)
        case .effects: EffectStack(model: model, clip: clip)
        case .mask: MaskSection(model: model, clip: clip)
        case .speed: SpeedSection(model: model, clip: clip)
        case .audio: AudioSection(model: model, clip: clip)
        case .keys: KeyframeSection(model: model, clip: clip)
        }
    }
}

struct AnimatableSlider: View {
    let model: EditorModel
    let clip: Clip
    let title: String, key: String
    let range: ClosedRange<Double>
    var reset = 0.0
    let get: (Clip) -> Double
    let set: (inout Clip, Double) -> Void
    var body: some View {
        let value = clip.value(key, at: min(max(model.playhead, clip.start), clip.end), default: get(clip))
        ParameterSlider(title: title, value: Binding(get: { value }, set: { model.setProperty(clip, key: key, value: $0, base: set) }),
                        range: range, reset: reset, onEnd: model.endInteraction) {
            KeyframeButton(model: model, clip: clip, key: key, value: value)
        }
    }
}

struct TransformSection: View {
    let model: EditorModel
    let clip: Clip
    var body: some View {
        SectionCard(title: "Transform") {
            row("Position X", "x", -1...1, 0, \.x)
            row("Position Y", "y", -1...1, 0, \.y)
            row("Scale", "scale", 0.05...4, 1, \.scale)
            row("Rotation", "rotation", -180...180, 0, \.rotation)
            row("Opacity", "opacity", 0...1, 1, \.opacity)
            row("Anchor X", "anchorX", 0...1, 0.5, \.anchorX)
            row("Anchor Y", "anchorY", 0...1, 0.5, \.anchorY)
            HStack {
                Chip(title: "Fit", selected: !clip.transform.fill) { set { $0.fill = false } }
                Chip(title: "Fill", selected: clip.transform.fill) { set { $0.fill = true } }
                Chip(title: "Flip H", selected: clip.transform.flipH) { set { $0.flipH.toggle() } }
                Chip(title: "Flip V", selected: clip.transform.flipV) { set { $0.flipV.toggle() } }
            }
        }
        SectionCard(title: "Crop") {
            row("Left", "cropLeft", 0...0.9, 0, \.cropLeft)
            row("Right", "cropRight", 0...0.9, 0, \.cropRight)
            row("Top", "cropTop", 0...0.9, 0, \.cropTop)
            row("Bottom", "cropBottom", 0...0.9, 0, \.cropBottom)
        }
        SectionCard(title: "Compositing") {
            Picker("Blend mode", selection: Binding(get: { clip.blend }, set: { v in model.updateClip(clip.id, "Blend Mode") { $0.blend = v } })) {
                ForEach(BlendMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.font(.caption)
            if clip.kind == .solid {
                RGBAPicker(title: "Color", value: Binding(get: { clip.solidColor }, set: { v in model.updateClip(clip.id, "Color", coalescing: "solid") { $0.solidColor = v } }))
            }
        }
        if clip.kind == .video || clip.kind == .image { BackgroundSection(model: model, clip: clip) }
    }
    func row(_ title: String, _ key: String, _ range: ClosedRange<Double>, _ reset: Double, _ kp: WritableKeyPath<Transform2D, Double>) -> some View {
        AnimatableSlider(model: model, clip: clip, title: title, key: key, range: range, reset: reset, get: { $0.transform[keyPath: kp] }, set: { $0.transform[keyPath: kp] = $1 })
    }
    func set(_ change: @escaping (inout Transform2D) -> Void) { model.updateClip(clip.id, "Transform") { change(&$0.transform) } }
}

struct BackgroundSection: View {
    let model: EditorModel
    let clip: Clip
    @State private var picking = false
    var body: some View {
        let b = clip.background
        SectionCard(title: "Person background") {
            Picker("Background", selection: Binding(get: { b.mode }, set: { v in
                if v == .image && b.imagePath == nil { picking = true } else { model.updateClip(clip.id, "Background") { $0.background.mode = v } }
            })) { ForEach(BackgroundMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.font(.caption)
            if b.mode != .off {
                Picker("Quality", selection: Binding(get: { b.quality }, set: { v in model.updateClip(clip.id, "Mask Quality") { $0.background.quality = v } })) {
                    ForEach(SegmentationQuality.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.font(.caption)
                slider("Feather", \.feather, 0...1, 0.15)
                slider("Expansion", \.expansion, -1...1, 0)
                slider("Subject shadow", \.shadow, 0...1, 0)
                if b.mode == .blur { slider("Blur", \.blur, 0...1, 0.5) }
                if b.mode == .color { RGBAPicker(title: "Color", value: Binding(get: { b.color }, set: { v in model.updateClip(clip.id, "Background Color", coalescing: "bgc") { $0.background.color = v } })) }
                if b.mode == .image { Chip(title: "Choose image…") { picking = true } }
                Toggle("Invert mask", isOn: Binding(get: { b.invert }, set: { v in model.updateClip(clip.id, "Invert Mask") { $0.background.invert = v } })).font(.caption)
                Text("Uses Apple's person segmentation. It finds people, not arbitrary objects.").font(.caption2).foregroundStyle(Palette.text2)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { r in
            guard case let .success(u) = r else { return }
            model.run("Importing…") {
                let item = try await model.repository.importMedia(u, into: model.url)
                model.mutate("Background Image") { p in
                    p.media.append(item)
                    guard let l = p.location(of: clip.id) else { return }
                    p.tracks[l.track].clips[l.clip].background.imagePath = item.path
                    p.tracks[l.track].clips[l.clip].background.mode = .image
                }
            }
        }
    }
    func slider(_ title: String, _ kp: WritableKeyPath<BackgroundRemoval, Double>, _ range: ClosedRange<Double>, _ reset: Double) -> some View {
        ParameterSlider(title, value: Binding(get: { clip.background[keyPath: kp] }, set: { v in model.updateClip(clip.id, title, coalescing: "bg\(title)") { $0.background[keyPath: kp] = v } }), range: range, reset: reset, onEnd: model.endInteraction)
    }
}

// MARK: Color

struct ColorWheel: View {
    let title: String
    let wheel: Wheel
    var change: (Wheel) -> Void
    var end: () -> Void
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let r = geo.size.width / 2
                // Invert the hue-angle mapping to place the puck.
                let u = wheel.r - (wheel.g + wheel.b) / 2, v = (wheel.g - wheel.b) * 0.866
                ZStack {
                    Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center, angle: .degrees(0)))
                        .scaleEffect(x: 1, y: -1).opacity(0.75)
                    Circle().fill(RadialGradient(colors: [Palette.panel, Palette.panel.opacity(0.15)], center: .center, startRadius: 0, endRadius: r))
                    Circle().stroke(.white, lineWidth: 2).frame(width: 12, height: 12).offset(x: u / 1.5 * r, y: -v / 1.5 * r)
                }
                .contentShape(.circle)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        var x = (g.location.x - r) / r, y = -(g.location.y - r) / r
                        let len = hypot(x, y)
                        if len > 1 { x /= len; y /= len }
                        let a = atan2(y, x), m = min(1, len)
                        var w = wheel
                        let third = 2 * Double.pi / 3; w.r = m * cos(a); w.g = m * cos(a - third); w.b = m * cos(a + third)
                        change(w)
                    }
                    .onEnded { _ in end() })
            }
            .aspectRatio(1, contentMode: .fit)
            HStack {
                Text(title).font(.caption2).foregroundStyle(Palette.text2)
                Button { change(Wheel()); end() } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 9)) }
                    .buttonStyle(.plain).foregroundStyle(Palette.text2).accessibilityLabel("Reset \(title)")
            }
            Slider(value: Binding(get: { wheel.master }, set: { var w = wheel; w.master = $0; change(w) }), in: -1...1) { if !$0 { end() } }
                .controlSize(.mini).accessibilityLabel("\(title) level")
        }
    }
}

struct ColorCurveEditor: View {
    let points: [CurvePoint]
    let tint: Color
    let flat: Bool
    var change: ([CurvePoint]) -> Void
    var end: () -> Void
    @State private var dragging: Int?
    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            Canvas { ctx, size in
                for i in 1..<4 {
                    ctx.fill(Path(CGRect(x: size.width * Double(i) / 4, y: 0, width: 1, height: size.height)), with: .color(Palette.divider.opacity(0.6)))
                    ctx.fill(Path(CGRect(x: 0, y: size.height * Double(i) / 4, width: size.width, height: 1)), with: .color(Palette.divider.opacity(0.6)))
                }
                let samples = ColorGrade.sample(points, count: 96, neutral: flat ? { _ in 0.5 } : { $0 })
                var path = Path()
                for (i, y) in samples.enumerated() {
                    let p = CGPoint(x: size.width * Double(i) / 95, y: size.height * (1 - Double(y)))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.stroke(path, with: .color(tint), lineWidth: 1.5)
                for p in points {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x * size.width - 5, y: (1 - p.y) * size.height - 5, width: 10, height: 10)), with: .color(tint))
                }
            }
            .background(Palette.background, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let p = CurvePoint(min(1, max(0, g.location.x / s.width)), min(1, max(0, 1 - g.location.y / s.height)))
                    var pts = points
                    if let i = dragging, pts.indices.contains(i) { pts[i] = p }
                    else if let i = pts.firstIndex(where: { hypot(($0.x - p.x) * s.width, ($0.y - p.y) * s.height) < 16 }) { dragging = i; pts[i] = p }
                    else { pts.append(p); dragging = pts.count - 1 }
                    change(pts)
                }
                .onEnded { _ in dragging = nil; end() })
        }
        .frame(height: 150)
        .accessibilityLabel("Curve editor")
    }
}

struct ColorSection: View {
    let model: EditorModel
    let clip: Clip
    enum Curve: String, CaseIterable { case master = "RGB", red = "Red", green = "Green", blue = "Blue", hueHue = "Hue→Hue", hueSat = "Hue→Sat", lumaSat = "Luma→Sat"
        var path: WritableKeyPath<ColorGrade, [CurvePoint]> {
            switch self {
            case .master: \.master
            case .red: \.red
            case .green: \.green
            case .blue: \.blue
            case .hueHue: \.hueVsHue
            case .hueSat: \.hueVsSat
            case .lumaSat: \.lumaVsSat
            }
        }
    }
    @State private var curve = Curve.master
    @State private var importingLUT = false
    @State private var scopes: ScopeImages?
    @AppStorage("velora.gradeClipboard") private var clipboard = Data()
    @AppStorage("velora.gradePresets") private var presetData = Data()
    @State private var presetName = ""

    var body: some View {
        let g = clip.grade
        SectionCard(title: "Basic") {
            slider("Exposure", \.exposure, -3...3)
            slider("Contrast", \.contrast)
            slider("Temperature", \.temperature)
            slider("Tint", \.tint)
            slider("Saturation", \.saturation)
            slider("Vibrance", \.vibrance)
            slider("Blacks", \.blacks)
            slider("Whites", \.whites)
            slider("Highlights", \.highlights)
            slider("Shadows", \.shadows)
        }
        SectionCard(title: "Color wheels") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                wheel("Lift", \.lift); wheel("Gamma", \.gamma); wheel("Gain", \.gain); wheel("Offset", \.offset)
            }
        }
        SectionCard(title: "Curves") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(Curve.allCases, id: \.self) { c in Chip(title: c.rawValue, selected: c == curve) { curve = c } }
            }
            ColorCurveEditor(points: g[keyPath: curve.path], tint: curve == .red ? .red : curve == .green ? .green : curve == .blue ? .blue : Palette.text,
                             flat: [.hueHue, .hueSat, .lumaSat].contains(curve),
                             change: { pts in let kp = curve.path; update("Curve", "curve\(curve.rawValue)") { $0[keyPath: kp] = pts } }, end: model.endInteraction)
            Chip(title: "Reset curve") { let kp = curve.path; update("Reset Curve", nil) { $0[keyPath: kp] = [] } }
        }
        SectionCard(title: "LUT") {
            if let p = g.lutPath {
                Text(URL(filePath: p).lastPathComponent).font(.caption).foregroundStyle(Palette.text)
                slider("LUT intensity", \.lutIntensity, 0...1, 1)
                Chip(title: "Remove LUT") { update("Remove LUT", nil) { $0.lutPath = nil } }
            } else {
                Chip(title: "Import .cube…") { importingLUT = true }
            }
        }
        .fileImporter(isPresented: $importingLUT, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data]) { r in
            guard case let .success(u) = r else { return }
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: u, encoding: .utf8)
                _ = try CubeLUT(text: text)
                let dir = model.url.appending(path: "LUTs", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let path = "LUTs/\(u.lastPathComponent)"
                if !FileManager.default.fileExists(atPath: model.url.appending(path: path).path) { try FileManager.default.copyItem(at: u, to: model.url.appending(path: path)) }
                update("Apply LUT", nil) { $0.lutPath = path }
            } catch { model.errorMessage = error.localizedDescription }
        }
        SectionCard(title: "Scopes") {
            if let s = scopes {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    scope("Histogram", s.histogram); scope("Luma waveform", s.waveform); scope("RGB parade", s.parade); scope("Vectorscope", s.vectorscope)
                }
            }
            Chip(title: scopes == nil ? "Measure current frame" : "Refresh") {
                model.run("Measuring…") {
                    scopes = try await ScopeImages.measure(model.project, packageURL: model.url, at: min(model.playhead, model.project.duration - model.fps.frameDuration))
                }
            }
        }
        SectionCard(title: "Manage") {
            Chip(title: model.comparing ? "Showing original — tap for graded" : "Compare with original", selected: model.comparing) { model.comparing.toggle() }
            HStack {
                Chip(title: "Copy grade") { clipboard = (try? JSONEncoder().encode(g)) ?? Data() }
                Chip(title: "Paste grade") {
                    if let v = try? JSONDecoder().decode(ColorGrade.self, from: clipboard) { update("Paste Grade", nil) { $0 = v } }
                }
                Chip(title: "Reset") { update("Reset Color", nil) { $0 = ColorGrade() } }
            }
            let presets = (try? JSONDecoder().decode([String: ColorGrade].self, from: presetData)) ?? [:]
            ForEach(presets.keys.sorted(), id: \.self) { name in
                Chip(title: name) { let v = presets[name]!; update("Apply \(name)", nil) { $0 = v } }
            }
            HStack {
                TextField("Preset name", text: $presetName).textFieldStyle(.roundedBorder).font(.caption)
                Button("Save") {
                    var all = presets
                    var v = g; v.lutPath = nil
                    all[presetName] = v
                    presetData = (try? JSONEncoder().encode(all)) ?? presetData
                    presetName = ""
                }.disabled(presetName.isEmpty).font(.caption)
            }
        }
    }
    func update(_ name: String, _ key: String?, _ change: @escaping (inout ColorGrade) -> Void) {
        model.updateClip(clip.id, name, coalescing: key.map { "\($0)\(clip.id)" }) { change(&$0.grade) }
    }
    func slider(_ title: String, _ kp: WritableKeyPath<ColorGrade, Double>, _ range: ClosedRange<Double> = -1...1, _ reset: Double = 0) -> some View {
        ParameterSlider(title, value: Binding(get: { clip.grade[keyPath: kp] }, set: { v in update(title, title) { $0[keyPath: kp] = v } }), range: range, reset: reset, onEnd: model.endInteraction)
    }
    func wheel(_ title: String, _ kp: WritableKeyPath<ColorGrade, Wheel>) -> some View {
        ColorWheel(title: title, wheel: clip.grade[keyPath: kp], change: { w in update(title, title) { $0[keyPath: kp] = w } }, end: model.endInteraction)
    }
    func scope(_ title: String, _ image: CGImage) -> some View {
        VStack(spacing: 2) {
            Image(decorative: image, scale: 1).resizable().interpolation(.medium).aspectRatio(title == "Vectorscope" ? 1 : 1.6, contentMode: .fit).background(.black, in: .rect(cornerRadius: 6))
            Text(title).font(.caption2).foregroundStyle(Palette.text2)
        }
    }
}

// MARK: Effects, masks, speed, audio, text, keyframes

struct EffectStack: View {
    let model: EditorModel
    let clip: Clip
    var body: some View {
        if clip.effects.isEmpty {
            Text("No effects on this clip.").font(.caption).foregroundStyle(Palette.text2)
        }
        ForEach(Array(clip.effects.enumerated()), id: \.element.id) { i, fx in
            if let def = EffectLibrary.effect(fx.effect) {
                SectionCard(title: def.displayName) {
                    HStack {
                        Toggle("Enabled", isOn: Binding(get: { fx.enabled }, set: { v in edit("Toggle Effect") { $0[i].enabled = v } })).font(.caption)
                        Button { edit("Reorder Effects") { $0.swapAt(i, i - 1) } } label: { Image(systemName: "arrow.up") }.disabled(i == 0).accessibilityLabel("Move effect up")
                        Button { edit("Reorder Effects") { $0.swapAt(i, i + 1) } } label: { Image(systemName: "arrow.down") }.disabled(i == clip.effects.count - 1).accessibilityLabel("Move effect down")
                        Button(role: .destructive) { edit("Remove Effect") { $0.remove(at: i) } } label: { Image(systemName: "xmark") }.accessibilityLabel("Remove effect")
                    }
                    .buttonStyle(.borderless)
                    ForEach(def.parameters, id: \.key) { p in
                        let key = fx.animationKey(p.key)
                        AnimatableSlider(model: model, clip: clip, title: p.name, key: key, range: p.range, reset: p.defaultValue,
                                         get: { _ in fx.values[p.key] ?? p.defaultValue },
                                         set: { c, v in if let j = c.effects.firstIndex(where: { $0.id == fx.id }) { c.effects[j].values[p.key] = v } })
                    }
                }
            }
        }
        Text("Add effects from the Effects tab. They run top to bottom.").font(.caption2).foregroundStyle(Palette.text2)
    }
    func edit(_ name: String, _ change: @escaping (inout [EffectInstance]) -> Void) { model.updateClip(clip.id, name) { change(&$0.effects) } }
}

struct MaskSection: View {
    let model: EditorModel
    let clip: Clip
    var body: some View {
        ForEach(Array(clip.masks.enumerated()), id: \.element.id) { i, m in
            SectionCard(title: "\(m.shape.rawValue) \(i + 1)") {
                Picker("Combine", selection: Binding(get: { m.op }, set: { v in edit(nil) { $0[i].op = v } })) {
                    ForEach(MaskOp.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.font(.caption)
                if m.shape != .polygon {
                    slider(i, "Center X", \.x, -0.5...1.5, 0.5)
                    slider(i, "Center Y", \.y, -0.5...1.5, 0.5)
                    if m.shape != .linear {
                        slider(i, "Width", \.width, 0.02...2, 0.6)
                        slider(i, "Height", \.height, 0.02...2, 0.6)
                    }
                    slider(i, "Rotation", \.rotation, -180...180, 0)
                } else {
                    ForEach(Array(m.points.enumerated()), id: \.offset) { j, p in
                        ParameterSlider("Point \(j + 1) X", value: Binding(get: { p.x }, set: { v in edit("px\(i)\(j)") { $0[i].points[j].x = v } }), range: 0...1, reset: 0.5, onEnd: model.endInteraction)
                        ParameterSlider("Point \(j + 1) Y", value: Binding(get: { p.y }, set: { v in edit("py\(i)\(j)") { $0[i].points[j].y = v } }), range: 0...1, reset: 0.5, onEnd: model.endInteraction)
                    }
                    Chip(title: "Add point") { edit(nil) { if $0[i].points.count < 32 { $0[i].points.append(CurvePoint(0.5, 0.5)) } } }
                }
                slider(i, "Feather", \.feather, 0...0.5, 0.05)
                slider(i, "Expansion", \.expansion, -0.5...0.5, 0)
                Toggle("Invert", isOn: Binding(get: { m.invert }, set: { v in edit(nil) { $0[i].invert = v } })).font(.caption)
                Chip(title: "Remove mask") { edit(nil) { $0.remove(at: i) } }
            }
        }
        SectionCard(title: "Add mask") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(MaskShape.allCases, id: \.self) { s in Chip(title: s.rawValue) { edit(nil) { $0.append(Mask(s)) } } }
            }
        }
    }
    func edit(_ key: String?, _ change: @escaping (inout [Mask]) -> Void) {
        model.updateClip(clip.id, "Mask", coalescing: key) { change(&$0.masks) }
    }
    func slider(_ i: Int, _ title: String, _ kp: WritableKeyPath<Mask, Double>, _ range: ClosedRange<Double>, _ reset: Double) -> some View {
        ParameterSlider(title, value: Binding(get: { clip.masks.indices.contains(i) ? clip.masks[i][keyPath: kp] : reset }, set: { v in edit("mask\(i)\(title)") { $0[i][keyPath: kp] = v } }), range: range, reset: reset, onEnd: model.endInteraction)
    }
}

struct SpeedSection: View {
    let model: EditorModel
    let clip: Clip
    @State private var speed = 1.0
    var body: some View {
        let source = clip.sourceDuration.seconds
        SectionCard(title: "Constant speed") {
            ParameterSlider("Speed", value: $speed, range: 0.1...10, reset: 1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach([0.25, 0.5, 1, 2, 4], id: \.self) { v in Chip(title: String(format: "%g×", v), selected: speed == v) { speed = v } }
            }
            Chip(title: String(format: "Apply  ·  %.2f s", source / speed)) { model.setSpeed(clip, curve: .constant(speed), duration: source / speed) }
            Toggle("Preserve audio pitch", isOn: Binding(get: { clip.preservePitch }, set: { v in model.updateClip(clip.id, "Preserve Pitch") { $0.preservePitch = v } })).font(.caption)
            if clip.kind == .video || clip.kind == .audio {
                Toggle("Reverse (picture and audio)", isOn: Binding(get: { clip.reversed }, set: { v in model.updateClip(clip.id, "Reverse") { $0.reversed = v } })).font(.caption)
            }
        }
        .onAppear { speed = clip.speed.isConstant ? clip.speed.points[0].speed : 1 }
        SectionCard(title: "Speed ramps") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(SpeedCurve.Preset.allCases, id: \.self) { p in
                    Chip(title: p.rawValue) {
                        let r = SpeedCurve.preset(p, sourceSeconds: source)
                        model.setSpeed(clip, curve: r.curve, duration: r.duration)
                    }
                }
            }
            if !clip.speed.isConstant {
                Canvas { ctx, size in
                    var path = Path()
                    let d = clip.duration.seconds
                    for i in 0...120 {
                        let v = clip.speed.speed(at: d * Double(i) / 120)
                        let p = CGPoint(x: size.width * Double(i) / 120, y: size.height * (1 - (log10(v) + 1) / 2))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    ctx.fill(Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: 1)), with: .color(Palette.divider))
                    ctx.stroke(path, with: .color(Palette.accent2), lineWidth: 1.5)
                }
                .frame(height: 90).background(Palette.background, in: .rect(cornerRadius: 8))
                .accessibilityLabel("Speed curve")
            }
        }
    }
}

struct AudioSection: View {
    let model: EditorModel
    let clip: Clip
    @State private var draft = AudioSettings()
    var body: some View {
        SectionCard(title: "Level") {
            AnimatableSlider(model: model, clip: clip, title: "Volume", key: "volume", range: 0...2, reset: 1, get: { $0.audio.volume }, set: { $0.audio.volume = $1 })
            live("Fade in (s)", \.fadeIn, 0...min(10, clip.duration.seconds))
            live("Fade out (s)", \.fadeOut, 0...min(10, clip.duration.seconds))
            Toggle("Mute", isOn: Binding(get: { clip.audio.muted }, set: { v in model.updateClip(clip.id, "Mute") { $0.audio.muted = v } })).font(.caption)
        }
        SectionCard(title: "Effects") {
            row("Pan", \.pan, -1...1)
            row("Low shelf (dB)", \.lowGain, -18...18)
            row("Mid (dB)", \.midGain, -18...18)
            row("Mid frequency (Hz)", \.midFrequency, 200...6000, 1000)
            row("High shelf (dB)", \.highGain, -18...18)
            row("High-pass (Hz)", \.highPass, 0...1000)
            row("Low-pass (Hz)", \.lowPass, 0...18000)
            row("Noise gate (dBFS)", \.gateThreshold, -100...(-10), -100)
            row("Pitch (semitones)", \.pitch, -12...12)
            row("Reverb", \.reverb, 0...1)
            row("Delay", \.delay, 0...1)
            Toggle("Compressor", isOn: $draft.compressor).font(.caption)
            Toggle("Limiter", isOn: $draft.limiter).font(.caption)
            Toggle("Voice enhancement", isOn: $draft.voiceEnhance).font(.caption)
            Chip(title: "Apply audio effects", selected: draft != clip.audio) {
                var next = draft
                next.volume = clip.audio.volume; next.fadeIn = clip.audio.fadeIn; next.fadeOut = clip.audio.fadeOut; next.muted = clip.audio.muted
                let v = next
                model.updateClip(clip.id, "Audio Effects") { $0.audio = v }
            }
            Text("Effects are rendered offline once, and that same render is used for playback and export.").font(.caption2).foregroundStyle(Palette.text2)
        }
        .onAppear { draft = clip.audio }
    }
    func live(_ title: String, _ kp: WritableKeyPath<AudioSettings, Double>, _ range: ClosedRange<Double>) -> some View {
        ParameterSlider(title, value: Binding(get: { clip.audio[keyPath: kp] }, set: { v in model.updateClip(clip.id, title, coalescing: "\(title)\(clip.id)") { $0.audio[keyPath: kp] = v } }), range: range, onEnd: model.endInteraction)
    }
    func row(_ title: String, _ kp: WritableKeyPath<AudioSettings, Double>, _ range: ClosedRange<Double>, _ reset: Double = 0) -> some View {
        ParameterSlider(title, value: Binding(get: { draft[keyPath: kp] }, set: { draft[keyPath: kp] = $0 }), range: range, reset: reset)
    }
}

struct TextSection: View {
    let model: EditorModel
    let clip: Clip
    static let fonts = ["Helvetica Neue", "Avenir Next", "Georgia", "Futura", "Menlo", "Times New Roman", "Gill Sans", "Palatino"]
    var body: some View {
        if let t = clip.text {
            SectionCard(title: "Text") {
                TextField("Text", text: bind(\.string), axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
                Picker("Font", selection: bind(\.font)) { ForEach(Self.fonts, id: \.self) { Text($0).tag($0) } }.font(.caption)
                Toggle("Bold", isOn: bind(\.bold)).font(.caption)
                Picker("Alignment", selection: bind(\.align)) { ForEach(TextAlign.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                slider("Size", \.size, 0.015...0.4, 0.08)
                slider("Character spacing", \.tracking, -5...20, 0)
                slider("Line spacing", \.lineSpacing, 0.7...2.5, 1.1)
                slider("Wrap width", \.wrapWidth, 0.2...1, 0.86)
            }
            SectionCard(title: "Style") {
                RGBAPicker(title: "Color", value: bind(\.color))
                Toggle("Gradient fill", isOn: Binding(get: { t.gradientTo != nil }, set: { v in edit(nil) { $0.gradientTo = v ? RGBA(0.22, 0.74, 0.97) : nil } })).font(.caption)
                if let g = t.gradientTo { RGBAPicker(title: "Gradient end", value: Binding(get: { g }, set: { v in edit("grad") { $0.gradientTo = v } })) }
                RGBAPicker(title: "Background", value: bind(\.background))
                RGBAPicker(title: "Outline color", value: bind(\.outlineColor))
                slider("Outline", \.outline, 0...0.25, 0)
                slider("Shadow", \.shadow, 0...1, 0.3)
                slider("Glow", \.glow, 0...1, 0)
                if !t.words.isEmpty {
                    Toggle("Highlight current word", isOn: bind(\.highlightWords)).font(.caption)
                    RGBAPicker(title: "Highlight color", value: bind(\.highlightColor))
                }
            }
            SectionCard(title: "Animation") {
                Picker("In", selection: bind(\.entrance)) { ForEach(TextEntrance.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.font(.caption)
                Picker("Loop", selection: bind(\.loop)) { ForEach(TextLoop.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.font(.caption)
                Picker("Out", selection: bind(\.exit)) { ForEach(TextExit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.font(.caption)
                slider("Animation length (s)", \.animationDuration, 0.1...3, 0.6)
            }
        }
    }
    func edit(_ key: String?, _ change: @escaping (inout TextSpec) -> Void) {
        model.updateClip(clip.id, "Edit Text", coalescing: key.map { "\($0)\(clip.id)" }) { c in if c.text != nil { change(&c.text!) } }
    }
    func bind<V>(_ kp: WritableKeyPath<TextSpec, V>) -> Binding<V> {
        let fallback = clip.text![keyPath: kp]
        return Binding(get: { clip.text?[keyPath: kp] ?? fallback }, set: { v in edit("t\(kp.hashValue)") { $0[keyPath: kp] = v } })
    }
    func slider(_ title: String, _ kp: WritableKeyPath<TextSpec, Double>, _ range: ClosedRange<Double>, _ reset: Double) -> some View {
        ParameterSlider(title, value: bind(kp), range: range, reset: reset, onEnd: model.endInteraction)
    }
}

/// Keyframe list and graph for every animated property on the clip.
struct KeyframeSection: View {
    let model: EditorModel
    let clip: Clip
    var body: some View {
        if clip.animations.isEmpty {
            Text("No keyframes yet. Tap the diamond next to any slider to add one at the playhead.").font(.caption).foregroundStyle(Palette.text2)
        } else {
            HStack {
                Chip(title: "◀︎ Previous") { model.jumpKeyframe(clip, forward: false) }
                Chip(title: "Next ▶︎") { model.jumpKeyframe(clip, forward: true) }
            }
        }
        ForEach(clip.animations.keys.sorted(), id: \.self) { key in
            if let track = clip.animations[key] {
                SectionCard(title: name(key)) {
                    Canvas { ctx, size in
                        let vals = track.keys.map(\.value)
                        let lo = vals.min() ?? 0, span = max((vals.max() ?? 1) - lo, 0.0001), d = max(clip.duration.seconds, 0.001)
                        var path = Path()
                        for i in 0...160 {
                            let v = track.value(at: d * Double(i) / 160) ?? 0
                            let p = CGPoint(x: size.width * Double(i) / 160, y: 8 + (size.height - 16) * (1 - (v - lo) / span))
                            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        ctx.stroke(path, with: .color(Palette.accent2), lineWidth: 1.5)
                        for k in track.keys {
                            ctx.fill(Path(ellipseIn: CGRect(x: size.width * k.time / d - 4, y: 8 + (size.height - 16) * (1 - (k.value - lo) / span) - 4, width: 8, height: 8)), with: .color(Palette.accent))
                        }
                    }
                    .frame(height: 70).background(Palette.background, in: .rect(cornerRadius: 8))
                    ForEach(Array(track.keys.prefix(24).enumerated()), id: \.offset) { _, k in
                        HStack(spacing: 6) {
                            Button(String(format: "%.2fs", k.time)) { model.seek(to: clip.start + .s(k.time)) }.buttonStyle(.plain).font(.caption.monospacedDigit()).foregroundStyle(Palette.accent2)
                            Text(String(format: "%.3f", k.value)).font(.caption.monospacedDigit()).foregroundStyle(Palette.text)
                            Spacer()
                            Menu(label(k.interpolation)) {
                                ForEach([Interpolation.linear, .easeIn, .easeOut, .easeInOut, .hold, .bezier(0.2, 0.9, 0.2, 1)], id: \.self) { i in
                                    Button(label(i)) { edit(key) { $0.set(Keyframe(k.time, k.value, i)) } }
                                }
                            }.font(.caption2).fixedSize()
                            Button { edit(key) { $0.set(Keyframe(k.time, k.value, k.interpolation)); $0.remove(at: k.time, tolerance: 0.001) } } label: { Image(systemName: "xmark").font(.caption2) }
                                .buttonStyle(.plain).foregroundStyle(Palette.text2).accessibilityLabel("Delete keyframe")
                        }
                    }
                    Chip(title: "Reset property") { model.updateClip(clip.id, "Reset Animation") { $0.animations[key] = nil } }
                }
            }
        }
    }
    func edit(_ key: String, _ change: @escaping (inout KeyframeTrack) -> Void) {
        model.updateClip(clip.id, "Edit Keyframe") { c in
            guard var t = c.animations[key] else { return }
            change(&t)
            c.animations[key] = t.keys.isEmpty ? nil : t
        }
    }
    func label(_ i: Interpolation) -> String {
        switch i {
        case .linear: "Linear"
        case .easeIn: "Ease in"
        case .easeOut: "Ease out"
        case .easeInOut: "Ease in-out"
        case .hold: "Hold"
        case .bezier: "Custom bezier"
        }
    }
    func name(_ key: String) -> String {
        guard key.hasPrefix("fx.") else { return key }
        let parts = key.split(separator: ".")
        let fx = clip.effects.first { $0.id.uuidString == parts[1] }.flatMap { EffectLibrary.effect($0.effect)?.displayName } ?? "Effect"
        return "\(fx) · \(parts.last!)"
    }
}
