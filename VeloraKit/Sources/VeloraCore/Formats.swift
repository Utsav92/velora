import CoreMedia
import Foundation

// MARK: .cube LUTs

public struct CubeLUT: Sendable {
    public let size: Int
    /// size^3 RGBA values, red fastest.
    public let data: [Float]

    public struct ParseError: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { "Invalid .cube LUT: \(message)" }
    }

    public init(text: String) throws {
        var size = 0
        var values: [Float] = []
        var lo: [Float] = [0, 0, 0], hi: [Float] = [1, 1, 1]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") { continue }
            let f = line.split(whereSeparator: \.isWhitespace)
            switch f[0] {
            case "LUT_1D_SIZE": throw ParseError(message: "1D LUTs are not supported")
            case "LUT_3D_SIZE":
                guard f.count == 2, let n = Int(f[1]), (2...129).contains(n) else { throw ParseError(message: "LUT_3D_SIZE must be between 2 and 129") }
                size = n
                values.reserveCapacity(n * n * n * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let v = f.dropFirst().compactMap { Float($0) }
                guard v.count == 3 else { throw ParseError(message: "\(f[0]) needs three numbers") }
                if f[0] == "DOMAIN_MIN" { lo = v } else { hi = v }
            default:
                let v = f.compactMap { Float($0) }
                guard v.count == 3, f.count == 3, v.allSatisfy(\.isFinite) else { throw ParseError(message: "unexpected line “\(line.prefix(60))”") }
                values += v + [1]
            }
        }
        guard size > 0 else { throw ParseError(message: "missing LUT_3D_SIZE") }
        guard lo == [0, 0, 0], hi == [1, 1, 1] else { throw ParseError(message: "only the 0–1 domain (display-referred Rec. 709) is supported") }
        guard values.count == size * size * size * 4 else { throw ParseError(message: "expected \(size * size * size) entries, found \(values.count / 4)") }
        self.size = size
        data = values
    }
}

// MARK: Captions

public struct TimedWord: Sendable, Equatable {
    public var text: String
    public var start, end: Double
    public init(_ text: String, _ start: Double, _ end: Double) { self.text = text; self.start = start; self.end = end }
}

public enum Captions {
    /// Groups recognised words into readable cues: breaks on sentence ends, pauses, length and duration.
    public static func segment(_ words: [TimedWord], maxChars: Int = 42, maxDuration: Double = 5, maxPause: Double = 0.7) -> [[TimedWord]] {
        var out: [[TimedWord]] = []
        var cur: [TimedWord] = []
        for w in words {
            if let first = cur.first, let last = cur.last {
                let chars = cur.map(\.text.count).reduce(0, +) + cur.count + w.text.count
                let sentenceEnd = last.text.last.map { ".!?。？！".contains($0) } ?? false
                if sentenceEnd || w.start - last.end > maxPause || chars > maxChars || w.end - first.start > maxDuration {
                    out.append(cur)
                    cur = []
                }
            }
            cur.append(w)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func stamp(_ t: CMTime, separator: String) -> String {
        let ms = Int((max(0, t.seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }
    static func cues(_ p: Project) -> [Clip] {
        p.tracks.filter { $0.kind == .caption && !$0.hidden }.flatMap(\.clips).filter { $0.text != nil }.sorted { $0.start < $1.start }
    }
    public static func srt(_ p: Project) -> String {
        cues(p).enumerated().map { i, c in
            "\(i + 1)\n\(stamp(c.start, separator: ",")) --> \(stamp(c.end, separator: ","))\n\(c.text!.string)\n"
        }.joined(separator: "\n")
    }
    public static func webVTT(_ p: Project) -> String {
        "WEBVTT\n\n" + cues(p).map { c in
            let s = c.text!.string.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "\(stamp(c.start, separator: ".")) --> \(stamp(c.end, separator: "."))\n\(s)\n"
        }.joined(separator: "\n")
    }
    public static func transcript(_ p: Project) -> String { cues(p).map { $0.text!.string }.joined(separator: "\n") }

    public enum Style: String, CaseIterable, Sendable {
        case minimal = "Minimal", cinematic = "Cinematic", bold = "Bold", karaoke = "Karaoke", wordByWord = "Word-by-word"
        case pop = "Pop animation", social = "Social media", documentary = "Documentary", news = "News", educational = "Educational"
        public func apply(to t: inout TextSpec) {
            t.size = 0.05; t.font = "Helvetica Neue"; t.bold = true; t.color = .white; t.background = .clear
            t.outline = 0; t.shadow = 0.5; t.glow = 0; t.entrance = .none; t.exit = .none; t.highlightWords = false; t.tracking = 0
            switch self {
            case .minimal: t.bold = false; t.size = 0.042
            case .cinematic: t.font = "Georgia"; t.bold = false; t.tracking = 1.5; t.entrance = .fade; t.exit = .fade
            case .bold: t.size = 0.065; t.outline = 0.08
            case .karaoke: t.highlightWords = true; t.highlightColor = RGBA(0.22, 0.74, 0.97)
            case .wordByWord: t.entrance = .typewriter; t.size = 0.06
            case .pop: t.entrance = .bounce; t.size = 0.06; t.outline = 0.06
            case .social: t.size = 0.062; t.highlightWords = true; t.highlightColor = RGBA(0.96, 0.62, 0.04); t.outline = 0.1
            case .documentary: t.font = "Georgia"; t.background = RGBA(0, 0, 0, 0.55); t.shadow = 0
            case .news: t.background = RGBA(0.07, 0.08, 0.1, 0.9); t.shadow = 0; t.size = 0.044
            case .educational: t.background = RGBA(0.55, 0.36, 0.96, 0.85); t.shadow = 0
            }
        }
    }
}
