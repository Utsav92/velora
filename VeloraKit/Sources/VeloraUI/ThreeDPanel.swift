import SwiftUI
import UniformTypeIdentifiers
import VeloraCore

extension EditorModel {
    func add3D(_ spec: Scene3D, named name: String? = nil) {
        var c = Clip(kind: .solid, name: name ?? spec.shape.rawValue, start: playhead, duration: .s(4))
        c.solidColor = RGBA(0, 0, 0, 0)
        c.scene3D = spec
        // Always above the footage, otherwise the video would hide it.
        let clip = c
        mutate("Add \(spec.shape.rawValue)") { p in
            let top = p.tracks.firstIndex { $0.kind == .video } ?? 0
            if !p.tracks[top].locked, p.tracks[top].clips.allSatisfy({ $0.scene3D != nil && ($0.end <= clip.start || clip.end <= $0.start) }) {
                p.tracks[top].clips.append(clip); p.tracks[top].sortClips()
            } else {
                var t = Track(kind: .video, name: "3D"); t.clips = [clip]
                p.tracks.insert(t, at: top)
            }
        }
        selection = [clip.id]; selectedTransition = nil
    }
    func import3DModel(_ source: URL) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let folder = "Models/\(UUID().uuidString)"
            try FileManager.default.createDirectory(at: url.appending(path: folder), withIntermediateDirectories: true)
            let path = "\(folder)/\(source.lastPathComponent)"
            try FileManager.default.copyItem(at: source, to: url.appending(path: path))
            var spec = Scene3D(.model); spec.modelPath = path
            add3D(spec, named: source.deletingPathExtension().lastPathComponent)
        } catch { errorMessage = "That model couldn't be imported. \(error.localizedDescription)" }
    }
}

private extension Scene3D.Shape {
    var icon: String {
        switch self {
        case .text: "textformat"
        case .cube: "cube.fill"
        case .sphere: "circle.fill"
        case .torus: "circle.circle"
        case .pyramid: "triangle.fill"
        case .capsule: "capsule.portrait.fill"
        case .cylinder: "cylinder.fill"
        case .cone: "cone.fill"
        case .model: "square.and.arrow.down"
        }
    }
}

struct ThreeDPanel: View {
    @Bindable var model: EditorModel
    @State private var importing = false
    var body: some View {
        Text("3D titles and objects are added at the playhead, on top of your video. Drag them in the preview to move them, pinch to resize.").font(.caption).foregroundStyle(Palette.text2)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 140), spacing: 10)], spacing: 10) {
            ForEach(Scene3D.Shape.allCases, id: \.self) { shape in
                let title = shape == .model ? "Import model" : shape.rawValue
                Button {
                    if shape == .model { importing = true } else { model.add3D(Scene3D(shape)) }
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: shape.icon).font(.system(size: 28)).frame(height: 36)
                            .foregroundStyle(LinearGradient(colors: [Palette.accent2, Palette.accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Palette.text)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84).padding(.horizontal, 4)
                    .background(Palette.elevated, in: .rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08)))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(title)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.usdz, .usd, UTType(filenameExtension: "obj"), UTType(filenameExtension: "dae"), UTType(filenameExtension: "scn")].compactMap { $0 }) { r in
            if case let .success(u) = r { model.import3DModel(u) }
        }
        if let c = model.selectedClip, let spec = c.scene3D {
            if spec.shape == .text {
                SectionCard(title: "Your words") {
                    TextField("Type your title", text: bind(c, \.text, "text"))
                        .textFieldStyle(.roundedBorder)
                }
            }
            if spec.shape != .model {
                SectionCard(title: "Material") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(Scene3D.Material.allCases, id: \.self) { m in
                            Chip(title: m.rawValue, selected: spec.material == m) { bind(c, \.material, "material").wrappedValue = m }
                        }
                    }
                    RGBAPicker(title: "Color", value: bind(c, \.color, "color"))
                }
            }
            SectionCard(title: "Motion") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                    ForEach(Scene3D.Motion.allCases, id: \.self) { m in
                        Chip(title: m.rawValue, selected: spec.motion == m) { bind(c, \.motion, "motion").wrappedValue = m }
                    }
                }
                ParameterSlider("Speed", value: bind(c, \.speed, "speed"), range: 0...4, reset: 1) { model.endInteraction() }
                if spec.shape == .text {
                    ParameterSlider("Depth", value: bind(c, \.depth, "depth"), range: 0...1, reset: 0.35) { model.endInteraction() }
                }
            }
        }
    }
    private func bind<T: Sendable>(_ c: Clip, _ path: WritableKeyPath<Scene3D, T> & Sendable, _ name: String) -> Binding<T> {
        Binding(get: { (model.project.clip(c.id)?.scene3D ?? c.scene3D!)[keyPath: path] },
                set: { v in model.updateClip(c.id, "Edit 3D", coalescing: "3d-\(name)-\(c.id)") { $0.scene3D?[keyPath: path] = v } })
    }
}
