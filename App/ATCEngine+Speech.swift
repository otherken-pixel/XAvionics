import AVFoundation
import Foundation
import QuartzCore
import Speech

extension ATCEngine {
    // MARK: - On-Device Speech Recognition (Non-Blocking Audio Session + Live Mic Meter)

    func startVoiceRecognition() {
        guard let start = beginMicStart() else { return }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finishMicStart(start) }
                guard self.isCurrentMicStart(start) else { return }
                guard status == .authorized else {
                    self.frequencyWarning = "Speech recognition permission denied — using 1-tap PTT mode instead."
                    self.voiceRecognitionEnabled = false
                    self.executeCurrentTransmission(spokenTranscript: nil)
                    return
                }
                await self.beginAudioCaptureAsync(start: start)
            }
        }
    }

    private func beginAudioCaptureAsync(start: Int) async {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            frequencyWarning = "Speech recognizer unavailable — completing call via 1-tap PTT."
            executeCurrentTransmission(spokenTranscript: nil)
            return
        }

        #if os(iOS)
        let sessionOK = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .bluetoothHeadset])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
                return true
            } catch {
                return false
            }
        }.value
        guard isCurrentMicStart(start) else { return }
        guard sessionOK else {
            frequencyWarning = "Microphone session unavailable — using 1-tap PTT."
            executeCurrentTransmission(spokenTranscript: nil)
            return
        }
        #endif

        do {
            let audioEngine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            var lastMeterUpdate: CFTimeInterval = 0
            var lastQuantizedLevel: Float = -1
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                // Compute RMS level for live PTT mic bar, throttled to ~15 Hz and quantized to 5% steps
                let now = CACurrentMediaTime()
                guard now - lastMeterUpdate >= 0.066 else { return }
                guard let ch = buffer.floatChannelData?[0] else { return }
                let count = Int(buffer.frameLength)
                guard count > 0 else { return }
                var sum: Float = 0
                for i in 0..<count { sum += ch[i] * ch[i] }
                let rms = sqrt(sum / Float(count))
                let norm = min(1.0, max(0.0, rms * 14.0))
                let quantized = (norm * 20).rounded() / 20
                lastMeterUpdate = now
                guard quantized != lastQuantizedLevel else { return }
                lastQuantizedLevel = quantized
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.micInputLevel != quantized {
                        self.micInputLevel = quantized
                    }
                }
            }

            audioEngine.prepare()
            try audioEngine.start()

            self.speechAudioEngine = audioEngine
            self.recognitionRequest = request
            self.liveSpokenText = ""
            self.micInputLevel = 0
            self.isListeningMic = true
            CockpitAudio.shared.playRadioSquelch(keyDown: true)

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        self.liveSpokenText = result.bestTranscription.formattedString
                    }
                    if error != nil && self.isListeningMic {
                        self.stopVoiceRecognition(evaluate: !self.liveSpokenText.isEmpty)
                    }
                }
            }
        } catch {
            frequencyWarning = "Microphone capture error — using 1-tap PTT."
            isListeningMic = false
            micInputLevel = 0
            executeCurrentTransmission(spokenTranscript: nil)
        }
    }

    func stopVoiceRecognition(evaluate: Bool) {
        let captured = liveSpokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        speechAudioEngine?.stop()
        speechAudioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        speechAudioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isListeningMic = false
        micInputLevel = 0
        #if os(iOS)
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        }
        #endif
        if evaluate {
            executeCurrentTransmission(spokenTranscript: captured.isEmpty ? nil : captured)
        }
    }
}

#if os(iOS)
extension AVAudioSession.CategoryOptions {
    /// The option for Bluetooth headsets with a microphone, which Xcode 26 renamed.
    static var bluetoothHeadset: Self {
        #if compiler(>=6.2)
        return .allowBluetoothHFP
        #else
        return .allowBluetooth
        #endif
    }
}
#endif
