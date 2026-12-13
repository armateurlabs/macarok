@preconcurrency import AVFoundation
import Foundation
import MacarokAI
import Observation
import Speech

@Observable @MainActor
final class AIVoiceInputController: NSObject {
    private(set) var isRecording = false
    private(set) var isTranscribing = false
    private(set) var liveTranscript = ""
    private(set) var audioLevel: Float = 0
    private(set) var voiceError: String?
    private(set) var speakingMessageID: String?

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var levelTimer: Timer?
    private var activeEngineKind: AIVoiceEngine = .appleOnDevice
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Voice Input (STT)

    func startRecording(configuration: AIConfiguration) async {
        guard !isRecording && !isTranscribing else { return }
        voiceError = nil
        liveTranscript = ""
        audioLevel = 0
        activeEngineKind = configuration.voiceEngine

        let micGranted = await requestMicrophonePermission()
        guard micGranted else {
            voiceError = "Microphone access denied. Enable Macarok in System Settings › Privacy & Security › Microphone."
            return
        }

        switch configuration.voiceEngine {
        case .appleOnDevice:
            await startAppleSpeechRecording(language: configuration.voiceLanguage)
        case .whisperLocal, .openAIWhisper:
            startFileRecording()
        }
    }

    func stopRecording(configuration: AIConfiguration, keyStore: AIAPIKeyStoring) async -> String {
        guard isRecording else { return "" }
        isRecording = false
        audioLevel = 0
        levelTimer?.invalidate()
        levelTimer = nil

        switch activeEngineKind {
        case .appleOnDevice:
            let final = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            stopAppleSpeechResources()
            return final

        case .openAIWhisper:
            let url = finishFileRecording()
            guard let url else { return "" }
            defer { try? FileManager.default.removeItem(at: url) }
            isTranscribing = true
            defer { isTranscribing = false }
            do {
                let text = try await transcribeWithOpenAI(fileURL: url, configuration: configuration, keyStore: keyStore)
                liveTranscript = text
                return text
            } catch {
                voiceError = error.localizedDescription
                return ""
            }

        case .whisperLocal:
            let url = finishFileRecording()
            guard let url else { return "" }
            defer { try? FileManager.default.removeItem(at: url) }
            isTranscribing = true
            defer { isTranscribing = false }
            do {
                let text = try await transcribeWithLocalWhisper(fileURL: url, language: configuration.voiceLanguage)
                liveTranscript = text
                return text
            } catch {
                voiceError = error.localizedDescription
                return ""
            }
        }
    }

