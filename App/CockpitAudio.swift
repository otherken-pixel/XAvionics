import Foundation
import AVFoundation

/// Authentic Garmin G500 TXi / GFC 500 / GTX 345 / TAWS audio engine:
/// Procedural AVAudioEngine tones (Cavalry Charge AP DISC, C-chord altitude alerter, chimes)
/// plus AVSpeechSynthesizer voice callouts (Minimums, 500, Vertical Track, Traffic, Terrain).
@MainActor
final class CockpitAudio: ObservableObject {
    static let shared = CockpitAudio()

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "cockpitAudioEnabled") }
    }
    @Published var voiceEnabled: Bool {
        didSet { UserDefaults.standard.set(voiceEnabled, forKey: "cockpitVoiceEnabled") }
    }
    /// First-launch setup keeps the demo flight quiet and avoids simulator audio-engine deadlocks.
    var setupMuted = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    private let speech = AVSpeechSynthesizer()
    private let radioSpeech = AVSpeechSynthesizer()
    let vhfDSP = VHFRadioAudioDSP()
    private var engineReady = false

    private var lastCallout: [String: Date] = [:]
    private var abnormalDisconnectTimer: Timer?

    private init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "cockpitAudioEnabled") == nil ? true : d.bool(forKey: "cockpitAudioEnabled")
        voiceEnabled = d.object(forKey: "cockpitVoiceEnabled") == nil ? true : d.bool(forKey: "cockpitVoiceEnabled")
    }

    private var engineConfigured = false

    private func setupEngine() {
        guard !engineConfigured else { return }
        engineConfigured = true
        #if os(iOS)
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.55
        if (try? engine.start()) != nil {
            engineReady = true
        }
    }

    private var isUnitTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func ensureRunning() -> Bool {
        guard enabled, !setupMuted, !isUnitTest else { return false }
        setupEngine()
        if !engine.isRunning {
            engineReady = (try? engine.start()) != nil
        }
        return engineReady
    }

    // MARK: - Authentic Garmin Procedural Tones

    /// GFC 500 "Cavalry Charge" autopilot disconnect warble.
    func playAutopilotDisconnect() {
        guard ensureRunning() else { return }
        let notes: [(freq: Double, dur: Double)] = [
            (1046.5, 0.085), (880.0, 0.085), (1046.5, 0.085), (659.25, 0.14),
            (1046.5, 0.085), (880.0, 0.085), (1046.5, 0.085), (659.25, 0.16),
        ]
        playSequence(notes, harmonic: 0.25, gain: 0.42)
    }

    /// AFMS §3: abnormal AP disconnect loops the tone until AP DISC is pressed.
    func startAbnormalDisconnectTone() {
        guard abnormalDisconnectTimer == nil else { return }
        playAutopilotDisconnect()
        abnormalDisconnectTimer = Timer.scheduledTimer(withTimeInterval: 1.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.playAutopilotDisconnect() }
        }
    }

    func silenceAbnormalDisconnectTone() {
        abnormalDisconnectTimer?.invalidate()
        abnormalDisconnectTimer = nil
    }

    /// G500 TXi Altitude Alerter C-chord chime (1000 ft / 200 ft / deviation).
    func playAltitudeAlert() {
        guard ensureRunning() else { return }
        playChord(frequencies: [523.25, 659.25, 783.99], duration: 0.34, gain: 0.30)
    }

    /// Subtle Flight Stream / message arrival chime.
    func playChime() {
        guard ensureRunning() else { return }
        playChord(frequencies: [880.0, 1318.5], duration: 0.18, gain: 0.22)
    }

    /// Crisp VHF radio mic-key click / squelch tail for realistic ATC audio.
    func playRadioSquelch(keyDown: Bool = false) {
        guard ensureRunning() else { return }
        let sr = format.sampleRate
        let dur = keyDown ? 0.055 : 0.095
        let frames = Int(dur * sr)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        guard let ch = buf.floatChannelData?[0] else { return }
        var state: UInt32 = keyDown ? 0x13579BDF : 0x2468ACE1
        var lp: Double = 0
        for i in 0..<frames {
            state = state &* 1664525 &+ 1013904223
            let white = (Double(state & 0xFFFF) / 32768.0) - 1.0
            // Simple 1-pole low-pass to approximate VHF radio band noise
            lp += (white - lp) * 0.22
            let env = keyDown ? (1.0 - Double(i) / Double(frames)) : sin(Double(i) / Double(frames) * .pi)
            let click = i < 120 ? sin(Double(i) * 0.45) * 0.35 : 0
            ch[i] = Float((lp * 0.16 + click) * env)
        }
        player.stop()
        player.scheduleBuffer(buf, at: nil, options: [])
        player.play()
    }

    /// Speaks an ATC controller transmission or ATIS broadcast on the dedicated radio voice channel.
    func speakRadio(_ text: String, pitch: Float = 1.0, rate: Float = 0.52, interrupt: Bool = true) {
        speakRadioSegments([text], pitch: pitch, rate: rate, pauseSeconds: 0, interrupt: interrupt)
    }

    /// Speaks multi-part clearances (CRAFT, holds, ATIS) with realistic breath pauses between segments
    /// so pilots can comfortably copy onto an external EFB scratchpad.
    func speakRadioSegments(_ segments: [String], pitch: Float = 1.0, rate: Float = 0.50,
                            pauseSeconds: TimeInterval = 0.55, interrupt: Bool = true) {
        let nonEmpty = segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard enabled, voiceEnabled, !setupMuted, !nonEmpty.isEmpty, !isUnitTest else { return }
        if interrupt && radioSpeech.isSpeaking {
            radioSpeech.stopSpeaking(at: .immediate)
        }
        playRadioSquelch(keyDown: false)
        let voice = AVSpeechSynthesisVoice(language: "en-US")
        for (idx, seg) in nonEmpty.enumerated() {
            let utterance = AVSpeechUtterance(string: seg)
            utterance.voice = voice
            utterance.rate = rate
            utterance.pitchMultiplier = pitch
            utterance.volume = 0.90
            if idx < nonEmpty.count - 1 && pauseSeconds > 0 {
                utterance.postUtteranceDelay = pauseSeconds
            }
            radioSpeech.speak(utterance)
        }
    }

    var isRadioSpeaking: Bool { radioSpeech.isSpeaking || vhfDSP.isPlaying }

    func stopRadioSpeech() {
        if radioSpeech.isSpeaking {
            radioSpeech.stopSpeaking(at: .immediate)
        }
        vhfDSP.stop()
    }

    /// Plays Gemini TTS WAV/PCM audio through the VHF AM aviation headset DSP chain.
    func playRadioAudioData(
        _ data: Data,
        sampleRate: Double = 24_000,
        distanceFactor: Float = 0.12,
        volume: Float = 0.92,
        interrupt: Bool = true,
        onFinished: (() -> Void)? = nil
    ) {
        guard enabled, voiceEnabled, !setupMuted else {
            onFinished?()
            return
        }
        if interrupt && radioSpeech.isSpeaking {
            radioSpeech.stopSpeaking(at: .immediate)
        }
        playRadioSquelch(keyDown: false)
        vhfDSP.playAudioData(
            data,
            sampleRate: sampleRate,
            distanceFactor: distanceFactor,
            volume: volume,
            interrupt: interrupt,
            onFinished: onFinished
        )
    }

    /// Streams raw 24 kHz PCM16 chunks from `gemini-live-1` through the VHF AM DSP chain.
    func enqueueLiveRadioPCM(_ pcmData: Data, distanceFactor: Float = 0.10) {
        guard enabled, voiceEnabled else { return }
        vhfDSP.enqueueLivePCM16Chunk(pcmData, sampleRate: 24_000, distanceFactor: distanceFactor)
    }

    // MARK: - Garmin Voice Callouts

    func callMinimums() {
        speak("Minimums, minimums", key: "minimums", cooldown: 10)
    }

    func callFiveHundred() {
        speak("Five hundred", key: "500", cooldown: 30)
    }

    func callVerticalTrack() {
        speak("Vertical track", key: "vtrack", cooldown: 45)
    }

    func callTraffic(slot: Int, clock: Int, relAltFt: Int, distanceNM: Double) {
        let altWord = relAltFt > 300 ? "high" : relAltFt < -300 ? "low" : "same altitude"
        let miles = max(1, Int(distanceNM.rounded()))
        let unit = miles == 1 ? "mile" : "miles"
        speak("Traffic, \(clock) o'clock, \(altWord), \(miles) \(unit)", key: "tfc_\(slot)", cooldown: 25)
    }

    func callTerrain(pullUp: Bool) {
        if pullUp {
            if ensureRunning() {
                playSequence([(920, 0.10), (0, 0.05), (920, 0.10)], harmonic: 0.35, gain: 0.45)
            }
            speak("Terrain, pull up", key: "terrain_warn", cooldown: 10)
        } else {
            speak("Caution, terrain", key: "terrain_caut", cooldown: 20)
        }
    }

    func callSmartGlideActive(vgKt: Int, hasAirport: Bool) {
        if ensureRunning() {
            playChord(frequencies: [659.25, 987.77], duration: 0.28, gain: 0.30)
        }
        let phrase = hasAirport
            ? "Smart Glide active. Pitch for \(vgKt) knots."
            : "Smart Glide active. Pitch for \(vgKt) knots. No airport within glide range."
        speak(phrase, key: "sg_active", cooldown: 5)
    }

    func callSmartGlideApproachingAirport() {
        speak("Approaching airport", key: "sg_approaching", cooldown: 30)
    }

    func callSmartGlideBelowMinAGL() {
        speak("Airport below minimum altitude", key: "sg_min_agl", cooldown: 30)
    }

    func callSmartGlideDeactivated() {
        speak("Smart Glide deactivated", key: "sg_off", cooldown: 5)
    }

    /// GFC 500 AFMS §3 p. 3-5 & §7 p. 7-1: Underspeed / Overspeed protection voice alert.
    func callAirspeedProtection() {
        speak("Airspeed, airspeed", key: "gfc_airspeed", cooldown: 8)
    }

    /// GFC 500 AFMS §3 p. 3-5 & §7 p. 7-2: ESP 10-second auto-LVL autopilot engagement alert.
    func callEngagingAutopilot() {
        speak("Engaging autopilot", key: "gfc_esp_lvl", cooldown: 10)
    }

    private func speak(_ phrase: String, key: String, cooldown: TimeInterval) {
        guard enabled, voiceEnabled, !setupMuted, !isUnitTest else { return }
        let now = Date()
        if let prev = lastCallout[key], now.timeIntervalSince(prev) < cooldown { return }
        lastCallout[key] = now
        let utterance = AVSpeechUtterance(string: phrase)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.52
        utterance.pitchMultiplier = 0.96
        utterance.volume = 0.85
        speech.speak(utterance)
    }

    // MARK: - PCM Buffer Synthesis

    private func playSequence(_ notes: [(freq: Double, dur: Double)], harmonic: Double, gain: Double) {
        let sr = format.sampleRate
        let totalFrames = notes.reduce(0) { $0 + Int($1.dur * sr) }
        guard totalFrames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)) else { return }
        buf.frameLength = AVAudioFrameCount(totalFrames)
        guard let ch = buf.floatChannelData?[0] else { return }

        var offset = 0
        for note in notes {
            let frames = Int(note.dur * sr)
            for i in 0..<frames {
                if note.freq <= 0 {
                    ch[offset + i] = 0
                } else {
                    let t = Double(i) / sr
                    let env = min(1.0, min(Double(i) / 220.0, Double(frames - i) / 300.0))
                    let s = sin(2 * .pi * note.freq * t) + harmonic * sin(4 * .pi * note.freq * t)
                    ch[offset + i] = Float(s * gain * env)
                }
            }
            offset += frames
        }
        player.stop()
        player.scheduleBuffer(buf, at: nil, options: [])
        player.play()
    }

    private func playChord(frequencies: [Double], duration: Double, gain: Double) {
        let sr = format.sampleRate
        let frames = Int(duration * sr)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        guard let ch = buf.floatChannelData?[0] else { return }
        let scale = gain / Double(max(1, frequencies.count))
        for i in 0..<frames {
            let t = Double(i) / sr
            let attack = min(1.0, Double(i) / 400.0)
            let decay = exp(-t * 6.0)
            var sum = 0.0
            for f in frequencies { sum += sin(2 * .pi * f * t) }
            ch[i] = Float(sum * scale * attack * decay)
        }
        player.stop()
        player.scheduleBuffer(buf, at: nil, options: [])
        player.play()
    }
}
