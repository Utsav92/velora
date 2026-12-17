import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeloraCore
import VeloraEngine

/// Async thumbnails and waveforms, cached per media item and zoom bucket.
actor Thumbnailer {
    static let shared = Thumbnailer()
    private var images: [String: CGImage] = [:]
    private var order: [String] = []
    private var waves: [UUID: Task<Waveform, Error>] = [:]

    func image(_ url: URL, kind: MediaKind, at seconds: Double, bucket: Double) async -> CGImage? {
        let t = (seconds / bucket).rounded() * bucket
        let key = "\(url.path)|\(t)"
        if let i = images[key] { return i }
        if Task.isCancelled { return nil }
        var result: CGImage?
        if kind == .image {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                result = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary)
            }
        } else {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: 240, height: 240)
            g.requestedTimeToleranceBefore = .s(bucket / 2); g.requestedTimeToleranceAfter = .s(bucket / 2)
            result = try? await g.image(at: .s(t)).image
        }
        if let result {
            images[key] = result; order.append(key)
            while order.count > 600 { images[order.removeFirst()] = nil }
        }
        return result
    }

    func waveform(_ url: URL, id: UUID) async -> Waveform? {
        if let t = waves[id] { return try? await t.value }
        let t = Task.detached(priority: .utility) { Waveform.make(try await AudioDecoder.decode(url, sampleRate: 16000)) }
        waves[id] = t
        do { return try await t.value } catch { waves[id] = nil; return nil }
    }

    func writePoster(for p: Project, package: URL) async {
        guard p.duration > .zero, let built = try? await CompositionBuilder.build(p, packageURL: package, renderScale: 0.25) else { return }
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition
        guard let img = try? await g.image(at: min(.s(1), CMTimeMultiplyByRatio(p.duration, multiplier: 1, divisor: 3))).image,
              let dest = CGImageDestinationCreateWithURL(package.appending(path: "thumb.jpg") as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}

struct TimelineView: View {
    @Bindable var model: EditorModel
    @State private var viewport = CGRect(x: 0, y: 0, width: 1200, height: 400)
    @State private var zoomStart: Double?
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var fitted = false
    @State private var availableWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    static let rulerHeight: CGFloat = 26
    #if os(macOS)
    static let headerWidth: CGFloat = 148
    #else
    static let headerWidth: CGFloat = 112
    #endif

    var body: some View {
        let scale = TimelineScale(pointsPerSecond: model.pointsPerSecond)
        let width = max(viewport.width, scale.x(model.project.duration) + 400)
        VStack(spacing: 0) {
            controls
            Divider().overlay(Palette.divider)
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 2) {
                        Color.clear.frame(height: Self.rulerHeight)
                        ForEach(model.displayTracks) { TrackHeader(model: model, track: $0) }
                    }
                    .frame(width: Self.headerWidth)
                    .background(Palette.secondary)
                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 2) {
                                TimelineRuler(model: model, viewport: viewport).frame(width: width, height: Self.rulerHeight)
                                ForEach(model.displayTracks) { track in
                                    TrackLane(model: model, track: track, viewport: viewport).frame(width: width, height: track.height, alignment: .topLeading)
                                }
                            }
                            PlayheadView(model: model)
                        }
                        .frame(minHeight: 120, alignment: .top)
                    }
                    .scrollPosition($scrollPosition)
                    .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, r in viewport = r }
                }
            }
            .gesture(MagnifyGesture()
                .onChanged { v in
                    let base = zoomStart ?? model.pointsPerSecond
                    zoomStart = base
                    model.pointsPerSecond = min(600, max(8, base * v.magnification))
                }
                .onEnded { _ in zoomStart = nil })
            .overlay(alignment: .bottomTrailing) { addButton }
            scrollBar
        }
        .background(Palette.background)
        .onChange(of: model.playhead) { followPlayhead() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0; fitOnce() }
        .onChange(of: model.videoTracksFirst) { fitOnce() }
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, selectionBehavior: .ordered, matching: .any(of: [.videos, .images]))
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.movie, .video, .audio, .image, .gif], allowsMultipleSelection: true) { r in
            if case let .success(urls) = r { model.importFiles(urls) }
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
    }

    /// Start zoomed out far enough to see how the clips join up.
    private func fitOnce() {
        guard model.videoTracksFirst, !fitted, availableWidth > 0, model.project.duration > .zero else { return }
        fitted = true
        model.pointsPerSecond = min(80, max(8, (availableWidth - Self.headerWidth - 24) / model.project.duration.seconds))
    }

    private func followPlayhead() {
        let x = model.playhead.seconds * model.pointsPerSecond, w = viewport.width
        guard w > 0, x < viewport.minX || x > viewport.maxX - 12 else { return }
        scrollPosition.scrollTo(x: max(0, x - w * (model.isPlaying ? 0.15 : 0.75)))
    }

    private func showWholeVideo() {
        guard model.project.duration > .zero, viewport.width > 0 else { return }
        model.pointsPerSecond = min(600, max(0.5, (viewport.width - 24) / model.project.duration.seconds))
        scrollPosition.scrollTo(x: 0)
    }

    /// Always-visible scrollbar. The system one hides itself, and a mouse wheel can't scroll sideways.
    @ViewBuilder private var scrollBar: some View {
        let content = model.project.duration.seconds * model.pointsPerSecond + 48
        if content > viewport.width + 1 {
            GeometryReader { g in
                let thumb = max(44, g.size.width * viewport.width / content)
                let travel = max(1, g.size.width - thumb), range = content - viewport.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.elevated).frame(height: 8)
                    Capsule().fill(Palette.accent).frame(width: thumb, height: 8)
                        .offset(x: travel * min(1, max(0, viewport.minX / range)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { v in
                    scrollPosition.scrollTo(x: range * min(1, max(0, (v.location.x - thumb / 2) / travel)))
                })
            }
            .frame(height: 26)
            .accessibilityElement()
            .accessibilityLabel("Timeline scroll bar")
            .padding(.leading, Self.headerWidth + 6).padding(.trailing, 10)
            .background(Palette.secondary)
        }
    }

    private var addButton: some View {
        Menu {
            Button("From Photos", systemImage: "photo") { pickingPhotos = true }
            Button("From Files", systemImage: "folder") { pickingFiles = true }
        } label: {
            Label("Add videos", systemImage: "plus").font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: 38)
                .background(Palette.accent, in: .capsule).foregroundStyle(.white)
                .contentShape(.capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .padding(10)
        .accessibilityLabel("Add videos")
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            controlRow(compact: false)
            controlRow(compact: true)
        }
        .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
        .foregroundStyle(Palette.text2)
        .background(Palette.secondary)
    }
    private func controlRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 0 : Space.xs) {
            icon("scissors", "Split at playhead") { model.split() }
            icon("trash", "Delete") { model.deleteSelection() }.disabled(model.selection.isEmpty && model.selectedTransition == nil)
            icon("plus.square.on.square", "Duplicate") { model.duplicateSelection() }.disabled(model.selection.isEmpty)
            icon("mappin.and.ellipse", "Add marker") {
                let t = model.playhead
                model.mutate("Add Marker") { $0.markers.append(Marker(time: t, name: "Marker")) }
            }
            Menu {
                ForEach(TrackKind.allCases, id: \.self) { kind in
                    Button("New \(kind.rawValue) track") {
                        model.mutate("Add Track") { p in
                            let t = Track(kind: kind, name: EditorModel.newName(kind, p))
                            if kind == .audio { p.tracks.append(t) } else { p.tracks.insert(t, at: 0) }
                        }
                    }
                }
            } label: { Image(systemName: "plus.rectangle.on.rectangle").frame(width: 34, height: 32) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Add track")
            Spacer(minLength: 0)
            toggle("Snap", "rectangle.righthalf.inset.filled.arrow.right", compact, $model.snapping)
            toggle("Ripple", "arrow.left.and.right.righttriangle.left.righttriangle.right", compact, $model.ripple)
            icon("arrow.left.and.right", "Show whole video") { showWholeVideo() }
            icon("minus.magnifyingglass", "Zoom out") { model.pointsPerSecond = max(min(8, model.pointsPerSecond), model.pointsPerSecond / 1.4) }
            icon("plus.magnifyingglass", "Zoom in") { model.pointsPerSecond = min(600, model.pointsPerSecond * 1.4) }
        }
    }
    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).frame(width: 34, height: 32).contentShape(.rect) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
    private func toggle(_ label: String, _ symbol: String, _ compact: Bool, _ value: Binding<Bool>) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            Group {
                if compact { Image(systemName: symbol).frame(width: 30) } else { Text(label).fixedSize().padding(.horizontal, Space.s) }
            }
            .font(.caption).frame(height: 28)
                .background(value.wrappedValue ? Palette.accent.opacity(0.25) : Palette.elevated, in: .capsule)
                .foregroundStyle(value.wrappedValue ? Palette.text : Palette.text2)
        }
        .buttonStyle(.plain)
        .help(label).accessibilityLabel(label)
        .accessibilityAddTraits(value.wrappedValue ? .isSelected : [])
    }
}

