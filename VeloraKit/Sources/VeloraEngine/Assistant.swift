import Foundation
import FoundationModels
import VeloraCore

/// A validated editing action. The language model and the offline parser both produce only these.
public enum AssistantAction: Equatable, Sendable {
    case addCaptions
    case removeSilence(minSeconds: Double)
    case setAspect(width: Int, height: Int)
    case blackAndWhite
    case cinematicGrade
    case highlight(seconds: Double)
    case duckMusic

    public var summary: String {
        switch self {
        case .addCaptions: "Transcribe the timeline on-device and add captions"
        case let .removeSilence(s): "Ripple-delete silent sections longer than \(s.formatted()) s"
        case let .setAspect(w, h): "Change the canvas to \(w) × \(h) and fill it with each clip"
        case .blackAndWhite: "Make the selected clip (or all video clips) black and white"
        case .cinematicGrade: "Apply a cinematic grade to the selected clip (or all video clips)"
        case let .highlight(s): "Cut the main video track down to a \(s.formatted()) s highlight sequence"
        case .duckMusic: "Lower music on audio tracks while there's sound on the video tracks"
        }
    }

    static func make(kind: String, number: Double) -> AssistantAction? {
        switch kind {
        case "addCaptions": .addCaptions
        case "removeSilence": .removeSilence(minSeconds: number > 0 ? min(max(number, 0.3), 30) : 1)
        case "vertical": .setAspect(width: 1080, height: 1920)
        case "landscape": .setAspect(width: 1920, height: 1080)
        case "square": .setAspect(width: 1080, height: 1080)
        case "blackAndWhite": .blackAndWhite
        case "cinematicGrade": .cinematicGrade
        case "highlight": .highlight(seconds: number > 0 ? min(max(number, 3), 3600) : 30)
        case "duckMusic": .duckMusic
        default: nil
        }
    }
}

@Generable
struct GeneratedStep {
    @Guide(description: "The action to take", .anyOf(["addCaptions", "removeSilence", "vertical", "landscape", "square", "blackAndWhite", "cinematicGrade", "highlight", "duckMusic"]))
    var kind: String
    @Guide(description: "Seconds, for removeSilence (minimum silence length) or highlight (target length). 0 otherwise.")
    var seconds: Double
}

@Generable
struct GeneratedPlan {
    @Guide(description: "Only the actions the user explicitly asked for, in order. Empty if none apply.")
    var steps: [GeneratedStep]
}

public enum EditingAssistant {
    public enum Source: String, Sendable { case onDeviceModel = "Apple Intelligence (on device)", parser = "Built-in command matching" }

    public static func plan(_ request: String) async -> (actions: [AssistantAction], source: Source) {
        if case .available = SystemLanguageModel.default.availability {
            let session = LanguageModelSession(instructions: "You convert a video editor user's request into editing actions. Use only the allowed actions. Do not add actions that were not requested. If the request is unrelated, return no steps.")
            if let r = try? await session.respond(to: request, generating: GeneratedPlan.self) {
                let actions = r.content.steps.compactMap { AssistantAction.make(kind: $0.kind, number: $0.seconds) }
                if !actions.isEmpty { return (actions, .onDeviceModel) }
            }
        }
        return (parse(request), .parser)
    }

    /// Deterministic fallback for devices without Apple Intelligence.
    public static func parse(_ request: String) -> [AssistantAction] {
        let s = request.lowercased()
        let words = ["one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30, "sixty": 60]
        var number = s.firstMatch(of: /(\d+(?:\.\d+)?)/).flatMap { Double($0.1) } ?? words.first { s.contains($0.key + " second") || s.contains($0.key + "-second") }?.value ?? 0
        if s.contains("minute") && number > 0 { number *= 60 }
        func has(_ terms: [String]) -> Bool { terms.contains { s.contains($0) } }
        var out: [AssistantAction] = []
        func add(_ kind: String) { if let a = AssistantAction.make(kind: kind, number: number) { out.append(a) } }
        if has(["silence", "silent", "dead air"]) { add("removeSilence") }
        if has(["highlight"]) { add("highlight") }
        if has(["vertical", "9:16", "portrait", "reels", "shorts"]) { add("vertical") }
        else if has(["landscape", "16:9"]) { add("landscape") }
        else if has(["square", "1:1"]) { add("square") }
        if has(["black and white", "black & white", "monochrome", "grayscale", "greyscale"]) { add("blackAndWhite") }
        if has(["cinematic"]) { add("cinematicGrade") }
        if has(["music"]) && has(["lower", "duck", "quieter", "speaking", "speaks"]) { add("duckMusic") }
        if has(["caption", "subtitle"]) { add("addCaptions") }
        return out
    }
}
