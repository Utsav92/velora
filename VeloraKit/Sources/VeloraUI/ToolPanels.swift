import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

/// A PhotosPicker item copied out of its temporary location before access expires.
struct PickedMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }
    static func copy(_ f: ReceivedTransferredFile) throws -> PickedMedia {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: f.file.lastPathComponent)
        try FileManager.default.copyItem(at: f.file, to: dest)
        return PickedMedia(url: dest)
    }
}

struct ToolPanel: View {
    @Bindable var model: EditorModel
    let tab: ToolTab
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tab {
            case .media: MediaBrowser(model: model)
            case .edit: EditPanel(model: model)
            case .audio: AudioPanel(model: model)
            case .text: TextPanel(model: model)
            case .effects: EffectsPanel(model: model)
            case .transitions: TransitionsPanel(model: model)
            case .animate: AnimatePanel(model: model)
            case .threeD: ThreeDPanel(model: model)
            case .filters: FiltersPanel(model: model)
            case .overlays: OverlaysPanel(model: model)
            case .captions: CaptionsPanel(model: model)
            case .adjust:
                Text(model.selectedClip == nil ? "Add a video or photo to the timeline first." : "Adjust **\(model.selectedClip?.name ?? "")** in the inspector.")
                    .font(.caption).foregroundStyle(Palette.text2)
                    .onAppear { model.selectForAdjusting() }
            case .ai: AIPanel(model: model)
            case .canvas: CanvasPanel(model: model)
            }
        }
    }
}

private let importTypes: [UTType] = [.movie, .video, .audio, .image, .gif]
private let grid2 = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

struct MediaBrowser: View {
    @Bindable var model: EditorModel
    @State private var importing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var relinking: MediaItem?
    var body: some View {
        HStack {
            Button { importing = true } label: { Label("Files", systemImage: "folder").frame(maxWidth: .infinity) }.buttonStyle(.glass)
            PhotosPicker(selection: $picked, matching: .any(of: [.videos, .images])) { Label("Photos", systemImage: "photo").frame(maxWidth: .infinity) }.buttonStyle(.glass)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { r in
            if case let .success(urls) = r {
                if let item = relinking, let u = urls.first { model.relink(item, to: u) } else { model.importFiles(urls) }
            }
            relinking = nil
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task {
                var urls: [URL] = []
                for i in items {
                    do { if let m = try await i.loadTransferable(type: PickedMedia.self) { urls.append(m.url) } } catch { model.errorMessage = error.localizedDescription }
                }
                if !urls.isEmpty { model.importFiles(urls) }
            }
        }
        if model.project.media.isEmpty {
            EmptyStateView(icon: "film.stack", title: "No media yet", message: "Import video, photos or audio. VELORA copies files into the project and never changes your originals.")
        }
        ForEach(model.project.media) { item in
            HStack(spacing: Space.s) {
                MediaThumbnail(url: model.url.appending(path: item.path), item: item).frame(width: 72, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.caption).lineLimit(1).foregroundStyle(Palette.text)
                    Text(model.isMissing(item) ? "Missing file" : describe(item)).font(.caption2).foregroundStyle(model.isMissing(item) ? Palette.textTrack : Palette.text2).lineLimit(1)
                }
                Spacer(minLength: 0)
                if model.isMissing(item) {
                    Button("Relink") { relinking = item; importing = true }.font(.caption)
                } else {
                    Button { model.addMediaToTimeline(item) } label: { Image(systemName: "plus.circle.fill").font(.title3).frame(width: 36, height: 36) }
                        .buttonStyle(.plain).foregroundStyle(Palette.accent).accessibilityLabel("Add \(item.name) to timeline")
                }
            }
            .draggable(item.name)
        }
    }
    func describe(_ m: MediaItem) -> String {
        var parts: [String] = []
        if m.width > 0 { parts.append("\(m.width)×\(m.height)") }
        if m.kind != .image { parts.append(String(format: "%.1fs", m.duration.seconds)) }
        if m.fps > 0 { parts.append(String(format: "%.3g fps", m.fps)) }
        if !m.codec.isEmpty { parts.append(m.codec) }
        parts.append(m.bytes.formatted(.byteCount(style: .file)))
        return parts.joined(separator: " · ")
    }
}

