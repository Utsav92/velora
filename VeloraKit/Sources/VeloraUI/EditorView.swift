import AVFoundation
import SwiftUI
import VeloraCore
import VeloraEngine

#if os(macOS)
import AppKit
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    final class Host: NSView {
        let video = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            video.videoGravity = .resizeAspect
            layer?.addSublayer(video)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Host { let h = Host(frame: .zero); h.video.player = player; return h }
    func updateNSView(_ view: Host, context: Context) { view.video.player = player }
}
#else
import UIKit
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Host { let h = Host(); h.video.videoGravity = .resizeAspect; h.video.player = player; return h }
    func updateUIView(_ view: Host, context: Context) { view.video.player = player }
}
#endif

struct VideoPreview: View {
    @Bindable var model: EditorModel
    @State private var dragOrigin: Transform2D?
    @State private var scaleOrigin: Double?
    @State private var trackBox: CGRect?
    @State private var centred = (x: false, y: false)

    var body: some View {
        GeometryReader { geo in
            let canvas = AVMakeRect(aspectRatio: CGSize(width: model.project.settings.width, height: model.project.settings.height), insideRect: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                PlayerSurface(player: model.player).accessibilityLabel("Video preview")
                Color.clear.contentShape(.rect)
                    .gesture(drag(canvas))
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { v in
                            guard let c = model.selectedClip, c.kind != .audio, !model.trackingBoxMode else { return }
                            let base = scaleOrigin ?? c.transform(at: model.playhead).scale
                            scaleOrigin = base
                            model.setProperty(c, key: "scale", value: min(8, max(0.05, base * v.magnification))) { $0.transform.scale = $1 }
                        }
                        .onEnded { _ in scaleOrigin = nil; model.endInteraction() })
                MotionPathOverlay(model: model, canvas: canvas)
                if model.showGuides {
                    Rectangle().stroke(Palette.text2.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .frame(width: canvas.width * 0.9, height: canvas.height * 0.9)
                        .position(x: canvas.midX, y: canvas.midY).allowsHitTesting(false)
                }
                if centred.x { Rectangle().fill(Palette.accent2).frame(width: 1, height: canvas.height).position(x: canvas.midX, y: canvas.midY) }
                if centred.y { Rectangle().fill(Palette.accent2).frame(width: canvas.width, height: 1).position(x: canvas.midX, y: canvas.midY) }
                if let b = trackBox {
                    Rectangle().stroke(Palette.accent2, lineWidth: 2).frame(width: b.width, height: b.height).position(x: b.midX, y: b.midY).allowsHitTesting(false)
                }
                if model.trackingBoxMode {
                    Text("Drag a box around the object to track").font(.caption).padding(Space.s).glassEffect()
                        .frame(maxWidth: .infinity).padding(.top, Space.s).allowsHitTesting(false)
                }
            }
        }
        .background(.black)
        .clipped()
    }

    private func drag(_ canvas: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                if model.trackingBoxMode {
                    trackBox = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y), width: abs(v.translation.width), height: abs(v.translation.height))
                    return
                }
                guard let c = model.selectedClip, c.kind != .audio, c.kind != .adjustment else { return }
                let o = dragOrigin ?? c.transform(at: model.playhead)
                dragOrigin = o
                var x = o.x + v.translation.width / canvas.width, y = o.y + v.translation.height / canvas.height
                centred = (abs(x) < 0.012, abs(y) < 0.012)
                if centred.x { x = 0 }
                if centred.y { y = 0 }
                let px = x, py = y, local = min(max(0, (model.playhead - c.start).seconds), c.duration.seconds)
                model.updateClip(c.id, "Move in Frame", coalescing: "canvas-\(c.id)") { clip in
                    if var t = clip.animations["x"] { t.set(Keyframe(local, px, .easeInOut), tolerance: 0.02); clip.animations["x"] = t } else { clip.transform.x = px }
                    if var t = clip.animations["y"] { t.set(Keyframe(local, py, .easeInOut), tolerance: 0.02); clip.animations["y"] = t } else { clip.transform.y = py }
                }
            }
            .onEnded { _ in
                dragOrigin = nil; centred = (false, false); model.endInteraction()
                if model.trackingBoxMode, let b = trackBox {
                    trackBox = nil; model.trackingBoxMode = false
                    let r = CGRect(x: (b.minX - canvas.minX) / canvas.width, y: (b.minY - canvas.minY) / canvas.height, width: b.width / canvas.width, height: b.height / canvas.height)
                    model.trackObject(canvasBox: r)
                }
            }
    }
}

