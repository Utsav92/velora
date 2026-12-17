import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

extension EditorModel {
    private func target() throws -> (clip: Clip, media: MediaItem, file: URL) {
        guard let c = footageTarget, let m = project.media(c.mediaID) else {
            throw RenderError("Add a video or photo to the timeline first.")
        }
        return (c, m, url.appending(path: m.path))
    }
    private func sourceRange(_ c: Clip) -> CMTimeRange { CMTimeRange(start: c.sourceStart, duration: c.sourceDuration) }
    private func localTime(_ c: Clip, source s: Double) -> Double {
        let off = s - c.sourceStart.seconds
        return c.speed.timelineTime(forSourceOffset: max(0, c.reversed ? c.sourceDuration.seconds - off : off))
    }

    func detectScenes() {
        run("Looking for shot changes…") { [self] in
            let t = try target()
            let cuts = try await VideoAnalysis.sceneCuts(t.file, range: sourceRange(t.clip))
            guard !cuts.isEmpty else { throw RenderError("No shot changes were found in this clip.") }
            let times = cuts.map { fps.quantize(t.clip.start + .s(localTime(t.clip, source: $0))) }
            mutate("Scene Markers") { p in p.markers += times.enumerated().map { Marker(time: $0.element, name: "Scene \($0.offset + 1)") } }
        }
    }

    func splitAtMarkers() {
        let times = project.markers.map(\.time).sorted()
        guard !times.isEmpty else { errorMessage = "There are no markers to split at."; return }
        mutate("Split at Markers") { p in
            for t in times {
                let ids = Set(p.tracks.filter { $0.kind == .video && !$0.locked }.flatMap(\.clips).filter { $0.start < t && t < $0.end }.map(\.id))
                if !ids.isEmpty { try? EditCommand.split(ids, at: t).apply(to: &p) }
            }
        }
    }

    func smartReframe() {
        run("Finding people…") { [self] in
            let t = try target()
            guard t.clip.kind == .video, t.media.height > 0 else { throw RenderError("Smart Reframe works on video clips.") }
            let canvas = Double(project.settings.width) / Double(project.settings.height), src = Double(t.media.width) / Double(t.media.height)
            guard src > canvas + 0.01 else { throw RenderError("This clip is already as narrow as the canvas. Set the canvas to 9:16 first.") }
            guard let path = try await VideoAnalysis.reframePath(t.file, range: sourceRange(t.clip), sourceAspect: src, canvasAspect: canvas) else {
                throw RenderError("No face or person was detected in this clip, so there's nothing to follow. You can set Position X by hand in the inspector.")
            }
            let keys = path.map { Keyframe(localTime(t.clip, source: $0.t), $0.x) }
            updateClip(t.clip.id, "Smart Reframe") { c in
                c.transform.fill = true
                c.animations["x"] = KeyframeTrack(keys)
            }
        }
    }

    func stabilize(strength: Double) {
        run("Measuring camera motion…") { [self] in
            let t = try target()
            guard t.clip.kind == .video else { throw RenderError("Stabilization works on video clips.") }
            let s = try await VideoAnalysis.stabilize(t.file, range: sourceRange(t.clip), strength: strength)
            guard !s.offsets.isEmpty else { throw RenderError("Camera motion couldn't be measured in this clip.") }
            let aspect = (Double(t.media.width) / Double(t.media.height)) / (Double(project.settings.width) / Double(project.settings.height))
            let wFrac = min(1, aspect), hFrac = min(1, 1 / aspect)
            updateClip(t.clip.id, "Stabilize") { c in
                c.animations["x"] = KeyframeTrack(s.offsets.map { Keyframe(self.localTime(t.clip, source: $0.t), $0.x * wFrac * s.scale) })
                c.animations["y"] = KeyframeTrack(s.offsets.map { Keyframe(self.localTime(t.clip, source: $0.t), $0.y * hFrac * s.scale) })
                c.animations["scale"] = nil
                c.transform.scale = s.scale
            }
        }
    }

