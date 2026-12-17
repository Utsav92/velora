import AVFoundation
import SwiftUI
import VeloraCore
import VeloraEngine

struct SoundLibrarySections: View {
    @Bindable var model: EditorModel
    @State private var player: AVAudioPlayer?
    @State private var playing: String?
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        SectionCard(title: "Music") {
            ForEach(BuiltinSound.music) { row($0) }
            Text("Added from the start, as long as your video, with a fade out.").font(.caption2).foregroundStyle(Palette.text2)
        }
        SectionCard(title: "Sound effects") {
            ForEach(BuiltinSound.effects) { row($0) }
            Text("Added at the playhead.").font(.caption2).foregroundStyle(Palette.text2)
        }
        .onDisappear { stop() }
    }

    private func row(_ sound: BuiltinSound) -> some View {
        HStack(spacing: 10) {
            Button { playing == sound.id ? stop() : preview(sound) } label: {
                Image(systemName: playing == sound.id ? "stop.fill" : "play.fill")
                    .frame(width: 34, height: 34).background(Palette.elevated, in: .circle).contentShape(.circle)
            }
            .accessibilityLabel(playing == sound.id ? "Stop \(sound.name)" : "Play \(sound.name)")
            VStack(alignment: .leading, spacing: 1) {
                Text(sound.name).font(.caption.weight(.medium))
                Text(sound.detail).font(.caption2).foregroundStyle(Palette.text2)
            }
            Spacer(minLength: 4)
            Button { stop(); model.addSound(sound) } label: {
                Image(systemName: "plus").font(.body.weight(.semibold))
                    .frame(width: 34, height: 34).background(Palette.accent.opacity(0.3), in: .circle).contentShape(.circle)
            }
            .disabled(model.busy != nil)
            .accessibilityLabel("Add \(sound.name)")
        }
        .buttonStyle(.plain).foregroundStyle(Palette.text)
    }

    private func preview(_ sound: BuiltinSound) {
        stop()
        playing = sound.id
        previewTask = Task {
            do {
                let url = try await Task.detached { try sound.write(seconds: 10) }.value
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let p = try AVAudioPlayer(data: Data(contentsOf: url))
                guard !Task.isCancelled else { return }
                player = p
                p.play()
                try await Task.sleep(for: .seconds(p.duration))
                playing = nil
            } catch is CancellationError {
            } catch { model.errorMessage = error.localizedDescription; playing = nil }
        }
    }
    private func stop() {
        previewTask?.cancel(); player?.stop(); player = nil; playing = nil
    }
}

extension EditorModel {
    func addSound(_ sound: BuiltinSound) {
        let music = sound.kind == .music
        let length = project.duration > .zero ? min(600, project.duration.seconds) : 30
        let at = music ? CMTime.zero : playhead
        run("Adding \(sound.name)…") { [self] in
            let file = try await Task.detached { try sound.write(seconds: length) }.value
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let item = try await repository.importMedia(file, into: url)
            var clip = Clip(kind: .audio, name: sound.name, mediaID: item.id, start: at,
                            duration: max(fps.frameDuration, fps.time(ofFrame: Int64(item.duration.seconds * fps.fps))))
            if music { clip.audio.fadeIn = 0.3; clip.audio.fadeOut = min(1.5, clip.duration.seconds / 3) }
            mutate("Import Media") { $0.media.append(item) }
            place(clip, named: "Add \(sound.name)")
        }
    }

    func applyStyle(_ style: EffectStyle) {
        guard let c = effectTarget else { return }
        selection = [c.id]; selectedTransition = nil
        if !c.range.containsTime(playhead) { seek(to: c.start + CMTimeMultiplyByRatio(c.duration, multiplier: 1, divisor: 2)) }
        let on = isApplied(style, to: c)
        updateClip(c.id, "\(on ? "Remove" : "Apply") \(style.name)") { $0.effects = on ? [] : style.instances() }
    }
    func isApplied(_ style: EffectStyle, to clip: Clip) -> Bool {
        clip.effects.map(\.effect) == style.instances().map(\.effect)
    }
}