struct MediaThumbnail: View {
    let url: URL
    let item: MediaItem
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Palette.elevated
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else { Image(systemName: item.kind == .audio ? "waveform" : "film").foregroundStyle(Palette.text2) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 6))
        .task(id: url) {
            guard item.kind != .audio else { return }
            image = await Thumbnailer.shared.image(url, kind: item.kind, at: min(0.5, item.duration.seconds / 2), bucket: 0.25)
        }
    }
}

struct EditPanel: View {
    @Bindable var model: EditorModel
    @State private var replacing = false
    var body: some View {
        let c = model.selectedClip
        SectionCard(title: "Timeline") {
            LazyVGrid(columns: grid2, spacing: 8) {
                Chip(title: "Split") { model.split() }
                Chip(title: "Delete") { model.deleteSelection(ripple: false) }
                Chip(title: "Ripple delete") { model.deleteSelection(ripple: true) }
                Chip(title: "Duplicate") { model.duplicateSelection() }
                Chip(title: "Copy") { model.copySelection() }
                Chip(title: "Paste at playhead") { model.paste() }
                Chip(title: "Select all") { model.selectAll() }
                Chip(title: "Remove gaps") {
                    if let t = model.selectedTrack ?? model.selection.first.flatMap({ id in model.project.location(of: id).map { model.project.tracks[$0.track].id } }) ?? model.project.tracks.last(where: { $0.kind == .video })?.id { model.perform(.removeGaps(track: t)) }
                }
            }
        }
        if let c {
            SectionCard(title: "Clip") {
                LazyVGrid(columns: grid2, spacing: 8) {
                    if c.kind == .video {
                        Chip(title: "Reverse", selected: c.reversed) { model.updateClip(c.id, "Reverse") { $0.reversed.toggle() } }
                        Chip(title: "Freeze frame") { model.perform(.freezeFrame(c.id, at: model.playhead, duration: .s(2))) }
                        Chip(title: "Detach audio") { model.perform(.detachAudio(c.id)) }
                    }
                    if c.kind != .text && c.kind != .adjustment {
                        Chip(title: "Replace media") { replacing = true }
                    }
                    Chip(title: "Reset adjustments") {
                        model.updateClip(c.id, "Reset Adjustments") { $0.transform = Transform2D(); $0.grade = ColorGrade(); $0.effects = []; $0.masks = []; $0.animations = [:]; $0.blend = .normal; $0.background = BackgroundRemoval() }
                    }
                }
            }
            .fileImporter(isPresented: $replacing, allowedContentTypes: importTypes) { r in
                if case let .success(u) = r { model.replaceMedia(of: c.id, with: u) }
            }
        } else {
            Text("Select a clip for reverse, freeze frame, detach audio and replace.").font(.caption).foregroundStyle(Palette.text2)
        }
    }
}

struct AudioPanel: View {
    @Bindable var model: EditorModel
    @State private var recorder: AVAudioRecorder?
    @State private var startTime = CMTime.zero
    @State private var loudness: String?
    var body: some View {
        SoundLibrarySections(model: model)
        SectionCard(title: "Voiceover") {
            if recorder != nil {
                Button { stop() } label: { Label("Stop recording", systemImage: "stop.circle.fill").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).tint(Palette.playhead)
            } else {
                Button { Task { await start() } } label: { Label("Record at playhead", systemImage: "mic.fill").frame(maxWidth: .infinity) }.buttonStyle(.glass)
            }
            Text("VELORA asks for microphone access the first time you record.").font(.caption2).foregroundStyle(Palette.text2)
        }
        SectionCard(title: "Tools") {
            Chip(title: "Detect beats → markers") { model.detectBeats() }
            Chip(title: "Duck music under video audio") { model.duckMusic() }
            Chip(title: "Measure loudness") {
                model.run("Measuring loudness…") {
                    let url = try await Exporter.measurementFile(model.project, packageURL: model.url)
                    defer { try? FileManager.default.removeItem(at: url) }
                    let v = AudioAnalysis.integratedLUFS(try await AudioDecoder.decode(url))
                    loudness = v.map { String(format: "%.1f LUFS integrated (BS.1770-4)", $0) } ?? "Too quiet or too short to measure."
                }
            }
            if let loudness { Text(loudness).font(.caption.monospacedDigit()).foregroundStyle(Palette.text) }
        }
        Text("Volume, fades, EQ, dynamics, reverb and the rest are in the inspector when a clip with audio is selected.").font(.caption2).foregroundStyle(Palette.text2)
    }

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else { model.errorMessage = "Microphone access is off. You can turn it on in Settings."; return }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let url = URL.temporaryDirectory.appending(path: "Voiceover \(Date().formatted(.dateTime.hour().minute().second()).replacingOccurrences(of: ":", with: ".")).m4a")
            let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1])
            guard r.record() else { throw RenderError("Recording couldn't start.") }
            startTime = model.playhead
            recorder = r
        } catch { model.errorMessage = error.localizedDescription }
    }
    func stop() {
        guard let r = recorder else { return }
        r.stop(); recorder = nil
        let url = r.url, at = startTime
        model.run("Adding voiceover…") {
            let item = try await model.repository.importMedia(url, into: model.url)
            try? FileManager.default.removeItem(at: url)
            model.mutate("Import Media") { $0.media.append(item) }
            model.place(Clip(kind: .audio, name: "Voiceover", mediaID: item.id, start: at, duration: model.fps.quantize(item.duration)), named: "Add Voiceover")
        }
    }
}

