import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

enum AppSection: String, CaseIterable, Identifiable {
    case home = "Home", projects = "Projects", templates = "Templates", assets = "Assets", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: "house"
        case .projects: "film.stack"
        case .templates: "rectangle.3.group"
        case .assets: "tray.full"
        case .settings: "gearshape"
        }
    }
}

@MainActor @Observable
final class AppModel {
    let repository: any ProjectRepository
    var projects: [ProjectSummary] = []
    var editor: EditorModel?
    var section: AppSection = .home
    var errorMessage: String?
    var busy: String?
    var showNewProject = false

    init(repository: any ProjectRepository = FileProjectRepository()) { self.repository = repository }

    func refresh() async { projects = await repository.list() }
    func open(_ url: URL) {
        Task {
            do { editor = EditorModel(url: url, project: try await repository.load(url), repository: repository) }
            catch { errorMessage = "This project couldn't be opened. \(error.localizedDescription)" }
        }
    }
    func create(_ project: Project, importing files: [URL] = [], then: @escaping @MainActor (EditorModel) -> Void = { _ in }) {
        Task {
            do {
                let url = try await repository.create(project)
                let e = EditorModel(url: url, project: project, repository: repository)
                editor = e
                if !files.isEmpty { e.importFiles(files) }
                then(e)
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func create(template: BuiltinTemplate) {
        guard busy == nil else { return }
        busy = "Opening \(template.rawValue)…"
        let repo = repository
        Task {
            defer { busy = nil }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try await template.make(in: repo) }.value
                open(url)
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func closeEditor() {
        let saving = editor?.close()
        editor = nil
        Task {
            await saving?.value
            await refresh()
        }
    }
    func openDemo() {
        busy = "Creating demo footage…"
        Task {
            defer { busy = nil }
            do {
                let url = try await DemoProject.make(in: repository)
                open(url)
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func perform(_ work: @escaping @Sendable (any ProjectRepository) async throws -> Void) {
        let r = repository
        Task {
            do { try await work(r) } catch { errorMessage = error.localizedDescription }
            await refresh()
        }
    }
}

public struct VeloraRootView: View {
    @State private var app = AppModel()
    @AppStorage("velora.onboarded") private var onboarded = false
    public init() {}
    public var body: some View {
        Group {
            if !onboarded {
                OnboardingView { action in
                    onboarded = true
                    switch action {
                    case .newProject: app.showNewProject = true
                    case .templates: app.section = .templates
                    case .demo: app.openDemo()
                    case .importMedia: app.section = .home
                    }
                }
            } else if let editor = app.editor {
                EditorView(model: editor) { app.closeEditor() }
            } else {
                MainShell(app: app)
            }
        }
        .background(Palette.background)
        .preferredColorScheme(.dark)
        .tint(Palette.accent)
        .overlay { if let b = app.busy { LoadingOverlay(label: b) } }
        .alert("VELORA", isPresented: Binding(get: { app.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(app.errorMessage ?? "") }
        #if os(macOS)
        .frame(minWidth: 1000, minHeight: 660)
        #endif
    }
}

struct MainShell: View {
    @Bindable var app: AppModel
    var body: some View {
        TabView(selection: $app.section) {
            ForEach(AppSection.allCases) { s in
                Tab(s.rawValue, systemImage: s.icon, value: s) {
                    Group {
                        switch s {
                        case .home: HomeView(app: app)
                        case .projects: ProjectsView(app: app)
                        case .templates: TemplatesView(app: app)
                        case .assets: AssetsView(app: app)
                        case .settings: SettingsView()
                        }
                    }
                    .background(Palette.background)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .task { await app.refresh() }
        .sheet(isPresented: $app.showNewProject) { NewProjectSheet(app: app) }
    }
}

// MARK: Onboarding

enum OnboardingAction { case newProject, importMedia, templates, demo }

struct OnboardingView: View {
    var finish: (OnboardingAction) -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let pages: [(icon: String, title: String, lines: [String])] = [
        ("", "Create beyond the frame.", ["A professional multitrack video editor for iPhone, iPad and Mac."]),
        ("square.stack.3d.up", "Professional editing", ["Stack video, audio, text and effects on as many tracks as you need.", "29 Metal transitions on any cut with spare footage.", "Color wheels, curves, LUTs and video scopes."]),
        ("wand.and.stars", "AI editing", ["Remove or blur the background behind people.", "Generate captions with word-level timing.", "Find scenes, silence and beats, and track objects."]),
        ("lock.shield", "Private by design", ["Your media is processed on this device.", "Projects are stored locally, and originals are never modified.", "Microphone access is requested only when you record a voiceover.", "Speech recognition runs on device. A language model may need a one-time download, and we ask first."]),
        ("play.rectangle", "Start creating", []),
    ]
    var body: some View {
        VStack(spacing: Space.l) {
            Spacer()
            let p = pages[page]
            Group {
                if page == 0 {
                    VStack(spacing: Space.l) {
                        PhaseAnimator(reduceMotion ? [1.0] : [0.94, 1.04]) { s in VeloraLogo(size: 128).scaleEffect(s) } animation: { _ in .easeInOut(duration: 2.4) }
                        Wordmark(size: 26)
                    }
                } else {
                    Image(systemName: p.icon).font(.system(size: 64, weight: .ultraLight)).foregroundStyle(Palette.accent).symbolEffect(.breathe, isActive: !reduceMotion)
                }
            }
            .frame(minHeight: 180)
            Text(p.title).font(.system(.largeTitle, weight: .semibold)).foregroundStyle(Palette.text).multilineTextAlignment(.center)
            VStack(spacing: Space.s) {
                ForEach(p.lines, id: \.self) { Text($0).font(.body).foregroundStyle(Palette.text2).multilineTextAlignment(.center) }
            }
            .frame(maxWidth: 520)
            if page == 4 {
                VStack(spacing: 12) {
                    big("New Project", "plus") { finish(.newProject) }
                    big("Import Media", "square.and.arrow.down") { finish(.importMedia) }
                    big("Explore Templates", "rectangle.3.group") { finish(.templates) }
                    big("Open Demo Project", "sparkles.tv") { finish(.demo) }
                }
                .frame(maxWidth: 300)
            }
            Spacer()
            HStack(spacing: Space.s) {
                ForEach(pages.indices, id: \.self) { i in Capsule().fill(i == page ? Palette.accent : Palette.divider).frame(width: i == page ? 22 : 8, height: 8) }
            }
            .accessibilityElement().accessibilityLabel("Page \(page + 1) of \(pages.count)")
            if page < 4 {
                Button(page == 0 ? "Get Started" : "Continue") {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.45)) { page += 1 }
                }
                .buttonStyle(.glassProminent).controlSize(.large).tint(Palette.accent)
            }
            Spacer().frame(height: Space.l)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
    func big(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 32) }.buttonStyle(.glass).controlSize(.large)
    }
}

// MARK: Home & projects

struct HomeView: View {
    @Bindable var app: AppModel
    @State private var importing = false
    @State private var search = ""
    #if os(iOS)
    @State private var recording = false
    #endif
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    HStack(spacing: 12) {
                        VeloraLogo(size: 34)
                        Wordmark(size: 22)
                        Spacer()
                        Button { app.section = .settings } label: { Image(systemName: "gearshape").frame(width: 32, height: 32) }.buttonStyle(.glass).accessibilityLabel("Settings")
                    }
                    HomeHero()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        action("New Project", "plus", primary: true) { app.showNewProject = true }
                        action("Import Video", "square.and.arrow.down") { importing = true }
                        #if os(iOS)
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            action("Record Video", "video") { recording = true }
                        }
                        #endif
                        action("Open Demo", "sparkles.tv") { app.openDemo() }
                    }
                    header("Recent projects")
                    let shown = search.isEmpty ? Array(app.projects.prefix(8)) : app.projects.filter { $0.project.name.localizedCaseInsensitiveContains(search) }
                    if shown.isEmpty {
                        EmptyStateView(icon: "film.stack", title: search.isEmpty ? "Your first cut starts here" : "No matching projects",
                                       message: search.isEmpty ? "Create a project, import a video, or open the demo to explore the editor." : "Try a different name.",
                                       actionTitle: search.isEmpty ? "New Project" : nil) { app.showNewProject = true }
                    } else {
                        ProjectGrid(app: app, items: shown)
                    }
                    header("Quick AI tools")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
                        ForEach(["Remove Background", "Auto Captions", "Enhance Video", "Remove Silence", "Smart Reframe", "Scene Detection"], id: \.self) { t in
                            Chip(title: t) { importing = true }
                        }
                    }
                    Text("Pick a video to start. These tools are in the editor under AI Tools and Captions.").font(.caption).foregroundStyle(Palette.text2)
                }
                .padding(Space.l)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            .background { HomeBackground().ignoresSafeArea() }
            .searchable(text: $search, prompt: "Search projects")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video, .image, .audio], allowsMultipleSelection: true) { r in
                if case let .success(urls) = r, let first = urls.first {
                    app.create(Project(name: first.deletingPathExtension().lastPathComponent, settings: Prefs.newProject), importing: urls)
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $recording) {
                CameraCapture { url in
                    recording = false
                    if let url { app.create(Project(name: "Recording \(Date().formatted(date: .abbreviated, time: .shortened))"), importing: [url]) }
                }.ignoresSafeArea()
            }
            #endif
        }
    }
    func header(_ s: String) -> some View { Text(s).font(.title3.weight(.semibold)).foregroundStyle(Palette.text) }
    func action(_ title: String, _ icon: String, primary: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .padding(14)
            .background(primary ? Palette.accent.opacity(0.9) : Palette.panel, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.divider.opacity(primary ? 0 : 0.8)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Palette.text)
    }
}

#if os(iOS)
struct CameraCapture: UIViewControllerRepresentable {
    var done: (URL?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.mediaTypes = [UTType.movie.identifier]
        c.videoQuality = .typeHigh
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (URL?) -> Void
        init(_ done: @escaping (URL?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { done(info[.mediaURL] as? URL) }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
#endif

struct ProjectGrid: View {
    let app: AppModel
    let items: [ProjectSummary]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: Space.m)], spacing: Space.m) {
            ForEach(items) { ProjectCard(app: app, item: $0) }
        }
    }
}

struct ProjectCard: View {
    let app: AppModel
    let item: ProjectSummary
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""
    @State private var poster: CGImage?
    var body: some View {
        let p = item.project
        Button { app.open(item.url) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Palette.elevated
                    if let poster { Image(decorative: poster, scale: 1).resizable().scaledToFill() }
                    else { Image(systemName: "film").font(.largeTitle).foregroundStyle(Palette.text2) }
                }
                .frame(height: 132).frame(maxWidth: .infinity).clipped()
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text("\(p.modified.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(Palette.text2)
                    Text("\(duration(p.duration.seconds)) · \(p.settings.width)×\(p.settings.height) · \(ratio(p.settings)) · \(item.bytes.formatted(.byteCount(style: .file)))")
                        .font(.caption2.monospacedDigit()).foregroundStyle(Palette.text2).lineLimit(1)
                }
                .padding(12)
            }
            .background(Palette.panel)
            .clipShape(.rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.divider.opacity(0.7)))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename…") { name = p.name; renaming = true }
            Button("Duplicate") { let u = item.url; app.perform { try await $0.duplicate(u) } }
            Button("Save as Template") { let pr = p; app.perform { _ in try TemplateStore.save(pr) } }
            Divider()
            Button("Delete…", role: .destructive) { deleting = true }
        }
        .alert("Rename project", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let (u, n) = (item.url, name)
                app.perform { r in var x = try await r.load(u); x.name = n; try await r.save(x, to: u) }
            }
        }
        .confirmationDialog("Delete “\(p.name)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) { let u = item.url; app.perform { try await $0.delete(u) } }
        } message: { Text("The project and VELORA's copies of its media will be deleted. Your original files are not affected.") }
        .task(id: "\(p.modified)-\(item.bytes)") {
            if let src = CGImageSourceCreateWithURL(item.thumbnailURL as CFURL, nil) { poster = CGImageSourceCreateImageAtIndex(src, 0, nil) }
        }
    }
    func duration(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
    func ratio(_ s: ProjectSettings) -> String {
        AspectRatioPicker.presets.first { s.width * $0.2 == s.height * $0.1 }?.0 ?? "Custom"
    }
}

