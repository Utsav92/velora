import AVFoundation
import Accelerate
import CryptoKit
import VeloraCore

public enum AudioDecoder {
    /// Decodes a file's first audio track to deinterleaved Float32 stereo.
    public static func decode(_ url: URL, sampleRate: Double = 48000) async throws -> AVAudioPCMBuffer {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw RenderError("“\(url.lastPathComponent)” has no audio.") }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? RenderError("Could not decode audio.") }
        var interleaved: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let old = interleaved.count
            interleaved.append(contentsOf: repeatElement(0, count: bytes / 4))
            _ = interleaved.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress! + old * 4) }
        }
        if reader.status == .failed { throw reader.error ?? RenderError("Audio decoding failed.") }
        let frames = interleaved.count / 2
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1))) else { throw RenderError("Out of memory decoding audio.") }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buf.floatChannelData![0][i] = interleaved[i * 2]
            buf.floatChannelData![1][i] = interleaved[i * 2 + 1]
        }
        return buf
    }

    static func sampleBuffer(interleavedStereo data: [Float], sampleRate: Double, at pts: CMTime) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        var block: CMBlockBuffer?
        let len = data.count * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: len, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: len, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, let fd else { throw RenderError("Could not allocate an audio buffer.") }
        _ = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: len) }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fd, sampleCount: data.count / 2, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sb)
        guard let sb else { throw RenderError("Could not create an audio sample buffer.") }
        return sb
    }
}

/// Offline DSP. The processed file is what both AVPlayer and the exporter play, so effects match by construction.
public enum AudioProcessor {
    public static func processed(_ source: URL, settings: AudioSettings, packageURL: URL) async throws -> URL {
        var keyed = settings
        keyed.volume = 1; keyed.fadeIn = 0; keyed.fadeOut = 0; keyed.muted = false
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try enc.encode(keyed) + Data(source.lastPathComponent.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        let dir = packageURL.appending(path: "Cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "audio-\(digest).caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let input = try await AudioDecoder.decode(source)
        let result = try render(input, settings: keyed)
        let tmp = dir.appending(path: "partial-\(UUID().uuidString).caf")
        do {
            let file = try AVAudioFile(forWriting: tmp, settings: result.format.settings)
            try file.write(from: result)
            file.close()
        }
        try FileManager.default.moveItem(at: tmp, to: out)
        return out
    }

    static func render(_ input: AVAudioPCMBuffer, settings s: AudioSettings) throws -> AVAudioPCMBuffer {
        let format = input.format
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        var chain: [AVAudioNode] = []

        let eq = AVAudioUnitEQ(numberOfBands: 6)
        func band(_ i: Int, _ type: AVAudioUnitEQFilterType, _ f: Double, _ gain: Double) {
            eq.bands[i].filterType = type; eq.bands[i].frequency = Float(f); eq.bands[i].gain = Float(gain); eq.bands[i].bandwidth = 1; eq.bands[i].bypass = false
        }
        eq.bands.forEach { $0.bypass = true }
        if s.lowGain != 0 { band(0, .lowShelf, 200, s.lowGain) }
        if s.midGain != 0 { band(1, .parametric, s.midFrequency, s.midGain) }
        if s.highGain != 0 { band(2, .highShelf, 5000, s.highGain) }
        if s.highPass > 0 || s.voiceEnhance { band(3, .highPass, max(s.highPass, s.voiceEnhance ? 90 : 0), 0) }
        if s.lowPass > 0 { band(4, .lowPass, s.lowPass, 0) }
        if s.voiceEnhance { band(5, .parametric, 3000, 3.5) }
        chain.append(eq)
        if s.compressor || s.voiceEnhance {
            let c = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
            AudioUnitSetParameter(c.audioUnit, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -22, 0)
            AudioUnitSetParameter(c.audioUnit, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 8, 0)
            chain.append(c)
        }
        if s.pitch != 0 { let p = AVAudioUnitTimePitch(); p.pitch = Float(s.pitch * 100); chain.append(p) }
        if s.delay > 0 { let d = AVAudioUnitDelay(); d.wetDryMix = Float(s.delay * 100); d.delayTime = 0.28; d.feedback = 30; chain.append(d) }
        if s.reverb > 0 { let r = AVAudioUnitReverb(); r.loadFactoryPreset(.mediumHall); r.wetDryMix = Float(s.reverb * 100); chain.append(r) }
        if s.limiter {
            chain.append(AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)))
        }

        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        engine.attach(player)
        var prev: AVAudioNode = player
        for n in chain { engine.attach(n); engine.connect(prev, to: n, format: format); prev = n }
        engine.connect(prev, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.scheduleBuffer(input, at: nil)
        player.play()

        // Render past the end by the chain's latency, then drop the leading latency so sync is preserved.
        let latency = Int((chain.compactMap { ($0 as? AVAudioUnit)?.auAudioUnit.latency }.reduce(0, +) * format.sampleRate).rounded())
        let total = Int(input.frameLength)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(total, 1))),
              let block = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { throw RenderError("Out of memory processing audio.") }
        var rendered = 0, written = 0
        while written < total {
            try Task.checkCancellation()
            guard try engine.renderOffline(4096, to: block) == .success else { throw RenderError("Offline audio render failed.") }
            let n = Int(block.frameLength)
            let skip = min(n, max(0, latency - rendered))
            let take = min(n - skip, total - written)
            if take > 0 {
                for c in 0..<2 { (out.floatChannelData![c] + written).update(from: block.floatChannelData![c] + skip, count: take) }
                written += take
            }
            rendered += n
        }
        out.frameLength = AVAudioFrameCount(total)
        engine.stop()