struct PlaybackControls: View {
    @Bindable var model: EditorModel
    var fullScreen: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) {
                Timecode(model: model)
                Spacer(minLength: 0)
                transport
                Spacer(minLength: 0)
                options
            }
            VStack(spacing: 0) {
                HStack(spacing: Space.s) { transport }
                HStack(spacing: Space.s) {
                    Timecode(model: model)
                    Spacer(minLength: 0)
                    options
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, Space.xs)
        .foregroundStyle(Palette.text2)
        .background(Palette.secondary)
    }
    @ViewBuilder private var transport: some View {
        button("backward.end.fill", "Go to start") { model.seek(to: .zero) }
        button("backward.frame.fill", "Previous frame") { model.step(-1) }
        Button { model.togglePlay() } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 40).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Palette.text).accessibilityLabel(model.isPlaying ? "Pause" : "Play")
        button("forward.frame.fill", "Next frame") { model.step(1) }
        button("forward.end.fill", "Go to end") { model.seek(to: model.project.duration) }
    }
    @ViewBuilder private var options: some View {
        Menu {
            ForEach([0.25, 0.5, 1, 1.5, 2] as [Float], id: \.self) { r in Button(String(format: "%g×", r)) { model.setRate(r) } }
        } label: { Text(String(format: "%g×", model.rate)).font(.caption.monospacedDigit()).frame(width: 36, height: 32) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("Playback speed")
        button("squareshape.split.2x2.dotted", "Safe-area guides") { model.showGuides.toggle() }
        button("arrow.up.left.and.arrow.down.right", "Full screen", fullScreen)
    }
    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 32, height: 36).contentShape(.rect) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct Timecode: View {
    let model: EditorModel
    var body: some View {
        Text(model.fps.timecode(model.playhead))
            .font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.text)
            .fixedSize()
    }
}