struct TextPanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        if let c = model.selectedClip, c.kind == .text {
            SectionCard(title: "Your words") {
                TextField("Type your text", text: Binding(get: { model.project.clip(c.id)?.text?.string ?? "" },
                    set: { v in model.updateClip(c.id, "Edit Text", coalescing: "text-\(c.id)") { $0.text?.string = v } }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
            }
        }
        SectionCard(title: "Add text") {
            LazyVGrid(columns: grid2, spacing: 8) {
                Chip(title: "Title card") { model.add(.title) }
                Chip(title: "Lower third") { model.add(.lowerThird) }
                Chip(title: "Callout") { model.add(.callout) }
                Chip(title: "Social label") { model.add(.social) }
                Chip(title: "Watermark") { model.add(.watermark) }
                Chip(title: "End screen") { model.add(.endScreen) }
                Chip(title: "Arrow") { model.add(.arrow) }
                Chip(title: "Plain text") { model.addText() }
            }
        }
        Text("Text is added at the playhead and rendered at export resolution. Edit font, color and animation in the inspector.").font(.caption2).foregroundStyle(Palette.text2)
    }
}

enum TextPreset { case title, lowerThird, callout, social, watermark, endScreen, arrow }
extension EditorModel {
    func add(_ preset: TextPreset) {
        switch preset {
        case .title: addText("Title") { t, _ in t.size = 0.13; t.entrance = .zoom; t.exit = .fade }
        case .lowerThird: addText("Name Surname") { t, c in t.size = 0.05; t.background = RGBA(0.04, 0.04, 0.06, 0.78); t.shadow = 0; t.entrance = .slide; t.exit = .fade; c.transform.x = -0.25; c.transform.y = 0.33 }
        case .callout: addText("Look here") { t, c in t.size = 0.055; t.background = RGBA(0.55, 0.36, 0.96, 0.92); t.entrance = .bounce; c.transform.x = 0.22; c.transform.y = -0.25 }
        case .social: addText("@yourhandle") { t, c in t.size = 0.04; t.background = RGBA(1, 1, 1, 0.92); t.color = .black; t.shadow = 0; t.entrance = .slide; c.transform.y = 0.4 }
        case .watermark: addText("VELORA") { t, c in t.size = 0.03; t.tracking = 4; c.transform.x = 0.4; c.transform.y = -0.43; c.transform.opacity = 0.55 }
        case .endScreen: addText("Thanks for watching") { t, _ in t.size = 0.09; t.entrance = .fade; t.loop = .pulse; t.glow = 0.3 }
        case .arrow: addText("➜") { t, _ in t.size = 0.2; t.loop = .wave }
        }
    }
}

struct TransitionCard: View {
    let kind: TransitionKind
    var action: () -> Void
    var body: some View { Chip(title: kind.rawValue, action: action) }
}

struct TransitionsPanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        Text("Applies to the cut nearest the playhead. Both clips need some unused footage past the cut.").font(.caption2).foregroundStyle(Palette.text2)
        ForEach(["Basic", "Cinematic", "Creative"], id: \.self) { group in
            SectionCard(title: group) {
                LazyVGrid(columns: grid2, spacing: 8) {
                    ForEach(TransitionKind.allCases.filter { $0.group == group }, id: \.self) { k in
                        TransitionCard(kind: k) { model.addTransition(k) }
                    }
                }
            }
        }
    }
}