    func autoEnhance() {
        run("Analyzing color…") { [self] in
            let t = try target()
            let g = try await VideoAnalysis.autoEnhance(t.file, range: sourceRange(t.clip), isImage: t.clip.kind == .image)
            updateClip(t.clip.id, "Auto Enhance") { c in
                c.grade.exposure = g.exposure; c.grade.contrast = g.contrast; c.grade.temperature = g.temperature; c.grade.tint = g.tint
            }
        }
    }

    func removeBackground() {
        do {
            let t = try target()
            updateClip(t.clip.id, "Remove Background") { $0.background.mode = .blur }
            selection = [t.clip.id]
        } catch { errorMessage = error.localizedDescription }
    }

    /// `box` is in canvas-normalised coordinates, top-left origin.
    func trackObject(canvasBox box: CGRect) {
        run("Tracking object…") { [self] in
            guard let clip = clipAtPlayhead, clip.kind == .video, let m = project.media(clip.mediaID), m.height > 0 else { throw RenderError("Move the playhead over a video clip first.") }
            let tf = clip.transform(at: playhead)
            guard tf.rotation == 0, !clip.reversed, !tf.flipH, !tf.flipV else { throw RenderError("Tracking works on clips that aren't rotated, flipped or reversed.") }
            let cw = Double(project.settings.width), ch = Double(project.settings.height)
            let fit = tf.fill ? max(cw / Double(m.width), ch / Double(m.height)) : min(cw / Double(m.width), ch / Double(m.height))
            let dw = Double(m.width) * fit * tf.scale / cw, dh = Double(m.height) * fit * tf.scale / ch
            let ox = 0.5 + tf.x - dw / 2, oy = 0.5 + tf.y - dh / 2
            let src = CGRect(x: (box.minX - ox) / dw, y: (box.minY - oy) / dh, width: box.width / dw, height: box.height / dh)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard src.width > 0.01, src.height > 0.01 else { throw RenderError("Draw the box over the video picture.") }
            let start = clip.sourceTime(at: playhead), from = playhead
            let samples = try await VideoAnalysis.track(url.appending(path: m.path), range: CMTimeRange(start: start, end: clip.sourceStart + clip.sourceDuration), box: src)
            guard samples.count > 2, let last = samples.last else { throw RenderError("The object couldn't be tracked. Try a box around something with more contrast.") }
            let endLocal = localTime(clip, source: last.t), startLocal = (from - clip.start).seconds
            var label = Clip(kind: .text, name: "Tracked label", start: from, duration: fps.quantize(.s(max(0.2, endLocal - startLocal))))
            var spec = TextSpec("Label"); spec.size = 0.045; spec.background = RGBA(0.55, 0.36, 0.96, 0.92); spec.shadow = 0
            label.text = spec
            label.animations["x"] = KeyframeTrack(samples.map { Keyframe(localTime(clip, source: $0.t) - startLocal, ox + $0.box.midX * dw - 0.5) })
            label.animations["y"] = KeyframeTrack(samples.map { Keyframe(localTime(clip, source: $0.t) - startLocal, oy + $0.box.minY * dh - 0.5 - 0.05) })
            place(label, named: "Track Object")
            if endLocal < clip.duration.seconds - 0.3 { errorMessage = "Tracking was lost at \(fps.timecode(clip.start + .s(endLocal))). The label ends there." }
        }
    }

    func detectBeats() {
        run("Detecting beats…") { [self] in
            let audio = selectedClip.flatMap { $0.kind == .audio ? $0 : nil } ?? project.tracks.filter { $0.kind == .audio }.flatMap(\.clips).first
            guard let c = audio, let m = project.media(c.mediaID) else { throw RenderError("Add or select a music clip first.") }
            let beats = AudioAnalysis.beats(try await AudioDecoder.decode(url.appending(path: m.path)))
            let lo = c.sourceStart.seconds, hi = lo + c.sourceDuration.seconds
            let times = beats.filter { $0 >= lo && $0 < hi }.map { fps.quantize(c.start + .s(localTime(c, source: $0))) }
            guard !times.isEmpty else { throw RenderError("No clear beats were detected in this audio.") }
            mutate("Beat Markers") { p in p.markers += times.map { Marker(time: $0, name: "Beat") } }
        }
    }