struct TimelineRuler: View {
    let model: EditorModel
    let viewport: CGRect
    var body: some View {
        let pps = model.pointsPerSecond
        Canvas { ctx, size in
            let step = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300].first { $0 * pps >= 78 } ?? 600
            var t = (max(0, viewport.minX / pps) / step).rounded(.down) * step
            while t * pps < min(size.width, viewport.maxX + 100) {
                let x = t * pps
                ctx.fill(Path(CGRect(x: x, y: size.height - 9, width: 1, height: 9)), with: .color(Palette.text2.opacity(0.6)))
                let label = step < 1 ? String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
                ctx.draw(Text(label).font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.text2), at: CGPoint(x: x + 4, y: 9), anchor: .leading)
                for i in 1..<5 { ctx.fill(Path(CGRect(x: x + Double(i) * step * pps / 5, y: size.height - 4, width: 1, height: 4)), with: .color(Palette.divider)) }
                t += step
            }
            for m in model.project.markers {
                let x = m.time.seconds * pps
                var p = Path()
                p.addLines([CGPoint(x: x - 4, y: 14), CGPoint(x: x + 4, y: 14), CGPoint(x: x, y: size.height)])
                ctx.fill(p, with: .color(Palette.accent2))
            }
        }
        .background(Palette.secondary)
        .contentShape(.rect)
        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { v in
            model.player.pause()
            model.seek(to: TimelineScale(pointsPerSecond: pps).time(x: v.location.x, rate: model.fps))
        })
        .accessibilityElement()
        .accessibilityLabel("Timeline position")
        .accessibilityValue(model.fps.timecode(model.playhead))
        .accessibilityAdjustableAction { model.step($0 == .increment ? 1 : -1) }
    }
}

