import AVFoundation
import SwiftUI
import VeloraCore

extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}

enum Palette {
    static let background = Color(hex: 0x090A0F), secondary = Color(hex: 0x111318), panel = Color(hex: 0x191C24), elevated = Color(hex: 0x242832)
    static let accent = Color(hex: 0x8B5CF6), accent2 = Color(hex: 0x38BDF8)
    static let videoTrack = Color(hex: 0x6366F1), audioTrack = Color(hex: 0x10B981), textTrack = Color(hex: 0xF59E0B), effectTrack = Color(hex: 0xEC4899)
    static let selection = Color.white, playhead = Color(hex: 0xFF453A)
    static let text = Color(hex: 0xF8FAFC), text2 = Color(hex: 0x94A3B8), divider = Color(hex: 0x30343F)

    static func track(_ kind: TrackKind) -> Color {
        switch kind {
        case .video: videoTrack
        case .audio: audioTrack
        case .text, .caption: textTrack
        case .adjustment: effectTrack
        }
    }
}

/// 8-point spacing scale.
enum Space { static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 16, l: CGFloat = 24, xl: CGFloat = 32 }

/// VELORA mark: a frame whose lower-right corner opens into a V.
struct VeloraLogo: View {
    var size: CGFloat = 64
    var body: some View {
        Canvas { ctx, s in
            let w = s.width
            var frame = Path()
            frame.move(to: CGPoint(x: w * 0.62, y: w * 0.92))
            frame.addLine(to: CGPoint(x: w * 0.08, y: w * 0.92))
            frame.addLine(to: CGPoint(x: w * 0.08, y: w * 0.08))
            frame.addLine(to: CGPoint(x: w * 0.92, y: w * 0.08))
            frame.addLine(to: CGPoint(x: w * 0.92, y: w * 0.5))
            ctx.stroke(frame, with: .color(Palette.text2.opacity(0.6)), style: StrokeStyle(lineWidth: w * 0.045, lineCap: .round, lineJoin: .round))
            var v = Path()
            v.move(to: CGPoint(x: w * 0.26, y: w * 0.28))
            v.addLine(to: CGPoint(x: w * 0.54, y: w * 0.74))
            v.addLine(to: CGPoint(x: w * 0.98, y: w * -0.0))
            ctx.stroke(v, with: .color(Palette.accent), style: StrokeStyle(lineWidth: w * 0.11, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    var size: CGFloat = 20
    var body: some View {
        Text("VELORA").font(.system(size: size, weight: .semibold)).tracking(size * 0.28).foregroundStyle(Palette.text)
    }
}

struct ToolButton: View {
    let title: String, icon: String
    var active = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: Space.xs) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 22)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(minWidth: 58, minHeight: 48)
            .foregroundStyle(active ? Palette.text : Palette.text2)
            .background(active ? Palette.accent.opacity(0.22) : .clear, in: .rect(cornerRadius: 16))
            .contentShape(.rect)
            .animation(.snappy, value: active)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct FloatingToolbar<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var content: Content
    var body: some View {
        let row = HStack(spacing: Space.s) { content }.padding(.horizontal, Space.m).padding(.vertical, Space.s)
        if reduceTransparency { row.background(Palette.elevated, in: .capsule) } else { row.glassEffect(.regular, in: .capsule) }
    }
}

struct ParameterSlider<Trailing: View>: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var reset: Double = 0
    var onEnd: () -> Void = {}
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: Space.s) {
                Text(title).font(.caption).foregroundStyle(Palette.text2)
                Spacer()
                Text(value, format: .number.precision(.fractionLength(abs(range.upperBound) > 20 ? 0 : 2)))
                    .font(.caption.monospacedDigit()).foregroundStyle(Palette.text)
                trailing
                Button { value = reset; onEnd() } label: { Image(systemName: "arrow.counterclockwise").font(.caption2).frame(width: 24, height: 24) }
                    .buttonStyle(.plain).foregroundStyle(Palette.text2)
                    .accessibilityLabel("Reset \(title)")
            }
            Slider(value: $value, in: range) { editing in if !editing { onEnd() } }
                .controlSize(.small).tint(Palette.accent)
                .accessibilityLabel(title)
        }
    }
}
extension ParameterSlider where Trailing == EmptyView {
    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, reset: Double = 0, onEnd: @escaping () -> Void = {}) {
        self.init(title: title, value: value, range: range, reset: reset, onEnd: onEnd) { EmptyView() }
    }
}

struct KeyframeButton: View {
    let model: EditorModel
    let clip: Clip
    let key: String
    let value: Double
    var body: some View {
        let local = (model.playhead - clip.start).seconds
        let on = clip.animations[key]?.keys.contains { abs($0.time - local) < 0.02 } ?? false
        Button { model.toggleKeyframe(clip, key: key, value: value) } label: {
            Image(systemName: on ? "diamond.fill" : "diamond").font(.caption2).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(clip.animations[key] != nil ? Palette.accent2 : Palette.text2)
        .accessibilityLabel(on ? "Delete keyframe" : "Insert keyframe")
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).tracking(1).foregroundStyle(Palette.text2)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.elevated.opacity(0.55), in: .rect(cornerRadius: 18))
    }
}

struct EmptyStateView: View {
    let icon: String, title: String, message: String
    var actionTitle: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(Palette.accent)
            Text(title).font(.headline).foregroundStyle(Palette.text)
            Text(message).font(.subheadline).foregroundStyle(Palette.text2).multilineTextAlignment(.center).frame(maxWidth: 340)
            if let actionTitle { Button(actionTitle, action: action).buttonStyle(.glassProminent).tint(Palette.accent) }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity)
    }
}

struct LoadingOverlay: View {
    let label: String
    var cancel: (() -> Void)?
    var body: some View {
        VStack(spacing: Space.m) {
            ProgressView().controlSize(.large)
            Text(label).font(.subheadline).foregroundStyle(Palette.text)
            if let cancel { Button("Cancel", action: cancel).buttonStyle(.glass) }
        }
        .padding(Space.l)
        .background(Palette.panel.opacity(0.94), in: .rect(cornerRadius: 16))
    }
}

struct Chip: View {
    let title: String
    var selected = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.caption).lineLimit(1)
                .padding(.horizontal, 10).frame(minHeight: 30).frame(maxWidth: .infinity)
                .background(selected ? Palette.accent.opacity(0.3) : Palette.elevated, in: .capsule)
                .overlay(Capsule().strokeBorder(selected ? Palette.accent : .white.opacity(0.08)))
                .contentShape(.rect)
                .animation(.snappy, value: selected)
        }
        .buttonStyle(.plain).foregroundStyle(Palette.text)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension RGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    init(_ c: Color, env: EnvironmentValues) {
        let x = c.resolve(in: env)
        self.init(Double(x.red), Double(x.green), Double(x.blue), Double(x.opacity))
    }
}

struct RGBAPicker: View {
    @Environment(\.self) private var env
    let title: String
    @Binding var value: RGBA
    var body: some View {
        ColorPicker(title, selection: Binding(get: { value.color }, set: { value = RGBA($0, env: env) }))
            .font(.caption).foregroundStyle(Palette.text2)
    }
}