    func duckMusic() {
        run("Listening for speech gaps…") { [self] in
            var voice = project
            for t in voice.tracks.indices where voice.tracks[t].kind == .audio { voice.tracks[t].muted = true }
            let wav = try await Transcription.renderTimelineAudio(voice, packageURL: url)
            defer { try? FileManager.default.removeItem(at: wav) }
            let buf = try await AudioDecoder.decode(wav)
            let quiet = AudioAnalysis.silence(buf, thresholdDB: -34, minDuration: 0.5, padding: 0.1)
            let length = Double(buf.frameLength) / buf.format.sampleRate
            var loud: [ClosedRange<Double>] = [], cursor = 0.0
            for q in quiet {
                if q.lowerBound > cursor + 0.2 { loud.append(cursor...q.lowerBound) }
                cursor = q.upperBound
            }
            if length > cursor + 0.2 { loud.append(cursor...length) }
            guard !loud.isEmpty else { throw RenderError("No sound was found on the video tracks to duck under.") }
            mutate("Duck Music") { p in
                for t in p.tracks.indices where p.tracks[t].kind == .audio && !p.tracks[t].locked {
                    for i in p.tracks[t].clips.indices {
                        let c = p.tracks[t].clips[i]
                        let base = c.audio.volume, s = c.start.seconds
                        var k = KeyframeTrack([Keyframe(0, base)])
                        for r in loud where r.upperBound > s && r.lowerBound < c.end.seconds {
                            let a = max(0, r.lowerBound - s), b = min(c.duration.seconds, r.upperBound - s)
                            k.set(Keyframe(max(0, a - 0.25), base)); k.set(Keyframe(a, base * 0.25))
                            k.set(Keyframe(b, base * 0.25)); k.set(Keyframe(b + 0.4, base))
                        }
                        p.tracks[t].clips[i].animations["volume"] = k
                    }
                }
            }
        }
    }

    func findSilence(threshold: Double, minDuration: Double) async throws -> [CMTimeRange] {
        let wav = try await Transcription.renderTimelineAudio(project, packageURL: url)
        defer { try? FileManager.default.removeItem(at: wav) }
        let ranges = AudioAnalysis.silence(try await AudioDecoder.decode(wav), thresholdDB: threshold, minDuration: minDuration)
        return ranges.map { CMTimeRange(start: fps.quantize(.s($0.lowerBound)), end: fps.quantize(.s($0.upperBound))) }
    }

    func generateCaptions(locale: Locale, style: Captions.Style, allowDownload: Bool) async throws {
        let wav = try await Transcription.renderTimelineAudio(project, packageURL: url)
        defer { try? FileManager.default.removeItem(at: wav) }
        let r = try await Transcription.transcribe(file: wav, locale: locale, allowModelDownload: allowDownload)
        guard !r.words.isEmpty else { throw RenderError("No speech was recognized on the timeline.") }
        mutate("Generate Captions") { p in
            if !p.tracks.contains(where: { $0.kind == .caption }) { p.tracks.insert(Track(kind: .caption, name: "Captions"), at: 0) }
            Transcription.applyCaptions(r.words, style: style, to: &p)
        }
    }

