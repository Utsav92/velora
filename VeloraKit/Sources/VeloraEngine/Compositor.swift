import AVFoundation
import VeloraCore

final class VeloraInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let trackForClip: [UUID: (id: CMPersistentTrackID, transform: CGAffineTransform)]
    let store: ProjectStoreRef

    init(range: CMTimeRange, tracks: [UUID: (id: CMPersistentTrackID, transform: CGAffineTransform)], extra: [CMPersistentTrackID], store: ProjectStoreRef) {
        timeRange = range
        trackForClip = tracks
        requiredSourceTrackIDs = (tracks.values.map(\.id) + extra).map { NSNumber(value: $0) }
        self.store = store
    }
}

/// Holds the project snapshot the compositor reads. Look-only edits (sliders, text, grades) update this in place,
/// so they preview live without rebuilding the AVComposition.
public final class ProjectStoreRef: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Project
    public let packageURL: URL
    public init(_ project: Project, packageURL: URL) { value = project; self.packageURL = packageURL }
    public var project: Project {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

public final class VeloraCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_32BGRA],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    public var supportsWideColorSourceFrames: Bool { true }
    public var supportsHDRSourceFrames: Bool { false }   // ask AVFoundation to tone-map HDR sources to SDR

    private let queue = DispatchQueue(label: "app.velora.compositor", qos: .userInteractive)
    private let lock = NSLock()
    private var generation = 0

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let gen = lock.withLock { generation }
        let box = SendableBox(request)
        queue.async { [self] in
            let request = box.value
            guard lock.withLock({ generation }) == gen else { return request.finishCancelledRequest() }
            guard let ins = request.videoCompositionInstruction as? VeloraInstruction,
                  let out = request.renderContext.newPixelBuffer() else {
                return request.finish(with: RenderError("Could not allocate an output frame."))
            }
            let frame = FrameRequest(project: ins.store.project, time: request.compositionTime, packageURL: ins.store.packageURL) { clipID in
                guard let t = ins.trackForClip[clipID], let pb = request.sourceFrame(byTrackID: t.id) else { return nil }
                return (pb, t.transform)
            }
            let outBox = SendableBox(out)
            RenderGraph.shared.render(frame, into: out) { error in
                if let error { box.value.finish(with: error) } else { box.value.finish(withComposedVideoFrame: outBox.value) }
            }
        }
    }

    public func cancelAllPendingVideoCompositionRequests() {
        lock.withLock { generation += 1 }
        queue.async {}
    }
}
