import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

struct ExportSheet: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings(width: 1920, height: 1080, frameRate: .f30)
    @State private var shortSide = 1080
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var result: URL?
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Export").font(.title3.weight(.semibold))
            if let progress {
                ExportProgressView(progress: progress) { task?.cancel() }
            } else if let result {
                Label("Export finished", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.audioTrack)
                Text("\(settings.width) × \(settings.height) · \(settings.codec.rawValue) · \(settings.container.rawValue)").font(.caption).foregroundStyle(Palette.text2)
                HStack {
                    #if os(macOS)
                    Button("Save As…") { saving = true }.buttonStyle(.glassProminent).tint(Palette.accent)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }.buttonStyle(.glass)
                    #else
                    ShareLink(item: result) { Label("Share or save", systemImage: "square.and.arrow.up") }.buttonStyle(.glassProminent).tint(Palette.accent)
                    #endif
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.glass)
                }
                .fileMover(isPresented: $saving, file: result) { r in
                    switch r {
                    case .success: dismiss()
                    case let .failure(e): error = e.localizedDescription
                    }
                }
            } else {
                form
            }
            if let error { Text(error).font(.caption).foregroundStyle(Palette.playhead) }
        }
        .padding(Space.l)
        #if os(macOS)
        .frame(minWidth: 340, idealWidth: 420)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.medium, .large])
        .presentationBackground(Palette.panel)
        #endif
        .background(Palette.panel)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(progress != nil)
        .onAppear {
            settings.frameRate = model.project.settings.frameRate
            let d = UserDefaults.standard, preferred = d.integer(forKey: Prefs.exportShortSide)
            apply(short: preferred > 0 ? preferred : min(model.project.settings.width, model.project.settings.height))
            if let c = d.string(forKey: Prefs.exportCodec).flatMap(ExportSettings.Codec.init(rawValue:)), c.isSupported { settings.codec = c }
            if let c = d.string(forKey: Prefs.exportContainer).flatMap(ExportSettings.Container.init(rawValue:)) { settings.container = c }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            ResolutionPicker(selection: Binding(get: { shortSide }, set: apply(short:)))
            Text("\(settings.width) × \(settings.height)").font(.caption.monospacedDigit()).foregroundStyle(Palette.text2)
            row("Frame rate") { Picker("Frame rate", selection: $settings.frameRate) { ForEach(FrameRate.all, id: \.self) { Text("\($0.label) fps").tag($0) } } }
            row("Codec") { Picker("Codec", selection: $settings.codec) { ForEach(ExportSettings.Codec.allCases.filter(\.isSupported)) { Text($0.rawValue).tag($0) } } }
            row("Container") { Picker("Container", selection: $settings.container) { ForEach(ExportSettings.Container.allCases) { Text($0.rawValue).tag($0) } } }
            row("Audio") { Picker("Audio", selection: $settings.audio) { ForEach(ExportSettings.AudioCodec.allCases) { Text($0.rawValue).tag($0) } } }
            if let v = settings.validationError { Text(v).font(.caption).foregroundStyle(Palette.textTrack) }
            Text("Exports render from your original-quality media, whatever the preview quality is set to.").font(.caption2).foregroundStyle(Palette.text2)
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.glass)
                Spacer()
                Button("Export video", action: start).buttonStyle(.glassProminent).tint(Palette.accent).disabled(settings.validationError != nil)
            }
        }
    }

    @ViewBuilder private func row(_ label: String, @ViewBuilder _ picker: () -> some View) -> some View {
        #if os(macOS)
        picker()
        #else
        HStack {
            Text(label)
            Spacer()
            picker().labelsHidden()
        }
        #endif
    }

    private func apply(short: Int) {
        shortSide = short
        let p = model.project.settings, k = Double(short) / Double(min(p.width, p.height))
        settings.width = Int((Double(p.width) * k / 2).rounded()) * 2
        settings.height = Int((Double(p.height) * k / 2).rounded()) * 2
    }

    private func start() {
        error = nil
        progress = 0
        let (p, url, s) = (model.project, model.url, settings)
        let safe = p.name.replacingOccurrences(of: "/", with: "-")
        let out = URL.temporaryDirectory.appending(path: "\(safe.isEmpty ? "Export" : safe).\(s.container.fileExtension)")
        let (stream, cont) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let watcher = Task { for await v in stream where progress != nil { progress = v } }
        task = Task {
            do {
                try await Exporter.export(p, packageURL: url, to: out, settings: s) { cont.yield($0) }
                result = out
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
            cont.finish(); watcher.cancel()
            progress = nil
        }
    }
}

struct ResolutionPicker: View {
    @Binding var selection: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach([(480, "480p"), (720, "720p"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")], id: \.0) { v, name in
                Chip(title: name, selected: selection == v) { selection = v }
            }
        }
    }
}

struct ExportProgressView: View {
    let progress: Double
    var cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: progress).tint(Palette.accent)
            HStack {
                Text(progress, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
                Spacer()
                Button("Cancel export", role: .cancel, action: cancel).buttonStyle(.glass)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