    func makeHighlight(seconds: Double) async throws {
        guard let ti = project.tracks.lastIndex(where: { $0.kind == .video && !$0.clips.isEmpty }) else { throw RenderError("There are no video clips to build a highlight from.") }
        var keep: [CMTimeRange] = []
        let clips = project.tracks[ti].clips.filter { $0.kind == .video }
        let total = clips.reduce(0) { $0 + $1.duration.seconds }
        guard total > seconds else { throw RenderError("The video is already shorter than \(Int(seconds)) seconds.") }
        for c in clips {
            guard let m = project.media(c.mediaID) else { continue }
            let share = seconds * c.duration.seconds / total * c.speed.speed(at: 0)
            let picks = try await VideoAnalysis.highlights(url.appending(path: m.path), range: sourceRange(c), target: share)
            for r in picks {
                let a = localTime(c, source: c.reversed ? r.upperBound : r.lowerBound), b = localTime(c, source: c.reversed ? r.lowerBound : r.upperBound)
                keep.append(CMTimeRange(start: fps.quantize(c.start + .s(a)), end: fps.quantize(c.start + .s(b))))
            }
        }
        keep.sort { $0.start < $1.start }
        guard !keep.isEmpty else { throw RenderError("No usable highlight sections were found.") }
        var cut: [CMTimeRange] = [], cursor = CMTime.zero
        for k in keep {
            if k.start > cursor { cut.append(CMTimeRange(start: cursor, end: k.start)) }
            cursor = max(cursor, k.end)
        }
        if project.duration > cursor { cut.append(CMTimeRange(start: cursor, end: project.duration)) }
        perform(.rippleDeleteRanges(cut))
    }

    func apply(_ action: AssistantAction) async throws {
        switch action {
        case .addCaptions: try await generateCaptions(locale: .current, style: .minimal, allowDownload: false)
        case let .removeSilence(s):
            let r = try await findSilence(threshold: -38, minDuration: s)
            if !r.isEmpty { perform(.rippleDeleteRanges(r)) }
        case let .setAspect(w, h):
            mutate("Change Canvas") { p in
                p.settings.width = w; p.settings.height = h
                for t in p.tracks.indices where p.tracks[t].kind == .video {
                    for i in p.tracks[t].clips.indices { p.tracks[t].clips[i].transform.fill = true }
                }
            }
        case .blackAndWhite, .cinematicGrade:
            let ids = selection
            mutate(action == .blackAndWhite ? "Black and White" : "Cinematic Grade") { p in
                for t in p.tracks.indices where p.tracks[t].kind == .video && !p.tracks[t].locked {
                    for i in p.tracks[t].clips.indices where ids.isEmpty || ids.contains(p.tracks[t].clips[i].id) {
                        if action == .blackAndWhite { p.tracks[t].clips[i].grade.saturation = -1 } else { p.tracks[t].clips[i].grade = FilterLook.cinematic.grade }
                    }
                }
            }
        case let .highlight(s): try await makeHighlight(seconds: s)
        case .duckMusic: duckMusicAfterCurrentJob = true
        }
    }
}

struct AIPanel: View {
    @Bindable var model: EditorModel
    @State private var prompt = ""
    @State private var plan: [AssistantAction]?
    @State private var planSource = ""
    @State private var thinking = false
    @State private var strength = 0.7
    @State private var threshold = -38.0
    @State private var minSilence = 0.8
    @State private var silences: [CMTimeRange]?

