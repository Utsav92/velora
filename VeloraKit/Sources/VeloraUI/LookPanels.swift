import SwiftUI
import VeloraCore
import VeloraEngine

/// The frame that effect and filter thumbnails are drawn on: the user's own footage when there is some.
struct PreviewFrame: Sendable {
    let image: CGImage
    let key: String

    @MainActor static func load(_ model: EditorModel) async -> PreviewFrame {
        if let c = model.footageTarget, let m = model.project.media(c.mediaID) {
            let url = model.url.appending(path: m.path), t = c.sourceStart.seconds + 0.5
            if let img = await Thumbnailer.shared.image(url, kind: m.kind, at: t, bucket: 0.5) { return PreviewFrame(image: img, key: "\(url.path)|\(t)") }
        }
        return PreviewFrame(image: placeholder, key: "placeholder")
    }

    static let placeholder: CGImage = {
        let w = 240, h = 160
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(red: 0.16, green: 0.1, blue: 0.4, alpha: 1), CGColor(red: 0.9, green: 0.35, blue: 0.5, alpha: 1), CGColor(red: 1, green: 0.78, blue: 0.4, alpha: 1)] as CFArray
        ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: nil)!, start: .zero, end: CGPoint(x: w, y: h), options: [])
        ctx.setFillColor(red: 1, green: 0.95, blue: 0.8, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 146, y: 82, width: 52, height: 52))
        ctx.setFillColor(red: 0.08, green: 0.06, blue: 0.16, alpha: 1)
        ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: 90, y: 96)); ctx.addLine(to: CGPoint(x: 190, y: 0)); ctx.fillPath()
        return ctx.makeImage()!
    }()
}

struct LookTile: View {
    let name: String
    let frame: PreviewFrame?
    var effects: [EffectInstance] = []
    var grade = ColorGrade()
    let selected: Bool
    var action: () -> Void
    @State private var image: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Color.clear.aspectRatio(1.15, contentMode: .fit)
                    .overlay {
                        ZStack {
                            Palette.elevated
                            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().transition(.opacity) }
                        }
                    }
                    .clipShape(.rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Palette.accent : .white.opacity(0.1), lineWidth: selected ? 2.5 : 1))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.body)
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Palette.accent)
                                .padding(5).transition(.scale.combined(with: .opacity))
                        }
                    }
                Text(name).font(.caption2.weight(selected ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(selected ? Palette.text : Palette.text2)
            }
            .contentShape(.rect)
            .scaleEffect(selected ? 0.97 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.35), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityIdentifier("look-\(name)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .task(id: frame?.key) {
            guard let frame else { return }
            let img = await LookPreview.shared.image(frame: frame.image, frameKey: frame.key, effects: effects, grade: grade)
            if let img { withAnimation(.easeOut(duration: 0.2)) { image = img } }
        }
    }
}

private let tileGrid = [GridItem(.adaptive(minimum: 84, maximum: 140), spacing: 10)]

struct CategoryTab: View {
    let title: String, icon: String
    let selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.caption.weight(.medium))
                .padding(.horizontal, 12).frame(minHeight: 34)
                .foregroundStyle(selected ? .white : Palette.text2)
                .background(selected ? AnyShapeStyle(Palette.accent.gradient) : AnyShapeStyle(Palette.elevated), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension EffectCategory {
    var icon: String {
        switch self {
        case .trending: "flame"
        case .generative: "waveform.path"
        case .particles: "sparkles"
        case .vision: "viewfinder"
        case .blender: "cube"
        case .adobe: "paintbrush"
        case .vfx: "bolt"
        case .basic: "sun.max"
        case .blur: "drop"
        case .cinematic: "film"
        case .creative: "paintpalette"
        case .professional: "slider.horizontal.3"
        }
    }
}

struct EffectsPanel: View {
    @Bindable var model: EditorModel
    /// nil shows the one-tap styles.
    @State private var category: EffectCategory? = .trending
    @State private var frame: PreviewFrame?
    var body: some View {
        let target = model.effectTarget
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                CategoryTab(title: "Styles", icon: "wand.and.stars", selected: category == nil) { withAnimation(.snappy) { category = nil } }
                ForEach(EffectCategory.allCases, id: \.self) { cat in
                    CategoryTab(title: cat.rawValue, icon: cat.icon, selected: category == cat) { withAnimation(.snappy) { category = cat } }
                }
            }
        }
        .accessibilityIdentifier("Effect categories")
        if let target {
            Text("Applying to **\(target.name)**. Tap to add, tap again to remove.").font(.caption).foregroundStyle(Palette.text2)
        } else {
            Text("Add a video or photo to the timeline first, then pick an effect.").font(.caption).foregroundStyle(Palette.text2)
        }
        LazyVGrid(columns: tileGrid, spacing: 14) {
            if let category {
                ForEach(EffectLibrary.all.filter { $0.category == category }, id: \.identifier) { e in
                    LookTile(name: e.displayName, frame: frame, effects: [EffectInstance(e)],
                             selected: target?.effects.contains { $0.effect == e.identifier } ?? false) { model.toggleEffect(e) }
                        .disabled(target == nil)
                }
            } else {
                ForEach(EffectStyle.all) { style in
                    LookTile(name: style.name, frame: frame, effects: style.instances(),
                             selected: target.map { model.isApplied(style, to: $0) } ?? false) { model.applyStyle(style) }
                        .disabled(target == nil)
                }
            }
        }
        .task(id: model.footageTarget?.mediaID) { frame = await PreviewFrame.load(model) }
        if category == nil {
            Text("A style replaces the clip's current effects. Undo brings them back.").font(.caption2).foregroundStyle(Palette.text2)
        }
    }
}

struct FiltersPanel: View {
    @Bindable var model: EditorModel
    @State private var frame: PreviewFrame?
    var body: some View {
        if let c = model.effectTarget { Text("Applying to **\(c.name)**. Tap again to remove.").font(.caption).foregroundStyle(Palette.text2) }
        LazyVGrid(columns: tileGrid, spacing: 14) {
            ForEach(FilterLook.allCases, id: \.self) { f in
                LookTile(name: f.rawValue, frame: frame, grade: f.grade, selected: model.effectTarget?.grade == f.grade) { model.toggleLook(f) }
            }
        }
        .task(id: model.footageTarget?.mediaID) { frame = await PreviewFrame.load(model) }
        Text("A look sets the clip's color grade. Fine-tune it in the inspector under Color.").font(.caption2).foregroundStyle(Palette.text2)
    }
}