struct ProjectsView: View {
    @Bindable var app: AppModel
    var body: some View {
        NavigationStack {
            ScrollView {
                if app.projects.isEmpty {
                    EmptyStateView(icon: "film.stack", title: "No projects yet", message: "Projects you create appear here and autosave as you edit.", actionTitle: "New Project") { app.showNewProject = true }
                        .padding(.top, 80)
                } else {
                    ProjectGrid(app: app, items: app.projects).padding(Space.l)
                }
            }
            .background(Palette.background)
            .navigationTitle("Projects")
            .toolbar { Button { app.showNewProject = true } label: { Label("New Project", systemImage: "plus") } }
        }
    }
}

struct NewProjectSheet: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Untitled"
    @State private var s = Prefs.newProject
    var body: some View {
        NavigationStack {
            Form {
                TextField("Project name", text: $name)
                Section("Canvas") {
                    AspectRatioPicker(width: s.width, height: s.height) { w, h in s.width = w; s.height = h }
                    Menu("Resolution preset") {
                        ForEach([480, 720, 1080, 1440, 2160], id: \.self) { short in
                            Button(short == 2160 ? "4K (2160p)" : "\(short)p") {
                                let k = Double(short) / Double(min(s.width, s.height))
                                s.width = Int((Double(s.width) * k / 2).rounded()) * 2; s.height = Int((Double(s.height) * k / 2).rounded()) * 2
                            }
                        }
                    }
                    TextField("Width", value: $s.width, format: .number.grouping(.never))
                    TextField("Height", value: $s.height, format: .number.grouping(.never))
                    Picker("Frame rate", selection: $s.frameRate) { ForEach(FrameRate.all, id: \.self) { Text("\($0.label) fps").tag($0) } }
                }
                Section("Color and audio") {
                    RGBAPicker(title: "Background", value: $s.background)
                    Picker("Color space", selection: $s.colorSpace) { ForEach(ColorSpaceChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Picker("Audio sample rate", selection: $s.sampleRate) { Text("44.1 kHz").tag(44100); Text("48 kHz").tag(48000) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Project")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        var settings = s
                        settings.width = min(8192, max(16, s.width / 2 * 2)); settings.height = min(8192, max(16, s.height / 2 * 2))
                        app.create(Project(name: name.isEmpty ? "Untitled" : name, settings: settings))
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 540)
        #endif
        .preferredColorScheme(.dark)
    }
}

// MARK: Templates, assets, settings

struct TemplatesView: View {
    let app: AppModel
    @State private var saved: [TemplateStore.Entry] = []
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    Text("Pick a template. It opens with sample photos; select one and use Edit → Replace media to put in your own photo or video.").font(.subheadline).foregroundStyle(Palette.text2)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 12)], spacing: 12) {
                        ForEach(BuiltinTemplate.allCases, id: \.self) { t in
                            TemplateCard(template: t) { app.create(template: t) }
                        }
                    }
                    if !saved.isEmpty {
                        Text("My templates").font(.title3.weight(.semibold))
                        ForEach(saved) { e in
                            HStack {
                                Text(e.project.name)
                                Spacer()
                                Button("Use") { var p = e.project; p.id = UUID(); app.create(p) }.buttonStyle(.glass)
                            }
                            .padding(12).background(Palette.panel, in: .rect(cornerRadius: 12))
                        }
                    }
                }
                .padding(Space.l)
            }
            .background(Palette.background)
            .navigationTitle("Templates")
            .onAppear { saved = TemplateStore.list() }
        }
    }
}