/// Isolated so playback ticks only invalidate this view, not the clips.
struct PlayheadView: View {
    let model: EditorModel
    var body: some View {
        let x = model.playhead.seconds * model.pointsPerSecond
        Rectangle().fill(Palette.playhead).frame(width: 1.5)
            .overlay(alignment: .top) { Circle().fill(Palette.playhead).frame(width: 11, height: 11).offset(y: 2) }
            .offset(x: x - 0.75)
            .allowsHitTesting(false)
    }
}

struct TrackHeader: View {
    let model: EditorModel
    let track: Track
    @State private var resizeStart: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.track(track.kind)).frame(width: 3, height: 16)
                Text(track.name).font(.caption.weight(.medium)).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                flag(track.locked ? "lock.fill" : "lock.open", "Lock", track.locked) { $0.locked.toggle() }
                if track.kind.isVisual { flag(track.hidden ? "eye.slash" : "eye", "Hide", track.hidden) { $0.hidden.toggle() } }
                if track.kind == .audio || track.kind == .video {
                    flag(track.muted ? "speaker.slash.fill" : "speaker.wave.2", "Mute", track.muted) { $0.muted.toggle() }
                }
                if track.kind == .audio { flag("headphones", "Solo", track.solo) { $0.solo.toggle() } }
            }
        }
        .padding(.horizontal, 6).padding(.top, 5)
        .frame(width: TimelineView.headerWidth, height: track.height, alignment: .top)
        .background(Palette.panel)
        .overlay(alignment: .bottom) {
            Color.clear.frame(height: 7).contentShape(.rect)
                .gesture(DragGesture().onChanged { v in
                    let base = resizeStart ?? track.height
                    resizeStart = base
                    update("Resize Track", coalescing: "resize\(track.id)") { $0.height = min(160, max(44, base + v.translation.height)) }
                }.onEnded { _ in resizeStart = nil; model.endInteraction() })
        }
        .contextMenu {
            Button("Move Up") { reorder(-1) }
            Button("Move Down") { reorder(1) }
            Button("Remove Gaps") { model.perform(.removeGaps(track: track.id)) }
            Divider()
            Button("Delete Track", role: .destructive) { let id = track.id; model.mutate("Delete Track") { $0.tracks.removeAll { $0.id == id } } }
        }
    }
    private func flag(_ icon: String, _ label: String, _ on: Bool, _ change: @escaping (inout Track) -> Void) -> some View {
        Button { update(label, change) } label: {
            Image(systemName: icon).font(.system(size: 10)).frame(width: 25, height: 24).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Palette.accent2 : Palette.text2)
        .accessibilityLabel("\(label) \(track.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
    private func update(_ name: String, coalescing: String? = nil, _ change: @escaping (inout Track) -> Void) {
        let id = track.id
        model.mutate(name, coalescing: coalescing) { p in if let i = p.tracks.firstIndex(where: { $0.id == id }) { change(&p.tracks[i]) } }
    }
    private func reorder(_ by: Int) {
        let id = track.id
        model.mutate("Reorder Tracks") { p in
            guard let i = p.tracks.firstIndex(where: { $0.id == id }), p.tracks.indices.contains(i + by) else { return }
            p.tracks.swapAt(i, i + by)
        }
    }
}

struct TrackLane: View {
    let model: EditorModel
    let track: Track
    let viewport: CGRect
    var body: some View {
        let pps = model.pointsPerSecond
        // Virtualisation: only clips intersecting the visible range (plus a margin) become views.
        let visible = track.clips.filter { $0.end.seconds * pps > viewport.minX - 300 && $0.start.seconds * pps < viewport.maxX + 300 }
        ZStack(alignment: .topLeading) {
            Palette.secondary.opacity(0.6)
                .contentShape(.rect)
                .onTapGesture { model.selection = []; model.selectedTransition = nil; model.selectedTrack = track.id }
            ForEach(visible) { TimelineClip(model: model, track: track, clip: $0).equatableByValue() }
            if track.kind == .video && !track.locked {
                ForEach(openCuts(visible), id: \.id) { left in cutButton(left) }
            }
            ForEach(track.transitions) { tr in
                if let l = track.clips.first(where: { $0.id == tr.leftID }) {
                    let w = max(22, tr.duration.seconds * pps)
                    Button { model.selection = []; model.selectedTransition = tr.id } label: {
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 10))
                            .frame(width: w, height: 22)
                            .background(Palette.background.opacity(0.75), in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.selectedTransition == tr.id ? Palette.selection : Palette.effectTrack))
                    }
                    .buttonStyle(.plain).foregroundStyle(Palette.text)
                    .offset(x: l.end.seconds * pps - w / 2, y: (track.height - 22) / 2)
                    .accessibilityLabel("\(tr.kind.rawValue) transition")
                }
            }
        }
        .opacity(track.hidden ? 0.45 : 1)
    }

    private func openCuts(_ visible: [Clip]) -> [Clip] {
        let joined = Set(track.transitions.map(\.leftID))
        let onScreen = Set(visible.map(\.id))
        return zip(track.clips, track.clips.dropFirst())
            .filter { l, r in l.end == r.start && !joined.contains(l.id) && onScreen.contains(l.id) }.map(\.0)
    }
    private func cutButton(_ left: Clip) -> some View {
        Menu {
            ForEach([TransitionKind.crossDissolve, .fadeBlack, .fadeWhite, .wipe, .pushLeft, .slideUp, .zoom, .circle, .glitch], id: \.self) { k in
                Button(k.rawValue) { model.addTransition(k, after: left.id) }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Palette.background.opacity(0.9), in: .circle)
                .overlay(Circle().stroke(Palette.accent, lineWidth: 1.5))
                .foregroundStyle(Palette.text).contentShape(.circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .offset(x: left.end.seconds * model.pointsPerSecond - 13, y: (track.height - 26) / 2)
        .zIndex(5)
        .accessibilityLabel("Add transition after \(left.name)")
    }
}

extension View {
    func equatableByValue() -> some View { self }
}

struct TimelineClip: View {
    let model: EditorModel
    let track: Track
    let clip: Clip
    @State private var drag: CGSize?
    @State private var trimDelta: (edge: VeloraCore.Edge, dx: CGFloat)?

    var body: some View {
        let pps = model.pointsPerSecond
        var x = clip.start.seconds * pps, w = clip.duration.seconds * pps
        if let t = trimDelta {
            if t.edge == .leading { x += t.dx; w -= t.dx } else { w += t.dx }
        }
        let selected = model.selection.contains(clip.id)
        let h = track.height - 4
        return ZStack(alignment: .topLeading) {
            Palette.track(track.kind).opacity(0.38)
            content(width: max(w, 2), height: h)
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.45), in: .rect(cornerRadius: 4)).padding(3)
            keyframeDots
        }
        .frame(width: max(w, 2), height: h, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? Palette.selection : Palette.track(track.kind), lineWidth: selected ? 2 : 1))
        .overlay(alignment: .leading) { if selected && !track.locked { handle(.leading) } }
        .overlay(alignment: .trailing) { if selected && !track.locked { handle(.trailing) } }
        .contentShape(.rect)
        .onTapGesture { select() }
        .gesture(moveGesture, isEnabled: !track.locked)
        .contextMenu { menu }
        .offset(x: x + (drag?.width ?? 0), y: 2 + (drag?.height ?? 0))
        .zIndex(drag == nil ? (selected ? 1 : 0) : 10)
        .opacity(drag == nil ? 1 : 0.8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(clip.name), \(track.name), starts at \(model.fps.timecode(clip.start)), \(clip.duration.seconds.formatted(.number.precision(.fractionLength(1)))) seconds")
        .accessibilityValue(underlying.isEmpty ? "" : "Over " + underlying.map(\.name).joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Split at playhead") { model.perform(.split([clip.id], at: model.playhead)) }
        .accessibilityAction(named: "Delete") { model.perform(.delete([clip.id], ripple: model.ripple)) }
        .accessibilityAction(named: "Nudge earlier") { model.perform(.move(clip.id, to: clip.start - model.fps.frameDuration, track: track.id)) }
        .accessibilityAction(named: "Nudge later") { model.perform(.move(clip.id, to: clip.start + model.fps.frameDuration, track: track.id)) }
    }

    private var label: String {
        var s = clip.kind == .text ? (clip.text?.string ?? clip.name) : clip.name
        if clip.reversed { s = "◀︎ " + s }
        if !clip.speed.isConstant { s += "  ramp" } else if clip.speed.points[0].speed != 1 { s += String(format: "  %.2g×", clip.speed.points[0].speed) }
        return s
    }

    @ViewBuilder private func content(width: CGFloat, height: CGFloat) -> some View {
        if let m = model.project.media(clip.mediaID) {
            if model.isMissing(m) {
                Label("Missing media", systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Palette.textTrack).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if clip.kind == .audio {
                WaveformStrip(url: model.url.appending(path: m.path), media: m, clip: clip)
            } else {
                Filmstrip(url: model.url.appending(path: m.path), media: m, clip: clip, width: width, height: height)
            }
        } else if clip.kind == .solid {
            clip.solidColor.color.opacity(0.55)
        } else if clip.kind == .text || clip.kind == .adjustment {
            // Titles and effect layers have no footage of their own, so show the video they sit on.
            ZStack(alignment: .topLeading) {
                ForEach(underlying) { part in
                    if let m = model.project.media(part.mediaID), !model.isMissing(m) {
                        let w = part.duration.seconds * model.pointsPerSecond
                        Filmstrip(url: model.url.appending(path: m.path), media: m, clip: part, width: w, height: height)
                            .offset(x: (part.start - clip.start).seconds * model.pointsPerSecond)
                    }
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .overlay(Palette.track(track.kind).opacity(0.14))
            .allowsHitTesting(false)
        }
    }

    /// The parts of video and photo clips that play during this clip. Higher tracks come last, so they draw on top.
    private var underlying: [Clip] {
        guard clip.kind == .text || clip.kind == .adjustment else { return [] }
        return model.project.tracks.filter { $0.kind == .video && !$0.hidden }.reversed().flatMap { t in
            t.clips.compactMap { c in
                guard c.kind == .video || c.kind == .image else { return nil }
                let start = max(c.start, clip.start), end = min(c.end, clip.end)
                guard start < end else { return nil }
                var part = c
                part.sourceStart = c.reversed ? c.sourceStart : c.sourceTime(at: start)
                part.start = start; part.duration = end - start
                return part
            }
        }
    }

    private var keyframeDots: some View {
        let times = Set(clip.animations.values.flatMap { $0.keys.map(\.time) })
        return ForEach(Array(times).sorted(), id: \.self) { t in
            Image(systemName: "diamond.fill").font(.system(size: 6)).foregroundStyle(Palette.accent2)
                .position(x: t * model.pointsPerSecond, y: track.height - 12)
        }
        .allowsHitTesting(false)
    }

    private func select() {
        model.selectedTransition = nil
        #if os(macOS)
        if NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift) {
            model.selection.formSymmetricDifference([clip.id]); return
        }
        #endif
        model.selection = [clip.id]
    }

    private func snapped(_ t: CMTime) -> CMTime {
        guard model.snapping else { return t }
        return Snapping.snap(t, in: model.project, excluding: [clip.id], playhead: model.playhead, tolerance: .s(8 / model.pointsPerSecond))
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                if drag == nil { model.selection = [clip.id]; model.selectedTransition = nil }
                drag = v.translation
            }
            .onEnded { v in
                drag = nil
                let dt = CMTime.s(v.translation.width / model.pointsPerSecond)
                var start = clip.start + dt
                let s = snapped(start), e = snapped(start + clip.duration)
                if s != start { start = s } else if e != start + clip.duration { start = e - clip.duration }
                // Resolve the destination track from the vertical offset.
                let tracks = model.displayTracks
                var dest = track.id
                if var i = tracks.firstIndex(where: { $0.id == track.id }) {
                    var dy = v.translation.height
                    while dy > tracks[i].height * 0.6, i + 1 < tracks.count { dy -= tracks[i].height + 2; i += 1 }
                    while dy < -tracks[i].height * 0.6, i > 0 { dy += tracks[i].height + 2; i -= 1 }
                    dest = tracks[i].id
                }
                model.perform(.move(clip.id, to: max(.zero, start), track: dest))
            }
    }

    private func handle(_ edge: VeloraCore.Edge) -> some View {
        Capsule().fill(Palette.selection).frame(width: 6, height: min(28, track.height - 16))
            .padding(.horizontal, 2)
            .frame(width: 22).frame(maxHeight: .infinity).contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { trimDelta = (edge, $0.translation.width) }
                .onEnded { v in
                    trimDelta = nil
                    let base = edge == .leading ? clip.start : clip.end
                    model.perform(.trim(clip.id, edge, to: max(.zero, snapped(base + .s(v.translation.width / model.pointsPerSecond)))))
                })
            .accessibilityElement()
            .accessibilityLabel(edge == .leading ? "Trim start" : "Trim end")
            .accessibilityAdjustableAction { dir in
                let d = dir == .increment ? model.fps.frameDuration : .zero - model.fps.frameDuration
                model.perform(.trim(clip.id, edge, to: (edge == .leading ? clip.start : clip.end) + d))
            }
    }

    @ViewBuilder private var menu: some View {
        Button("Split at Playhead") { model.perform(.split([clip.id], at: model.playhead)) }
        Button("Duplicate") { model.perform(.duplicate([clip.id])) }
        Button("Copy") { model.selection = [clip.id]; model.copySelection() }
        if clip.kind == .video {
            Divider()
            Button(clip.reversed ? "Play Forward" : "Reverse") { model.updateClip(clip.id, "Reverse") { $0.reversed.toggle() } }
            Button("Freeze Frame at Playhead") { model.perform(.freezeFrame(clip.id, at: model.playhead, duration: .s(2))) }
            Button("Detach Audio") { model.perform(.detachAudio(clip.id)) }
        }
        Divider()
        Button("Delete", role: .destructive) { model.perform(.delete([clip.id], ripple: false)) }
        Button("Ripple Delete", role: .destructive) { model.perform(.delete([clip.id], ripple: true)) }
    }
}