    var body: some View {
        SectionCard(title: "Assistant") {
            TextField("Describe an edit…", text: $prompt, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3).onSubmit(ask)
            if let plan {
                if plan.isEmpty {
                    Text("I couldn't match that to an edit I can make. Try “add captions”, “remove silence longer than two seconds”, or “make it vertical”.").font(.caption).foregroundStyle(Palette.text2)
                } else {
                    Text("Proposed by \(planSource). Nothing changes until you apply.").font(.caption2).foregroundStyle(Palette.text2)
                    ForEach(Array(plan.enumerated()), id: \.offset) { i, a in
                        Label(a.summary, systemImage: "\(i + 1).circle").font(.caption).foregroundStyle(Palette.text)
                    }
                    HStack {
                        Button("Apply") { applyPlan(plan) }.buttonStyle(.glassProminent).tint(Palette.accent)
                        Button("Discard") { self.plan = nil }.buttonStyle(.glass)
                    }
                }
            } else {
                Button(thinking ? "Thinking…" : "Propose edits", action: ask).buttonStyle(.glass).disabled(prompt.isEmpty || thinking)
            }
        }
        SectionCard(title: "Analyze clip") {
            Chip(title: "Scene detection → markers") { model.detectScenes() }
            Chip(title: "Split at markers") { model.splitAtMarkers() }
            Chip(title: "Smart reframe") { model.smartReframe() }
            Chip(title: "Auto enhance color") { model.autoEnhance() }
            Chip(title: "Remove background (person)") { model.removeBackground() }
            Chip(title: "Track an object", selected: model.trackingBoxMode) { model.trackingBoxMode.toggle() }
        }
        SectionCard(title: "Stabilization") {
            ParameterSlider("Strength", value: $strength, range: 0...1, reset: 0.7)
            Chip(title: "Stabilize clip") { model.stabilize(strength: strength) }
            Text("Translation only. Hold the compare button in the inspector or use Undo to see the original.").font(.caption2).foregroundStyle(Palette.text2)
        }
        SectionCard(title: "Silence removal") {
            ParameterSlider("Threshold (dBFS)", value: $threshold, range: -60 ... -20, reset: -38)
            ParameterSlider("Minimum length (s)", value: $minSilence, range: 0.3...5, reset: 0.8)
            Chip(title: "Find silent sections") {
                model.run("Listening…") { silences = try await model.findSilence(threshold: threshold, minDuration: minSilence) }
            }
            if let s = silences {
                if s.isEmpty { Text("No sections match these settings.").font(.caption).foregroundStyle(Palette.text2) }
                else {
                    ForEach(Array(s.prefix(12).enumerated()), id: \.offset) { _, r in
                        Button("\(model.fps.timecode(r.start))  →  \(model.fps.timecode(r.end))") { model.seek(to: r.start) }
                            .buttonStyle(.plain).font(.caption.monospaced()).foregroundStyle(Palette.accent2)
                    }
                    Button("Ripple-delete \(s.count) section\(s.count == 1 ? "" : "s")", role: .destructive) {
                        model.perform(.rippleDeleteRanges(s)); silences = nil
                    }.buttonStyle(.glass)
                }
            }
        }
        SectionCard(title: "Highlights") {
            Chip(title: "Make a 30 s highlight cut") { model.run("Scoring footage…") { try await model.makeHighlight(seconds: 30) } }
            Text("Ranks sections by measured motion and exposure. The result is ordinary clips you can edit or undo.").font(.caption2).foregroundStyle(Palette.text2)
        }
    }

    private func ask() {
        guard !prompt.isEmpty, !thinking else { return }
        thinking = true
        let text = prompt
        Task {
            let r = await EditingAssistant.plan(text)
            plan = r.actions; planSource = r.source.rawValue; thinking = false
        }
    }
    private func applyPlan(_ actions: [AssistantAction]) {
        plan = nil; prompt = ""
        model.run("Applying edits…") {
            for a in actions where a != .duckMusic { try await model.apply(a) }
            if actions.contains(.duckMusic) { model.duckMusicAfterCurrentJob = true }
        }
    }
}

struct CaptionsPanel: View {
    @Bindable var model: EditorModel
    @State private var locales: [Locale] = []
    @State private var locale = Locale(identifier: "en_US")
    @State private var style = Captions.Style.minimal
    @State private var needsDownload: String?
    @State private var find = ""
    @State private var replace = ""
    @State private var exportDoc: TextDocument?
    @State private var exportName = "captions.srt"