enum FilterLook: String, CaseIterable {
    case cinematic = "Cinematic", noir = "Noir", warm = "Golden", cool = "Arctic", vivid = "Vivid", faded = "Faded film"
    var grade: ColorGrade {
        var g = ColorGrade()
        switch self {
        case .cinematic: g.contrast = 0.18; g.saturation = -0.08; g.shadows = -0.08; g.lift.b = 0.12; g.gain.r = 0.08; g.gain.b = -0.08
        case .noir: g.saturation = -1; g.contrast = 0.3; g.blacks = -0.15
        case .warm: g.temperature = 0.35; g.vibrance = 0.2; g.highlights = 0.08
        case .cool: g.temperature = -0.35; g.contrast = 0.1
        case .vivid: g.vibrance = 0.5; g.saturation = 0.15; g.contrast = 0.12
        case .faded: g.contrast = -0.18; g.saturation = -0.22; g.blacks = 0.3; g.temperature = 0.1
        }
        return g
    }
}

struct OverlaysPanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        SectionCard(title: "Layers") {
            LazyVGrid(columns: grid2, spacing: 8) {
                Chip(title: "Color background") { solid(RGBA(0.1, 0.11, 0.16)) }
                Chip(title: "Adjustment layer") { model.place(Clip(kind: .adjustment, name: "Adjustment", start: model.playhead, duration: .s(4)), named: "Add Adjustment Layer") }
            }
        }
        SectionCard(title: "Arrange selected clip") {
            LazyVGrid(columns: grid2, spacing: 8) {
                Chip(title: "Picture in picture") { arrange { $0.scale = 0.33; $0.x = 0.31; $0.y = 0.3; $0.fill = false } }
                Chip(title: "Split · left") { arrange { $0.fill = true; $0.scale = 1; $0.x = -0.25; $0.y = 0; $0.cropLeft = 0.25; $0.cropRight = 0.25 } }
                Chip(title: "Split · right") { arrange { $0.fill = true; $0.scale = 1; $0.x = 0.25; $0.y = 0; $0.cropLeft = 0.25; $0.cropRight = 0.25 } }
                Chip(title: "Full frame") { arrange { $0 = Transform2D() } }
            }
        }
        Text("To overlay a video, photo or transparent PNG, import it and drag its clip to a higher video track.").font(.caption2).foregroundStyle(Palette.text2)
    }
    func solid(_ color: RGBA) {
        var c = Clip(kind: .solid, name: "Color", start: model.playhead, duration: .s(4))
        c.solidColor = color
        model.place(c, named: "Add Color Layer")
    }
    func arrange(_ change: @escaping (inout Transform2D) -> Void) {
        guard let c = model.effectTarget else { model.errorMessage = "Add a video or photo to the timeline first."; return }
        model.selection = [c.id]
        model.updateClip(c.id, "Arrange") { change(&$0.transform) }
    }
}

struct CanvasPanel: View {
    @Bindable var model: EditorModel
    var body: some View {
        let s = model.project.settings
        SectionCard(title: "Aspect ratio") {
            AspectRatioPicker(width: s.width, height: s.height) { w, h in
                model.mutate("Change Canvas") { $0.settings.width = w; $0.settings.height = h }
            }
            Text("\(s.width) × \(s.height)").font(.caption.monospacedDigit()).foregroundStyle(Palette.text2)
        }
        SectionCard(title: "Frame rate") {
            Picker("Frame rate", selection: Binding(get: { s.frameRate }, set: { v in model.mutate("Frame Rate") { $0.settings.frameRate = v } })) {
                ForEach(FrameRate.all, id: \.self) { Text("\($0.label) fps").tag($0) }
            }.labelsHidden()
        }
        SectionCard(title: "Background & color space") {
            RGBAPicker(title: "Background", value: Binding(get: { s.background }, set: { v in model.mutate("Background", coalescing: "canvas-bg") { $0.settings.background = v } }))
            Picker("Color space", selection: Binding(get: { s.colorSpace }, set: { v in model.mutate("Color Space") { $0.settings.colorSpace = v } })) {
                ForEach(ColorSpaceChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.font(.caption)
        }
    }
}

struct AspectRatioPicker: View {
    let width: Int, height: Int
    var onPick: (Int, Int) -> Void
    static let presets: [(String, Int, Int)] = [("16:9", 1920, 1080), ("9:16", 1080, 1920), ("1:1", 1080, 1080), ("4:5", 1080, 1350), ("4:3", 1440, 1080), ("21:9", 2520, 1080)]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(Self.presets, id: \.0) { p in
                Chip(title: p.0, selected: width * p.2 == height * p.1) { onPick(p.1, p.2) }
            }
        }
    }
}