struct EditorView: View {
    @Bindable var model: EditorModel
    var onClose: () -> Void
    @State private var tab: ToolTab = .media
    @State private var showExport = false
    @State private var drawerTab: ToolTab?
    @State private var fullScreen = false
    @FocusState private var focused: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    #endif

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Palette.divider)
            if fullScreen {
                VideoPreview(model: model)
                PlaybackControls(model: model) { fullScreen = false }
            } else {
                workspace
            }
        }
        .background(Palette.background)
        .preferredColorScheme(.dark)
        .overlay {
            if let busy = model.busy { LoadingOverlay(label: busy) { model.cancelJob() } }
        }
        .alert("VELORA", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $showExport) { ExportSheet(model: model) }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            model.videoTracksFirst = true
        }
        .onKeyPress(.space) { model.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { model.step(-1); return .handled }
        .onKeyPress(.rightArrow) { model.step(1); return .handled }
        .onKeyPress(.delete) { model.deleteSelection(); return .handled }
        .onKeyPress(.deleteForward) { model.deleteSelection(); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { p in
            guard p.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            model.split(); return .handled
        }
        .focusedSceneValue(\.editorModel, model)
    }

    @ViewBuilder private var workspace: some View {
        #if os(macOS)
        VSplitView {
            HSplitView {
                browser.frame(minWidth: 280, idealWidth: 320, maxWidth: 440)
                preview.frame(minWidth: 380, maxWidth: .infinity)
                InspectorPanel(model: model).frame(minWidth: 270, idealWidth: 300, maxWidth: 420)
            }
            .frame(minHeight: 300, idealHeight: 470)
            TimelineView(model: model).frame(minHeight: 210, idealHeight: 320)
        }
        #else
        if hSize == .regular && vSize == .regular {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    browser.frame(width: 300)
                    preview
                    InspectorPanel(model: model).frame(width: 290)
                }
                Divider().overlay(Palette.divider)
                TimelineView(model: model).frame(height: 330)
            }
        } else if vSize == .compact {
            HStack(spacing: 0) {
                preview
                VStack(spacing: 0) { TimelineView(model: model); compactTools }
            }
            .sheet(item: $drawerTab) { drawer($0) }
        } else {
            VStack(spacing: 0) {
                preview.frame(maxHeight: .infinity)
                TimelineView(model: model).frame(height: 270)
                compactTools
            }
            .sheet(item: $drawerTab) { drawer($0) }
        }
        #endif
    }

    private var preview: some View {
        VStack(spacing: 0) {
            VideoPreview(model: model)
            PlaybackControls(model: model) { fullScreen = true }
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2) {
                ForEach(ToolTab.allCases) { t in ToolButton(title: t.rawValue, icon: t.icon, active: tab == t) { tab = t } }
            }
            .padding(6)
            Divider().overlay(Palette.divider)
            ScrollView { ToolPanel(model: model, tab: tab).padding(12) }
        }
        .background(Palette.panel)
    }

    private var compactTools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                if model.selectedClip != nil || model.selectedTransition != nil {
                    ToolButton(title: "Inspector", icon: "sidebar.right", active: true) { drawerTab = .adjust }
                }
                ForEach(ToolTab.allCases) { t in ToolButton(title: t.rawValue, icon: t.icon) { drawerTab = t } }
            }
            .padding(.horizontal, Space.s)
        }
        .frame(height: 58)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, Space.s)
        .padding(.top, 6)
    }

    private func drawer(_ tab: ToolTab) -> some View {
        NavigationStack {
            Group {
                if tab == .adjust { InspectorPanel(model: model).onAppear { model.selectForAdjusting() } } else { ScrollView { ToolPanel(model: model, tab: tab).padding(Space.m) } }
            }
            .background(Palette.panel)
            .navigationTitle(tab == .adjust ? "Inspector" : tab.rawValue)
            .toolbar { Button("Done") { drawerTab = nil } }
        }
        .presentationDetents(UserDefaults.standard.bool(forKey: "velora.uitest.fullSheets") ? [.large] : [.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .preferredColorScheme(.dark)
    }

    private var narrow: Bool {
        #if os(iOS)
        hSize == .compact && vSize == .regular
        #else
        false
        #endif
    }

    private func openSettings() {
        tab = .canvas
        #if os(iOS)
        if !(hSize == .regular && vSize == .regular) { drawerTab = .canvas }
        #endif
    }

    private var qualityOptions: some View {
        ForEach([(0.25, "Quarter"), (0.5, "Half"), (1.0, "Full")], id: \.0) { s, name in
            Button { model.previewScale = s; model.scheduleRebuild() } label: {
                if model.previewScale == s { Label(name, systemImage: "checkmark") } else { Text(name) }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: Space.s) {
            Button(action: onClose) { Image(systemName: "chevron.left").frame(width: 36, height: 36).contentShape(.rect) }
                .buttonStyle(.plain).accessibilityLabel("Back to projects")
            Text(model.project.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            if !model.warnings.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.textTrack).help(model.warnings.joined(separator: "\n"))
            }
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 34, height: 36).contentShape(.rect) }
                .buttonStyle(.plain).disabled(model.undoName == nil).help(model.undoName.map { "Undo \($0)" } ?? "Undo").accessibilityLabel("Undo")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 34, height: 36).contentShape(.rect) }
                .buttonStyle(.plain).disabled(model.redoName == nil).help(model.redoName.map { "Redo \($0)" } ?? "Redo").accessibilityLabel("Redo")
            if narrow {
                Menu {
                    Button("Project settings", systemImage: "gearshape") { openSettings() }
                    Section("Preview quality") { qualityOptions }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 34, height: 36) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            } else {
                Menu { qualityOptions } label: { Image(systemName: "speedometer").frame(width: 34, height: 36) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Preview quality")
                Button(action: openSettings) { Image(systemName: "gearshape").frame(width: 34, height: 36).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("Project settings")
            }
            Button("Export") { model.player.pause(); showExport = true }
                .buttonStyle(.glassProminent).tint(Palette.accent).disabled(model.project.duration == .zero)
        }
        .foregroundStyle(Palette.text)
        .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
        .background(Palette.secondary)
    }
}

extension FocusedValues {
    @Entry var editorModel: EditorModel?
}

public struct VeloraCommands: Commands {
    @FocusedValue(\.editorModel) private var model
    public init() {}
    public var body: some Commands {
        CommandMenu("Timeline") {
            Button("Play / Pause") { model?.togglePlay() }.disabled(model == nil)
            Divider()
            Button("Split at Playhead") { model?.split() }.keyboardShortcut("b").disabled(model == nil)
            Button("Duplicate") { model?.duplicateSelection() }.keyboardShortcut("d").disabled(model == nil)
            Button("Copy Clips") { model?.copySelection() }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(model == nil)
            Button("Paste Clips at Playhead") { model?.paste() }.keyboardShortcut("v", modifiers: [.command, .option]).disabled(model == nil)
            Button("Select All Clips") { model?.selectAll() }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(model == nil)
            Divider()
            Button("Undo Edit") { model?.undo() }.keyboardShortcut("z", modifiers: [.command, .option]).disabled(model?.undoName == nil)
            Button("Redo Edit") { model?.redo() }.keyboardShortcut("z", modifiers: [.command, .option, .shift]).disabled(model?.redoName == nil)
            Divider()
            Button("Ripple Delete") { model?.deleteSelection(ripple: true) }.keyboardShortcut(.delete, modifiers: [.command]).disabled(model == nil)
        }
    }
}