        if s.gateThreshold > -100 { gate(out, thresholdDB: s.gateThreshold) }
        if s.pan != 0 {
            var l = Float(min(1, 1 - s.pan)), r = Float(min(1, 1 + s.pan))
            vDSP_vsmul(out.floatChannelData![0], 1, &l, out.floatChannelData![0], 1, vDSP_Length(total))
            vDSP_vsmul(out.floatChannelData![1], 1, &r, out.floatChannelData![1], 1, vDSP_Length(total))
        }
        var lo: Float = -1, hi: Float = 1
        for c in 0..<2 { vDSP_vclip(out.floatChannelData![c], 1, &lo, &hi, out.floatChannelData![c], 1, vDSP_Length(total)) }
        return out
    }

    static func gate(_ buf: AVAudioPCMBuffer, thresholdDB: Double) {
        let threshold = Float(pow(10, thresholdDB / 20))
        let sr = buf.format.sampleRate
        let attack = Float(exp(-1 / (0.002 * sr))), release = Float(exp(-1 / (0.08 * sr)))
        var env: Float = 0, gain: Float = 0
        let l = buf.floatChannelData![0], r = buf.floatChannelData![1]
        for i in 0..<Int(buf.frameLength) {
            env = max(max(abs(l[i]), abs(r[i])), env * release)
            let target: Float = env >= threshold ? 1 : 0
            let k = target > gain ? attack : release
            gain = target + (gain - target) * k
            l[i] *= gain; r[i] *= gain
        }
    }
}

// MARK: - Analysis

public struct Waveform: Sendable {
    /// Peak levels at successively coarser resolutions; level 0 has 200 bins per second.
    public let levels: [[Float]]
    public let binsPerSecond: Double = 200

    public static func make(_ buf: AVAudioPCMBuffer) -> Waveform {
        let n = Int(buf.frameLength), per = max(1, Int(buf.format.sampleRate / 200))
        var base = [Float](repeating: 0, count: (n + per - 1) / per)
        for b in base.indices {
            let start = b * per, len = vDSP_Length(min(per, n - start))
            var l: Float = 0, r: Float = 0
            vDSP_maxmgv(buf.floatChannelData![0] + start, 1, &l, len)
            vDSP_maxmgv(buf.floatChannelData![1] + start, 1, &r, len)
            base[b] = max(l, r)
        }
        var levels = [base]
        while levels.last!.count > 256 {
            let p = levels.last!
            levels.append(stride(from: 0, to: p.count, by: 4).map { p[$0..<min($0 + 4, p.count)].max()! })
        }
        return Waveform(levels: levels)
    }

    /// Peak in [start, end) seconds, reading from the coarsest level that still resolves it.
    public func peak(from start: Double, to end: Double) -> Float {
        var level = 0, rate = binsPerSecond
        while level + 1 < levels.count && (end - start) * rate > 8 { level += 1; rate /= 4 }
        let data = levels[level]
        let a = min(max(0, Int(start * rate)), data.count), b = min(data.count, max(a + 1, Int(end * rate)))
        return a < b ? data[a..<b].max()! : 0
    }
}

