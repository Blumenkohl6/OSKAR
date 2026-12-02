import AVFoundation
import Speech

/// Spracherkennung (Apple Speech, bevorzugt on-device) mit automatischem Ende nach einer Sprechpause.
@MainActor
final class SpeechInput {
    static let shared = SpeechInput()

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Error>?
    private var transcript = ""
    var onPartial: ((String) -> Void)?

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        #if os(iOS)
        let mic = await AVAudioApplication.requestRecordPermission()
        #else
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        #endif
        return speech && mic
    }

    /// Hört zu, bis der Nutzer ~1,4 s schweigt, und liefert den erkannten Text.
    func listen(language: String = Prefs.language, silence: Double = 1.4) async throws -> String {
        guard await Self.requestPermissions() else {
            throw NSError(domain: "OSKAR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Mikrofon- oder Spracherkennungszugriff fehlt."])
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)), recognizer.isAvailable else {
            throw NSError(domain: "OSKAR", code: 11, userInfo: [NSLocalizedDescriptionKey: "Spracherkennung für \(language) nicht verfügbar."])
        }
        cancel()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // duckOthers: laufende Musik wird beim Zuhören nur leiser (bessere Erkennung), nie pausiert.
        // allowBluetoothA2DP: sonst schaltet iOS die Ausgabe von Bluetooth-Kopfhörern weg – Spotify pausiert dann.
        try session.setCategory(.playAndRecord, mode: .measurement,
                                options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        transcript = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
            let level = Self.rms(buffer)
            Task { @MainActor in SwarmSignal.shared.level = max(SwarmSignal.shared.level, level) }
        }
        engine.prepare()
        try engine.start()
        SwarmSignal.shared.mode = .listening

        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.onPartial?(self.transcript)
                        self.armSilenceTimer(silence)
                        if result.isFinal { self.complete(nil) }
                    } else if error != nil {
                        self.complete(self.transcript.isEmpty ? error : nil)
                    }
                }
            }
            // Wenn gar nichts gesagt wird, nach 8 s aufgeben
            armSilenceTimer(8)
        }
    }

    func stop() { complete(nil) }

    func cancel() {
        silenceTimer?.cancel()
        task?.cancel()
        teardown()
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    private func armSilenceTimer(_ seconds: Double) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.complete(nil)
        }
    }

    private func complete(_ error: Error?) {
        guard let cont = continuation else { return }
        continuation = nil
        silenceTimer?.cancel()
        request?.endAudio()
        task?.finish()
        teardown()
        if let error { cont.resume(throwing: error) } else { cont.resume(returning: transcript) }
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request = nil
        task = nil
        if SwarmSignal.shared.mode == .listening { SwarmSignal.shared.mode = .idle }
        #if os(iOS)
        // Audio wieder freigeben (andere Apps bekommen ihre normale Lautstärke zurück)
        if !SpeechOutput.shared.isSpeaking {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        let db = 20 * log10(sqrt(sum / Float(n)) + 1e-7)
        return max(0, min(1, (db + 50) / 40))
    }
}