    func cancelRecording() {
        isRecording = false
        isTranscribing = false
        liveTranscript = ""
        audioLevel = 0
        levelTimer?.invalidate()
        levelTimer = nil
        stopAppleSpeechResources()
        if let url = finishFileRecording() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Text-to-Speech (Read Aloud)

    func toggleSpeak(messageID: String, text: String, language: String) {
        if speakingMessageID == messageID {
            stopSpeaking()
            return
        }
        stopSpeaking()
        let cleaned = text
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " code block ", options: .regularExpression)
            .replacingOccurrences(of: "[#*`_>]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let utterance = AVSpeechUtterance(string: cleaned)
        let localeCode = (language == "auto" || language.isEmpty) ? Locale.current.identifier : language
        if let voice = AVSpeechSynthesisVoice(language: localeCode) {
            utterance.voice = voice
        }
        speakingMessageID = messageID
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingMessageID = nil
    }

    // MARK: - Apple Speech (On-Device / Live Streaming)

    private func startAppleSpeechRecording(language: String) async {
        let authStatus = await requestSpeechAuthorization()
        guard authStatus == .authorized else {
            voiceError = "Speech Recognition access denied. Enable Macarok in System Settings › Privacy & Security › Speech Recognition."
            return
        }

        let locale: Locale
        if language == "auto" || language.isEmpty {
            locale = Locale.current
        } else {
            locale = Locale(identifier: language)
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
            voiceError = "Apple Speech recognizer is unavailable for \(locale.identifier)."
            return
        }
        guard recognizer.isAvailable else {
            voiceError = "Apple Speech recognizer is currently unavailable."
            return
        }

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            voiceError = "No active audio input microphone detected."
            return
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let rms = Self.computeRMS(buffer: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.audioLevel = min(1.0, max(0.05, rms * 6.0))
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            voiceError = "Could not start audio input: \(error.localizedDescription)"
            return
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        self.isRecording = true

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    self.liveTranscript = result.bestTranscription.formattedString
                }
                if let error, self.isRecording {
                    let nsError = error as NSError
                    // Ignore benign cancellation codes
                    if nsError.code != 216 && nsError.code != 203 {
                        self.voiceError = error.localizedDescription
                    }
                }
            }
        }
    }

    private func stopAppleSpeechResources() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
    }

    // MARK: - File Recording (OpenAI Whisper & Local Whisper)

    private func startFileRecording() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macarok-voice-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                voiceError = "Could not start microphone recording."
                return
            }
            self.audioRecorder = recorder
            self.recordingURL = url
            self.isRecording = true
            self.levelTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let rec = self.audioRecorder, self.isRecording else { return }
                    rec.updateMeters()
                    let db = rec.averagePower(forChannel: 0)
                    let normalized = max(0.05, min(1.0, (db + 55.0) / 55.0))
                    self.audioLevel = normalized
                }
            }
        } catch {
            voiceError = "Could not initialize audio recorder: \(error.localizedDescription)"
        }
    }

    private func finishFileRecording() -> URL? {
        audioRecorder?.stop()
        audioRecorder = nil
        let url = recordingURL
        recordingURL = nil
        return url
    }

    private func transcribeWithOpenAI(fileURL: URL, configuration: AIConfiguration, keyStore: AIAPIKeyStoring) async throws -> String {
        guard let apiKey = keyStore.apiKey(for: .openai), !apiKey.isEmpty else {
            throw NSError(domain: "MacarokVoice", code: 1, userInfo: [NSLocalizedDescriptionKey: "No OpenAI API key saved. Add one in Settings › AI or switch Speech Engine to Apple Speech (On-Device)."])
        }
        let base = configuration.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let endpoint = URL(string: "\(base)/audio/transcriptions") else {
            throw NSError(domain: "MacarokVoice", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid OpenAI base URL."])
        }

        let audioData = try Data(contentsOf: fileURL)
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("model", "whisper-1")
        if configuration.voiceLanguage != "auto" && !configuration.voiceLanguage.isEmpty {
            let shortLang = String(configuration.voiceLanguage.prefix(2))
            appendField("language", shortLang)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = String(data: data.prefix(1024), encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "MacarokVoice", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func transcribeWithLocalWhisper(fileURL: URL, language: String) async throws -> String {
        let candidates = ["whisper-cli", "whisper-cpp", "whisper"]
        guard let executable = candidates.compactMap({ ShellPathResolver.resolveExecutable($0) }).first else {
            throw NSError(domain: "MacarokVoice", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "No local whisper binary found in PATH (tried whisper-cli, whisper-cpp, whisper). Install whisper-cpp via Homebrew or switch Speech Engine to Apple Speech (On-Device)."
            ])
        }
        let langCode = (language == "auto" || language.isEmpty) ? "auto" : String(language.prefix(2))
        return try await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            // Local Whisper saturates every core; at utility QoS the decoder threads of playback keep priority.
            proc.qualityOfService = .utility
            if executable.hasSuffix("whisper") && !executable.contains("cpp") {
                proc.arguments = [fileURL.path, "--language", langCode == "auto" ? "" : langCode, "--output_format", "txt"]
                    .filter { !$0.isEmpty }
            } else {
                proc.arguments = ["-f", fileURL.path, "-l", langCode, "--no-timestamps"]
            }
            let out = Pipe()
            let err = Pipe()
            proc.standardOutput = out
            proc.standardError = err
            try proc.run()
            proc.waitUntilExit()
            let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if proc.terminationStatus != 0 {
                let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "whisper exited with \(proc.terminationStatus)"
                throw NSError(domain: "MacarokVoice", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errText.trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    // MARK: - Permissions & Audio Helpers

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default: return false
        }
    }

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        return sqrt(sum / Float(frameLength))
    }
}

extension AIVoiceInputController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.speakingMessageID = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.speakingMessageID = nil
        }
    }
}