struct Filmstrip: View {
    let url: URL
    let media: MediaItem
    let clip: Clip
    let width: CGFloat, height: CGFloat
    @State private var images: [Int: CGImage] = [:]

    var body: some View {
        let aspect = media.height > 0 ? CGFloat(media.width) / CGFloat(media.height) : 16 / 9
        let tile = max(24, height * aspect), count = min(40, Int((width / tile).rounded(.up)))
        HStack(spacing: 0) {
            ForEach(0..<max(count, 1), id: \.self) { i in
                Group {
                    if let img = images[i] { Image(decorative: img, scale: 1).resizable().scaledToFill() } else { Color.clear }
                }
                .frame(width: tile, height: height).clipped()
            }
        }
        .frame(width: width, alignment: .leading).clipped()
        .opacity(0.85)
        .allowsHitTesting(false)
        // Cancelled automatically when the clip scrolls out of view or the zoom level changes.
        .task(id: "\(url.path)|\(count)|\(clip.sourceStart.seconds)|\(clip.duration.seconds)") {
            let span = clip.sourceDuration.seconds
            let bucket = [0.1, 0.25, 0.5, 1, 2, 5, 10].first { $0 >= span / Double(max(count, 1)) / 2 } ?? 10
            for i in 0..<count {
                if Task.isCancelled { return }
                let t = clip.sourceStart.seconds + (clip.freezeFrame ? 0 : span * Double(i) / Double(count))
                if let img = await Thumbnailer.shared.image(url, kind: media.kind, at: media.kind == .image ? 0 : t, bucket: bucket) { images[i] = img }
            }
        }
    }
}

struct WaveformStrip: View {
    let url: URL
    let media: MediaItem
    let clip: Clip
    @State private var wave: Waveform?
    var body: some View {
        Canvas { ctx, size in
            guard let wave, size.width > 0 else { return }
            let span = clip.sourceDuration.seconds, start = clip.sourceStart.seconds
            var path = Path()
            for x in stride(from: 0.0, to: size.width, by: 2) {
                var a = start + span * x / size.width, b = start + span * (x + 2) / size.width
                if clip.reversed { (a, b) = (2 * start + span - b, 2 * start + span - a) }
                let h = max(1, CGFloat(wave.peak(from: a, to: b)) * (size.height - 6))
                path.addRect(CGRect(x: x, y: (size.height - h) / 2, width: 1.2, height: h))
            }
            ctx.fill(path, with: .color(Palette.audioTrack))
        }
        .allowsHitTesting(false)
        .task(id: media.id) { wave = await Thumbnailer.shared.waveform(url, id: media.id) }
    }
}