struct AssetsView: View {
    let app: AppModel
    var body: some View {
        NavigationStack {
            let items = app.projects.flatMap { s in s.project.media.map { (s, $0) } }
            ScrollView {
                if items.isEmpty {
                    EmptyStateView(icon: "tray", title: "No media yet", message: "Video, photos and audio you import into any project are listed here.").padding(.top, 80)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        ForEach(items, id: \.1.id) { s, m in
                            VStack(alignment: .leading, spacing: 6) {
                                MediaThumbnail(url: s.url.appending(path: m.path), item: m).frame(height: 100)
                                Text(m.name).font(.caption).foregroundStyle(Palette.text).lineLimit(1)
                                Text("\(s.project.name) · \(m.bytes.formatted(.byteCount(style: .file)))").font(.caption2).foregroundStyle(Palette.text2).lineLimit(1)
                            }
                            .padding(10).background(Palette.panel, in: .rect(cornerRadius: 12))
                        }
                    }
                    .padding(Space.l)
                }
            }
            .background(Palette.background)
            .navigationTitle("Assets")
        }
    }
}

struct HomeHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        SwiftUI.TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { ctx in
            let t = Float(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)) * 0.35
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.5 + 0.22 * sin(t), 0.5 + 0.22 * cos(t * 0.8)], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                Color(hex: 0x312E81), Color(hex: 0x6D28D9), Color(hex: 0x0EA5E9),
                Color(hex: 0x7C3AED), Color(hex: 0xDB2777), Color(hex: 0x6366F1),
                Color(hex: 0x1E1B4B), Color(hex: 0x9333EA), Color(hex: 0xF97316),
            ])
        }
        .frame(height: 176)
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Create beyond the frame.").font(.system(.title2, weight: .bold))
                Text("\(EffectLibrary.all.count) effects · Animation · 3D titles · Music and sound").font(.footnote).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.clear, in: .rect(cornerRadius: 18))
            .padding(10)
        }
        .clipShape(.rect(cornerRadius: 26))
    }
}

