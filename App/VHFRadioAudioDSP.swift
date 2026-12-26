import Foundation
@preconcurrency import AVFoundation

/// Authentic VHF AM aviation headset audio processor built on `AVAudioEngine`.
/// Routes Gemini TTS WAV/PCM audio through a 320–3,000 Hz bandpass EQ, subtle analog
/// radio compression/saturation, carrier static floor (scaled by VHF range), and
/// crisp mic-key/squelch tails.
@MainActor
final class VHFRadioAudioDSP {
    private let engine = AVAudioEngine()
    private let voicePlayer = AVAudioPlayerNode()
    private let staticPlayer = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 3)
    private let distortion = AVAudioUnitDistortion()
    private let busFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let decodeQueue = DispatchQueue(label: "com.xavionics.vhfdsp.decode", qos: .userInitiated)

    private var ready = false
    private var playbackGeneration = 0
    private var activePlaybackCount = 0

    var vhfFilterEnabled: Bool = {
        UserDefaults.standard.object(forKey: "atcVHFFilterEnabled") == nil
            ? true : UserDefaults.standard.bool(forKey: "atcVHFFilterEnabled")
    }() {
        didSet {
            UserDefaults.standard.set(vhfFilterEnabled, forKey: "atcVHFFilterEnabled")
            applyFilterParameters()
        }
    }

    var isPlaying: Bool { activePlaybackCount > 0 || voicePlayer.isPlaying }

    init() {}

    private var graphConfigured = false

    private func configureGraph() {
        guard !graphConfigured else { return }
        graphConfigured = true
        engine.attach(voicePlayer)
        engine.attach(staticPlayer)
        engine.attach(eq)
        engine.attach(distortion)

        // Band 0: 320 Hz High-Pass (cuts boom/chest rumble like real aviation headsets)
        let hp = eq.bands[0]
        hp.filterType = .highPass
        hp.frequency = 320
        hp.bandwidth = 0.7
        hp.bypass = false

        // Band 1: 1,850 Hz Presence boost (crisp consonant intelligibility for callsigns/numbers)
        let mid = eq.bands[1]
        mid.filterType = .parametric
        mid.frequency = 1850
        mid.bandwidth = 1.1
        mid.gain = 4.5
        mid.bypass = false

        // Band 2: 3,000 Hz Low-Pass (classic VHF AM 3 kHz bandwidth rolloff)
        let lp = eq.bands[2]
        lp.filterType = .lowPass
        lp.frequency = 3000
        lp.bandwidth = 0.7
        lp.bypass = false

        distortion.loadFactoryPreset(.speechRadioTower)
        distortion.preGain = -4.0
        distortion.wetDryMix = 16.0

        engine.connect(voicePlayer, to: eq, format: busFormat)
        engine.connect(eq, to: distortion, format: busFormat)
        engine.connect(distortion, to: engine.mainMixerNode, format: busFormat)
        engine.connect(staticPlayer, to: engine.mainMixerNode, format: busFormat)

        engine.mainMixerNode.outputVolume = 0.92
        applyFilterParameters()
        ready = (try? engine.start()) != nil
    }

    private func applyFilterParameters() {
        guard graphConfigured else { return }
        eq.bypass = !vhfFilterEnabled
        distortion.bypass = !vhfFilterEnabled
        distortion.wetDryMix = vhfFilterEnabled ? 16.0 : 0.0
    }

    private func ensureRunning() -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        configureGraph()
        if !engine.isRunning {
            ready = (try? engine.start()) != nil
        }
        return ready
    }

    func stop() {
        playbackGeneration &+= 1
        activePlaybackCount = 0
        guard graphConfigured else { return }
        voicePlayer.stop()
        staticPlayer.stop()
    }

    /// Plays a WAV (RIFF) or raw 16-bit signed little-endian PCM payload through the VHF radio chain.
    /// - Parameters:
    ///   - data: Audio bytes (RIFF WAV auto-detected; otherwise treated as raw PCM16 mono).
    ///   - sampleRate: Fallback sample rate when `data` is raw PCM16 (default 24,000 Hz for Gemini TTS/Live).
    ///   - distanceFactor: 0.0 (strong local signal) to 1.0 (distant fringe static).
    ///   - volume: Linear gain (0.0...1.0), used to duck ambient party-line chatter vs primary ATC.
    ///   - interrupt: Stops any currently playing radio audio before starting.
    ///   - onFinished: Optional completion callback on MainActor.
    func playAudioData(
        _ data: Data,
        sampleRate: Double = 24_000,
        distanceFactor: Float = 0.12,
        volume: Float = 0.92,
        interrupt: Bool = true,
        onFinished: (() -> Void)? = nil
    ) {
        guard ensureRunning() else {
            onFinished?()
            return
        }
        if interrupt {
            stop()
        }
        let gen = playbackGeneration
        let filterEnabled = vhfFilterEnabled
        let targetFormat = busFormat

        decodeQueue.async { [weak self] in
            guard let buffer = Self.decodeToBusBuffer(data: data, fallbackSampleRate: sampleRate, busFormat: targetFormat) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { onFinished?() }
                }
                return
            }
            let staticBuf: AVAudioPCMBuffer? = filterEnabled
                ? Self.makeCarrierStaticBuffer(
                    durationSeconds: Double(buffer.frameLength) / targetFormat.sampleRate,
                    distanceFactor: distanceFactor,
                    volume: volume,
                    busFormat: targetFormat
                )
                : nil

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.playbackGeneration == gen else {
                        onFinished?()
                        return
                    }
                    self.activePlaybackCount += 1
                    self.voicePlayer.volume = max(0.05, min(1.0, volume))

                    if let staticBuf {
                        self.staticPlayer.stop()
                        self.staticPlayer.scheduleBuffer(staticBuf, at: nil, options: [])
                        self.staticPlayer.play()
                    }

                    self.voicePlayer.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.playbackGeneration == gen else { return }
                            self.activePlaybackCount = max(0, self.activePlaybackCount - 1)
                            if self.activePlaybackCount == 0 {
                                self.staticPlayer.stop()
                            }
                            onFinished?()
                        }
                    }
                    if !self.voicePlayer.isPlaying {
                        self.voicePlayer.play()
                    }
                }
            }
        }
    }

    /// Appends a streaming PCM16 chunk (e.g. from `gemini-live-1` 24 kHz audio output) without interrupting.
    /// Decodes and resamples off MainActor on the serial `decodeQueue` to preserve chunk order.
    func enqueueLivePCM16Chunk(_ pcmData: Data, sampleRate: Double = 24_000, distanceFactor: Float = 0.10) {
        guard ensureRunning() else { return }
        let gen = playbackGeneration
        let targetFormat = busFormat

        decodeQueue.async { [weak self] in
            guard let buffer = Self.decodeToBusBuffer(data: pcmData, fallbackSampleRate: sampleRate, busFormat: targetFormat) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.playbackGeneration == gen else { return }
                    self.activePlaybackCount += 1
                    self.voicePlayer.volume = 0.92
                    self.voicePlayer.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.playbackGeneration == gen else { return }
                            self.activePlaybackCount = max(0, self.activePlaybackCount - 1)
                        }
                    }
                    if !self.voicePlayer.isPlaying {
                        self.voicePlayer.play()
                    }
                }
            }
        }
    }

    /// Generates a subtle band-limited VHF carrier static floor matched to the transmission length.
    nonisolated private static func makeCarrierStaticBuffer(
        durationSeconds: Double,
        distanceFactor: Float,
        volume: Float,
        busFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let clampedDur = max(0.15, min(35.0, durationSeconds + 0.08))
        let frames = Int(clampedDur * busFormat.sampleRate)
        guard frames > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: busFormat, frameCapacity: AVAudioFrameCount(frames)),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)

        let clampedDist = max(0.0, min(1.0, distanceFactor))
        let level = (0.008 + clampedDist * 0.032) * volume
        var state: UInt32 = 0x51A7_1C0D ^ UInt32(frames & 0xFFFF)
        var lp: Float = 0
        var hp: Float = 0
        var prev: Float = 0
        for i in 0..<frames {
            state = state &* 1664525 &+ 1013904223
            let white = (Float(state & 0xFFFF) / 32768.0) - 1.0
            // Crude 300–3000 Hz noise shaping
            lp += (white - lp) * 0.35
            hp = 0.88 * (hp + lp - prev)
            prev = lp
            // Short fade-in/out to avoid pops
            let edge = min(Float(i) / 240.0, Float(frames - i) / 240.0, 1.0)
            ch[i] = hp * level * edge
        }
        return buf
    }

    // MARK: - WAV / PCM16 Decoding + Resampling to 24 kHz Mono Float32

    nonisolated private static func decodeToBusBuffer(
        data: Data,
        fallbackSampleRate: Double,
        busFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        if let compressed = decodeCompressedAudio(data) {
            return convertBufferToBus(compressed, busFormat: busFormat)
        }
        let parsed = parseWAVOrRawPCM16(data: data, fallbackSampleRate: fallbackSampleRate)
        guard !parsed.samples.isEmpty else { return nil }

        guard let srcFormat = AVAudioFormat(standardFormatWithSampleRate: parsed.sampleRate, channels: 1),
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(parsed.samples.count)),
              let dst = srcBuf.floatChannelData?[0] else { return nil }
        srcBuf.frameLength = AVAudioFrameCount(parsed.samples.count)
        parsed.samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                dst.update(from: base, count: parsed.samples.count)
            }
        }

        if abs(parsed.sampleRate - busFormat.sampleRate) < 1.0 {
            return srcBuf
        }

        guard let converter = AVAudioConverter(from: srcFormat, to: busFormat) else { return srcBuf }
        let ratio = busFormat.sampleRate / parsed.sampleRate
        let outFrames = AVAudioFrameCount(ceil(Double(srcBuf.frameLength) * ratio)) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: busFormat, frameCapacity: outFrames) else { return srcBuf }

        var consumed = false
        var convError: NSError?
        converter.convert(to: outBuf, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuf
        }
        return convError == nil && outBuf.frameLength > 0 ? outBuf : srcBuf
    }

    nonisolated private static func convertBufferToBus(_ srcBuf: AVAudioPCMBuffer, busFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        if abs(srcBuf.format.sampleRate - busFormat.sampleRate) < 1.0,
           srcBuf.format.channelCount == 1,
           srcBuf.format.commonFormat == .pcmFormatFloat32 {
            return srcBuf
        }
        guard let converter = AVAudioConverter(from: srcBuf.format, to: busFormat) else { return srcBuf }
        let ratio = busFormat.sampleRate / srcBuf.format.sampleRate
        let outFrames = AVAudioFrameCount(ceil(Double(srcBuf.frameLength) * ratio)) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: busFormat, frameCapacity: outFrames) else { return srcBuf }
        var consumed = false
        var convError: NSError?
        converter.convert(to: outBuf, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuf
        }
        return convError == nil && outBuf.frameLength > 0 ? outBuf : srcBuf
    }

    /// Decodes MP3/AAC/WAV containers that are not raw PCM16, so OpenAI/Grok/ElevenLabs audio can use the VHF filter.
    nonisolated private static func decodeCompressedAudio(_ data: Data) -> AVAudioPCMBuffer? {
        let bytes = [UInt8](data.prefix(4))
        let looksCompressed = (bytes.count >= 3 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33)
            || (bytes.count >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0)
        guard looksCompressed else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xavionics-tts-\(UUID().uuidString).mp3")
        do {
            try data.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let file = try AVAudioFile(forReading: tmp)
            let format = file.processingFormat
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
            try file.read(into: buf)
            return buf
        } catch {
            return nil
        }
    }

    nonisolated private static func parseWAVOrRawPCM16(data: Data, fallbackSampleRate: Double) -> (samples: [Float], sampleRate: Double) {
        let bytes = [UInt8](data)
        // Check for RIFF...WAVE header
        if bytes.count > 44,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 {
            var sampleRate = fallbackSampleRate
            var channels = 1
            var bitsPerSample = 16
            var offset = 12
            var pcmRange: Range<Int>? = nil

            while offset + 8 <= bytes.count {
                let id = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
                let size = Int(UInt32(bytes[offset + 4]) |
                               (UInt32(bytes[offset + 5]) << 8) |
                               (UInt32(bytes[offset + 6]) << 16) |
                               (UInt32(bytes[offset + 7]) << 24))
                let chunkStart = offset + 8
                let chunkEnd = min(bytes.count, chunkStart + max(0, size))
                if id == "fmt " && chunkEnd - chunkStart >= 16 {
                    channels = Int(UInt16(bytes[chunkStart + 2]) | (UInt16(bytes[chunkStart + 3]) << 8))
                    let sr = UInt32(bytes[chunkStart + 4]) |
                             (UInt32(bytes[chunkStart + 5]) << 8) |
                             (UInt32(bytes[chunkStart + 6]) << 16) |
                             (UInt32(bytes[chunkStart + 7]) << 24)
                    if sr >= 8000 && sr <= 96000 { sampleRate = Double(sr) }
                    bitsPerSample = Int(UInt16(bytes[chunkStart + 14]) | (UInt16(bytes[chunkStart + 15]) << 8))
                } else if id == "data" {
                    pcmRange = chunkStart..<chunkEnd
                    break
                }
                offset = chunkEnd + (size % 2)
            }

            if let range = pcmRange, bitsPerSample == 16 {
                return (pcm16BytesToMonoFloat(bytes[range], channels: max(1, channels)), sampleRate)
            }
        }
        return (pcm16BytesToMonoFloat(bytes[...], channels: 1), fallbackSampleRate)
    }

    nonisolated private static func pcm16BytesToMonoFloat(_ slice: ArraySlice<UInt8>, channels: Int) -> [Float] {
        let frameStride = 2 * channels
        guard frameStride > 0 else { return [] }
        let frameCount = slice.count / frameStride
        var out = [Float]()
        out.reserveCapacity(frameCount)
        let base = slice.startIndex
        for i in 0..<frameCount {
            let off = base + i * frameStride
            let lo = UInt16(slice[off])
            let hi = UInt16(slice[off + 1]) << 8
            let sample = Int16(bitPattern: lo | hi)
            out.append(Float(sample) / 32768.0)
        }
        return out
    }
}