public enum AudioAnalysis {
    /// Ranges (seconds) whose RMS stays below `thresholdDB` for at least `minDuration`, shrunk by `padding` on each side.
    public static func silence(_ buf: AVAudioPCMBuffer, thresholdDB: Double = -38, minDuration: Double = 0.6, padding: Double = 0.1) -> [ClosedRange<Double>] {
        let sr = buf.format.sampleRate, win = Int(sr / 100), n = Int(buf.frameLength)
        let threshold = Float(pow(10, thresholdDB / 20))
        var out: [ClosedRange<Double>] = []
        var runStart: Int?
        func close(_ end: Int) {
            guard let s = runStart else { return }
            runStart = nil
            let a = Double(s) / sr, b = Double(end) / sr
            if b - a >= minDuration, b - a > 2 * padding { out.append((a + padding)...(b - padding)) }
        }
        var i = 0
        while i < n {
            let len = vDSP_Length(min(win, n - i))
            var l: Float = 0, r: Float = 0
            vDSP_rmsqv(buf.floatChannelData![0] + i, 1, &l, len)
            vDSP_rmsqv(buf.floatChannelData![1] + i, 1, &r, len)
            if max(l, r) < threshold { if runStart == nil { runStart = i } } else { close(i) }
            i += win
        }
        close(n)
        return out
    }

    /// Onset times (seconds) from half-wave-rectified energy flux with an adaptive threshold.
    public static func beats(_ buf: AVAudioPCMBuffer, sensitivity: Float = 1.5) -> [Double] {
        let sr = buf.format.sampleRate, hop = 512, n = Int(buf.frameLength) / hop
        guard n > 8 else { return [] }
        var energy = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var v: Float = 0
            vDSP_measqv(buf.floatChannelData![0] + i * hop, 1, &v, vDSP_Length(hop))
            energy[i] = log10(v + 1e-7)
        }
        var flux = [Float](repeating: 0, count: n)
        for i in 1..<n { flux[i] = max(0, energy[i] - energy[i - 1]) }
        let w = Int(sr / Double(hop) / 2)
        var out: [Double] = []
        for i in 1..<(n - 1) where flux[i] >= flux[i - 1] && flux[i] > flux[i + 1] {
            let lo = max(0, i - w), hi = min(n, i + w)
            let mean = flux[lo..<hi].reduce(0, +) / Float(hi - lo)
            let t = Double(i * hop) / sr
            if flux[i] > max(0.35, mean * (1 + sensitivity)), out.last.map({ t - $0 > 0.18 }) ?? true { out.append(t) }
        }
        return out
    }

    /// Integrated loudness in LUFS per ITU-R BS.1770-4 (K-weighting, 400 ms blocks, absolute and relative gating).
    /// Input must be 48 kHz; the published filter coefficients are specified at that rate.
    public static func integratedLUFS(_ buf: AVAudioPCMBuffer) -> Double? {
        guard buf.format.sampleRate == 48000 else { return nil }
        let n = Int(buf.frameLength), block = 19200, hop = 4800
        guard n >= block else { return nil }
        var power = [Double](repeating: 0, count: n)
        for c in 0..<Int(buf.format.channelCount) {
            var x = Array(UnsafeBufferPointer(start: buf.floatChannelData![c], count: n)).map(Double.init)
            biquad(&x, b: (1.53512485958697, -2.69169618940638, 1.19839281085285), a: (-1.69065929318241, 0.73248077421585))
            biquad(&x, b: (1, -2, 1), a: (-1.99004745483398, 0.99007225036621))
            for i in 0..<n { power[i] += x[i] * x[i] }
        }
        var blocks: [Double] = []
        var s = 0
        while s + block <= n {
            var sum = 0.0
            power.withUnsafeBufferPointer { vDSP_sveD($0.baseAddress! + s, 1, &sum, vDSP_Length(block)) }
            blocks.append(sum / Double(block))
            s += hop
        }
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
        let abs_ = blocks.filter { $0 > 0 && lufs($0) > -70 }
        guard !abs_.isEmpty else { return nil }
        let gate = lufs(abs_.reduce(0, +) / Double(abs_.count)) - 10
        let kept = abs_.filter { lufs($0) > gate }
        return kept.isEmpty ? nil : lufs(kept.reduce(0, +) / Double(kept.count))
    }

    private static func biquad(_ x: inout [Double], b: (Double, Double, Double), a: (Double, Double)) {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in x.indices {
            let v = x[i]
            let y = b.0 * v + b.1 * x1 + b.2 * x2 - a.0 * y1 - a.1 * y2
            x2 = x1; x1 = v; y2 = y1; y1 = y
            x[i] = y
        }
    }
}