    var body: some View {
        let track = model.project.tracks.first { $0.kind == .caption }
        SectionCard(title: "Auto captions") {
            Picker("Language", selection: $locale) {
                if !locales.contains(locale) { Text(locale.identifier).tag(locale) }
                ForEach(locales, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier).tag($0) }
            }.font(.caption)
            Picker("Style", selection: $style) {
                ForEach(Captions.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.font(.caption)
            Chip(title: "Generate captions") { generate(download: false) }
            Text("Transcribed on this device. Your audio is not uploaded.").font(.caption2).foregroundStyle(Palette.text2)
        }
        .task { locales = await Transcription.supportedLocales() }
        .alert("Download speech model?", isPresented: Binding(get: { needsDownload != nil }, set: { if !$0 { needsDownload = nil } })) {
            Button("Download") { generate(download: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(needsDownload ?? "") }
        if let track, !track.clips.isEmpty {
            SectionCard(title: "Cues (\(track.clips.count))") {
                HStack {
                    TextField("Find", text: $find).textFieldStyle(.roundedBorder)
                    TextField("Replace", text: $replace).textFieldStyle(.roundedBorder)
                    Button("All") {
                        let (f, r, id) = (find, replace, track.id)
                        model.mutate("Replace in Captions") { p in
                            guard !f.isEmpty, let t = p.tracks.firstIndex(where: { $0.id == id }) else { return }
                            for i in p.tracks[t].clips.indices {
                                guard let old = p.tracks[t].clips[i].text?.string else { continue }
                                p.tracks[t].clips[i].text?.string = old.replacingOccurrences(of: f, with: r, options: .caseInsensitive)
                            }
                        }
                    }.disabled(find.isEmpty)
                }.font(.caption)
                LazyVStack(spacing: 6) {
                    ForEach(track.clips) { c in CaptionEditor(model: model, clip: c, next: track.clips.first { $0.start >= c.end }) }
                }
            }
            SectionCard(title: "Export") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]) {
                    Chip(title: "SRT") { save(Captions.srt(model.project), "srt") }
                    Chip(title: "WebVTT") { save(Captions.webVTT(model.project), "vtt") }
                    Chip(title: "Text") { save(Captions.transcript(model.project), "txt") }
                }
                Text("Visible captions are burned into video exports. Hide the caption track to export without them.").font(.caption2).foregroundStyle(Palette.text2)
            }
            .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }), document: exportDoc, contentType: .plainText, defaultFilename: exportName) { r in
                if case let .failure(e) = r { model.errorMessage = e.localizedDescription }
            }
        }
    }
    private func save(_ text: String, _ ext: String) {
        exportName = "\(model.project.name).\(ext)"
        exportDoc = TextDocument(text: text)
    }
    private func generate(download: Bool) {
        let (l, s) = (locale, style)
        model.run("Transcribing on device…") {
            do { try await model.generateCaptions(locale: l, style: s, allowDownload: download) }
            catch let e as TranscriptionError {
                if case .modelDownloadRequired = e { needsDownload = e.localizedDescription } else { throw e }
            }
        }
    }
}

struct CaptionEditor: View {
    let model: EditorModel
    let clip: Clip
    let next: Clip?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(model.fps.timecode(clip.start)) { model.selection = [clip.id]; model.seek(to: clip.start) }
                    .buttonStyle(.plain).font(.caption2.monospaced()).foregroundStyle(Palette.accent2)
                Spacer()
                Button("Split") { model.perform(.split([clip.id], at: model.playhead)) }
                    .disabled(!(clip.start < model.playhead && model.playhead < clip.end))
                Button("Merge ↓") {
                    guard let n = next else { return }
                    let (a, b) = (clip, n)
                    model.mutate("Merge Captions") { p in
                        guard let l = p.location(of: a.id) else { return }
                        var m = a
                        m.duration = b.end - a.start
                        m.text?.string += " " + (b.text?.string ?? "")
                        let shift = (b.start - a.start).seconds
                        m.text?.words += (b.text?.words ?? []).map { CaptionWord($0.text, $0.start + shift, $0.end + shift) }
                        p.tracks[l.track].clips[l.clip] = m
                        p.tracks[l.track].clips.removeAll { $0.id == b.id }
                    }
                }.disabled(next == nil)
            }
            .font(.caption2).controlSize(.small)
            TextField("Caption", text: Binding(get: { clip.text?.string ?? "" }, set: { v in model.updateClip(clip.id, "Edit Caption", coalescing: "cap-\(clip.id)") { $0.text?.string = v } }), axis: .vertical)
                .textFieldStyle(.roundedBorder).font(.caption)
        }
    }
}

struct TextDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
