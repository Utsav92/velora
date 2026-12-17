import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import VeloraCore

public struct ProjectSummary: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let project: Project
    public let bytes: Int64
    public var thumbnailURL: URL { url.appending(path: "thumb.jpg") }
}

/// Repository for document packages: `<name>.velora/{project.json, Media/, Cache/, thumb.jpg}`.
public protocol ProjectRepository: Sendable {
    func list() async -> [ProjectSummary]
    func create(_ project: Project) async throws -> URL
    func load(_ url: URL) async throws -> Project
    func save(_ project: Project, to url: URL) async throws
    func duplicate(_ url: URL) async throws
    func delete(_ url: URL) async throws
    func importMedia(_ source: URL, into package: URL) async throws -> MediaItem
    func relink(_ item: MediaItem, to source: URL, in package: URL) async throws -> MediaItem
}

public actor FileProjectRepository: ProjectRepository {
    let root: URL
    private let fm = FileManager.default
    public init(root: URL = FileProjectRepository.defaultRoot) { self.root = root }
    /// `VELORA_PROJECTS_ROOT` overrides where projects live (used for testing against a scratch location).
    public static var defaultRoot: URL {
        if let p = ProcessInfo.processInfo.environment["VELORA_PROJECTS_ROOT"], !p.isEmpty { return URL(filePath: p, directoryHint: .isDirectory) }
        return URL.applicationSupportDirectory.appending(path: "Velora/Projects", directoryHint: .isDirectory)
    }

    public func list() -> [ProjectSummary] {
        let urls = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "velora" }.compactMap { url in
            guard let p = try? load(url) else { return nil }
            var bytes: Int64 = 0
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let f as URL in e { bytes += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            }
            return ProjectSummary(url: url, project: p, bytes: bytes)
        }.sorted { $0.project.modified > $1.project.modified }
    }

    public func create(_ project: Project) throws -> URL {
        let url = root.appending(path: "\(project.id.uuidString).velora", directoryHint: .isDirectory)
        try fm.createDirectory(at: url.appending(path: "Media"), withIntermediateDirectories: true)
        try save(project, to: url)
        return url
    }

    public func load(_ url: URL) throws -> Project {
        let p = try JSONDecoder().decode(Project.self, from: Data(contentsOf: url.appending(path: "project.json")))
        guard p.schemaVersion <= Project.currentSchema else { throw RenderError("This project was made with a newer version of VELORA.") }
        return p
    }

    public func save(_ project: Project, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(project).write(to: url.appending(path: "project.json"), options: .atomic)
    }

    public func duplicate(_ url: URL) throws {
        var p = try load(url)
        p.id = UUID(); p.name += " copy"; p.modified = Date()
        let dest = root.appending(path: "\(p.id.uuidString).velora", directoryHint: .isDirectory)
        try fm.copyItem(at: url, to: dest)   // APFS clone: near-free until files diverge
        try save(p, to: dest)
    }

    public func delete(_ url: URL) throws {
        guard url.pathExtension == "velora", url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else {
            throw RenderError("Refusing to delete something that isn't a VELORA project.")
        }
        try fm.removeItem(at: url)
    }

    /// Copies (never moves) the source into the package, then probes it.
    public func importMedia(_ source: URL, into package: URL) async throws -> MediaItem {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dir = package.appending(path: "Media", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.lowercased()
        let id = UUID()
        var dest = dir.appending(path: "\(id.uuidString).\(ext)")
        if ext == "gif" {
            dest = dir.appending(path: "\(id.uuidString).mov")
            try await Self.convertGIF(source, to: dest)
        } else {
            try fm.copyItem(at: source, to: dest)
        }
        do {
            var item = try await Self.probe(dest)
            item.id = id
            item.name = source.lastPathComponent
            item.path = "Media/\(dest.lastPathComponent)"
            return item
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
    }

    public func relink(_ item: MediaItem, to source: URL, in package: URL) async throws -> MediaItem {
        var fresh = try await importMedia(source, into: package)
        guard fresh.kind == item.kind else {
            try? fm.removeItem(at: package.appending(path: fresh.path))
            throw RenderError("That file is \(fresh.kind.rawValue), but the missing media is \(item.kind.rawValue).")
        }
        fresh.id = item.id
        return fresh
    }

    static func probe(_ url: URL) async throws -> MediaItem {
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
                throw RenderError("This image can't be decoded on this device.")
            }
            return MediaItem(name: "", kind: .image, path: "", width: w, height: h, codec: type.localizedDescription ?? "Image", bytes: bytes)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        guard playable, duration > .zero else { throw RenderError("This file can't be decoded on this device.") }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if let v = try await asset.loadTracks(withMediaType: .video).first {
            let (size, pref, rate, fds) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
            let oriented = size.applying(pref)
            let codec = fds.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? ""
            return MediaItem(name: "", kind: .video, path: "", duration: duration, width: Int(abs(oriented.width)), height: Int(abs(oriented.height)),
                             hasAudio: !audio.isEmpty, codec: codec, fps: Double(rate), bytes: bytes)
        }
        guard let a = audio.first else { throw RenderError("This file contains no video or audio tracks.") }
        let fd = try await a.load(.formatDescriptions).first
        return MediaItem(name: "", kind: .audio, path: "", duration: duration, hasAudio: true,
                         codec: fd.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "", bytes: bytes)
    }

    static func fourCC(_ c: FourCharCode) -> String {
        String(bytes: [UInt8(c >> 24 & 255), UInt8(c >> 16 & 255), UInt8(c >> 8 & 255), UInt8(c & 255)], encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    static func convertGIF(_ source: URL, to dest: URL) async throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let first = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw RenderError("This GIF can't be decoded.") }
        // Resample variable GIF delays onto a constant 30 fps grid.
        var ends: [Double] = []
        var t = 0.0
        for i in 0..<CGImageSourceGetCount(src) {
            let p = (CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let d = (p?[kCGImagePropertyGIFUnclampedDelayTime] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? (p?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            t += max(d, 0.02)
            ends.append(t)
        }
        let size = CGSize(width: max(2, first.width / 2 * 2), height: max(2, first.height / 2 * 2))
        let box = SendableBox(src), times = ends
        try await MovieWriter.write(to: dest, size: size, fps: 30, frames: max(1, Int((t * 30).rounded()))) { f, ctx in
            let i = times.firstIndex { Double(f) / 30 < $0 } ?? times.count - 1
            if let img = CGImageSourceCreateImageAtIndex(box.value, i, nil) { ctx.draw(img, in: CGRect(origin: .zero, size: size)) }
        }
    }
}