struct TemplateCard: View {
    let template: BuiltinTemplate
    var action: () -> Void
    @State private var image: CGImage?
    var body: some View {
        Button(action: action) {
            Color.clear.aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    ZStack {
                        Palette.elevated
                        if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().transition(.opacity) }
                    }
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom).frame(height: 70)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(template.rawValue).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Text("\(AspectRatioPicker.presets.first { template.size.0 * $0.2 == template.size.1 * $0.1 }?.0 ?? "") · \(template.transition.rawValue)").font(.caption2).opacity(0.8).lineLimit(1)
                    }
                    .foregroundStyle(.white).padding(10)
                }
                .clipShape(.rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.1)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(template.rawValue)
        .accessibilityAddTraits(.isButton)
        .task {
            let t = template
            let img = await Task.detached(priority: .userInitiated) { t.picture(0, longSide: 480) }.value
            withAnimation(.easeOut(duration: 0.2)) { image = img }
        }
    }
}

/// Slow aurora behind the home page. Paused when the app is inactive or Reduce Motion is on.
struct HomeBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            Palette.background
            if !reduceTransparency {
                SwiftUI.TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || phase != .active)) { ctx in
                    let t = Float(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)) * 0.22
                    MeshGradient(width: 3, height: 4, points: [
                        [0, 0], [0.5 + 0.2 * sin(t * 0.7), 0], [1, 0],
                        [0, 0.33 + 0.09 * sin(t)], [0.5 + 0.28 * cos(t * 0.9), 0.33 + 0.12 * sin(t * 1.1)], [1, 0.33 + 0.09 * cos(t * 0.8)],
                        [0, 0.66 + 0.09 * cos(t * 1.2)], [0.5 + 0.28 * sin(t * 0.6), 0.66 + 0.12 * cos(t * 0.75)], [1, 0.66 + 0.09 * sin(t * 0.95)],
                        [0, 1], [0.5 + 0.2 * cos(t * 0.65), 1], [1, 1],
                    ], colors: [
                        Color(hex: 0x1E1B4B), Color(hex: 0x5B21B6), Color(hex: 0x0C4A6E),
                        Color(hex: 0x6D28D9), Color(hex: 0x9D174D), Color(hex: 0x0369A1),
                        Color(hex: 0x172554), Color(hex: 0x7E22CE), Color(hex: 0xBE185D),
                        Color(hex: 0x090A0F), Color(hex: 0x1E1B4B), Color(hex: 0x090A0F),
                    ])
                }
                .opacity(0.55)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
