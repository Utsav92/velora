import SwiftUI
import VeloraCore
import VeloraEngine

/// User preferences. Every key here is read somewhere in the app.
enum Prefs {
    static let aspect = "velora.pref.aspect", frameRate = "velora.pref.frameRate"
    static let photoSeconds = "velora.pref.photoSeconds", transitionSeconds = "velora.pref.transitionSeconds"
    static let snapping = "velora.pref.snapping", guides = "velora.pref.guides", previewScale = "velora.pref.previewScale"
    static let autoplayAnimations = "velora.pref.autoplayAnimations"
    static let exportShortSide = "velora.pref.exportShortSide", exportCodec = "velora.pref.exportCodec", exportContainer = "velora.pref.exportContainer"
    static let all = [aspect, frameRate, photoSeconds, transitionSeconds, snapping, guides, previewScale, autoplayAnimations, exportShortSide, exportCodec, exportContainer]

    private static var d: UserDefaults { .standard }
    static func double(_ key: String, _ fallback: Double) -> Double { d.object(forKey: key) as? Double ?? fallback }
    static func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
    static var newProject: ProjectSettings {
        var s = ProjectSettings()
        if let p = AspectRatioPicker.presets.first(where: { $0.0 == d.string(forKey: aspect) }) { s.width = p.1; s.height = p.2 }
        if let r = FrameRate.all.first(where: { $0.label == d.string(forKey: frameRate) }) { s.frameRate = r }
        return s
    }
}

struct SettingsView: View {
    @AppStorage("velora.onboarded") private var onboarded = true
    @AppStorage(Prefs.aspect) private var aspect = "16:9"
    @AppStorage(Prefs.frameRate) private var frameRate = "30"
    @AppStorage(Prefs.photoSeconds) private var photoSeconds = 4.0
    @AppStorage(Prefs.transitionSeconds) private var transitionSeconds = 0.8
    @AppStorage(Prefs.snapping) private var snapping = true
    @AppStorage(Prefs.guides) private var guides = false
    @AppStorage(Prefs.previewScale) private var previewScale = 0.5
    @AppStorage(Prefs.autoplayAnimations) private var autoplay = true
    @AppStorage(Prefs.exportShortSide) private var exportShortSide = 0
    @AppStorage(Prefs.exportCodec) private var exportCodec = ""
    @AppStorage(Prefs.exportContainer) private var exportContainer = ""
    @State private var storage: String?
    @State private var confirmingReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section("New projects") {
                    Picker(selection: $aspect) {
                        ForEach(AspectRatioPicker.presets, id: \.0) { Text($0.0).tag($0.0) }
                    } label: { Label("Aspect ratio", systemImage: "aspectratio") }
                    Picker(selection: $frameRate) {
                        ForEach(FrameRate.all, id: \.self) { Text("\($0.label) fps").tag($0.label) }
                    } label: { Label("Frame rate", systemImage: "speedometer") }
                }
                Section("Editing") {
                    Stepper(value: $photoSeconds, in: 1...15, step: 0.5) {
                        LabeledContent { Text(String(format: "%.1f s", photoSeconds)) } label: { Label("Photo duration", systemImage: "photo") }
                    }
                    Stepper(value: $transitionSeconds, in: 0.2...2, step: 0.1) {
                        LabeledContent { Text(String(format: "%.1f s", transitionSeconds)) } label: { Label("Transition length", systemImage: "square.on.square.intersection.dashed") }
                    }
                    Toggle(isOn: $snapping) { Label("Snap clips on the timeline", systemImage: "rectangle.righthalf.inset.filled.arrow.right") }
                    Toggle(isOn: $autoplay) { Label("Play animations when applied", systemImage: "play.circle") }
                }
                Section {
                    Picker(selection: $previewScale) {
                        Text("Quarter (fastest)").tag(0.25); Text("Half").tag(0.5); Text("Full (sharpest)").tag(1.0)
                    } label: { Label("Preview quality", systemImage: "gauge.with.dots.needle.50percent") }
                    Toggle(isOn: $guides) { Label("Safe-area guides", systemImage: "squareshape.split.2x2.dotted") }
                } header: { Text("Preview") } footer: { Text("Preview quality doesn't change the quality of your exported video.") }
                Section("Export defaults") {
                    Picker(selection: $exportShortSide) {
                        Text("Same as project").tag(0)
                        Text("480p").tag(480); Text("720p").tag(720); Text("1080p").tag(1080); Text("1440p").tag(1440); Text("4K").tag(2160)
                    } label: { Label("Resolution", systemImage: "4k.tv") }
                    Picker(selection: $exportCodec) {
                        Text("Automatic").tag("")
                        ForEach(ExportSettings.Codec.allCases.filter(\.isSupported)) { Text($0.rawValue).tag($0.rawValue) }
                    } label: { Label("Codec", systemImage: "film") }
                    Picker(selection: $exportContainer) {
                        Text("Automatic").tag("")
                        ForEach(ExportSettings.Container.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    } label: { Label("File type", systemImage: "doc") }
                }
                Section("Storage") {
                    LabeledContent { Text(storage ?? "Calculating…") } label: { Label("Projects and media", systemImage: "internaldrive") }
                    #if os(macOS)
                    Button {
                        let u = URL.applicationSupportDirectory.appending(path: "Velora/Projects")
                        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(u)
                    } label: { Label("Show projects in Finder", systemImage: "folder") }
                    #endif
                }
                #if os(macOS)
                Section("Keyboard shortcuts") {
                    LabeledContent("Play or pause", value: "Space")
                    LabeledContent("Previous / next frame", value: "← →")
                    LabeledContent("Split at playhead", value: "S")
                    LabeledContent("Delete selected clip", value: "Delete")
                }
                #endif
                Section("Privacy") {
                    Text("Editing, analysis, segmentation and transcription run on this device. VELORA has no analytics and makes no network requests of its own.")
                    Text("The only download it can trigger is an Apple speech model for captions, and it asks first.")
                    #if os(iOS)
                    Link(destination: URL(string: UIApplication.openSettingsURLString)!) { Label("Microphone and Photos access", systemImage: "hand.raised") }
                    #endif
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    LabeledContent("Effects", value: "\(EffectLibrary.all.count)")
                    LabeledContent("Templates", value: "\(BuiltinTemplate.allCases.count)")
                    Button { onboarded = false } label: { Label("Show onboarding again", systemImage: "sparkles") }
                    Button(role: .destructive) { confirmingReset = true } label: { Label("Reset settings", systemImage: "arrow.counterclockwise") }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .confirmationDialog("Put all settings back to their defaults?", isPresented: $confirmingReset, titleVisibility: .visible) {
                Button("Reset settings", role: .destructive) {
                    aspect = "16:9"; frameRate = "30"; photoSeconds = 4; transitionSeconds = 0.8; snapping = true; guides = false
                    previewScale = 0.5; autoplay = true; exportShortSide = 0; exportCodec = ""; exportContainer = ""
                }
            } message: { Text("Your projects and media are not affected.") }
            .task {
                let root = URL.applicationSupportDirectory.appending(path: "Velora/Projects")
                let bytes = await Task.detached(priority: .utility) {
                    var total: Int64 = 0
                    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
                    while let u = e?.nextObject() as? URL { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                    return total
                }.value
                storage = bytes.formatted(.byteCount(style: .file))
            }
        }
    }
}
