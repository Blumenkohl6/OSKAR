import AVFoundation
import Speech

/// Spracherkennung mit automatischem Ende nach einer Sprechpause. Ab macOS/iOS 26 über SpeechAnalyzer
/// (lokal, genauer), sonst über SFSpeechRecognizer (bevorzugt on-device).
@MainActor
final class SpeechInput {
    static let shared = SpeechInput()

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Error>?
    private var transcript = ""
    // SpeechAnalyzer-Sitzung (als Closures, weil gespeicherte Properties keine @available-Typen haben dürfen)
    private var analyzerFinish: (() async -> String)?
    private var analyzerCancel: (() -> Void)?
    var onPartial: ((String) -> Void)?

    // Selbstregelnde Pegel-Anzeige: Grundrauschen und Spitzen werden mitgeführt, damit der Schwarm
    // auf jedem Gerät gleich stark reagiert (iPhone/iPad liefern im Messmodus ohne Verstärkung viel leiser).
    private var noiseFloor: Float = -60
    private var peak: Float = -35
    private var levelLog = 0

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
        cancel()
        let analyzer: AnyObject?
        if #available(macOS 26.0, iOS 26.0, *) {
            analyzer = await AnalyzerSession.make(language: language)
        } else {
            analyzer = nil
        }
        let recognizer: SFSpeechRecognizer?
        if analyzer == nil {
            guard let r = SFSpeechRecognizer(locale: Locale(identifier: language)), r.isAvailable else {
                throw NSError(domain: "OSKAR", code: 11, userInfo: [NSLocalizedDescriptionKey: "Spracherkennung für \(language) nicht verfügbar."])
            }
            recognizer = r
        } else {
            recognizer = nil
        }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // duckOthers: laufende Musik wird beim Zuhören nur leiser (bessere Erkennung), nie pausiert.
        // allowBluetoothA2DP: sonst schaltet iOS die Ausgabe von Bluetooth-Kopfhörern weg – Spotify pausiert dann.
        try session.setCategory(.playAndRecord, mode: .measurement,
                                options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        transcript = ""
        noiseFloor = -60; peak = -35; levelLog = 0

        if #available(macOS 26.0, iOS 26.0, *), let session = analyzer as? AnalyzerSession {
            return try await listen(with: session, silence: silence)
        }
        guard let recognizer else { throw CancellationError() }
        #if DEBUG
        print("[OSKAR.Sprache] SFSpeechRecognizer aktiv"); fflush(stdout)
        #endif

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req

        try startEngine { buffer in req.append(buffer) }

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

    @available(macOS 26.0, iOS 26.0, *)
    private func listen(with session: AnalyzerSession, silence: Double) async throws -> String {
        session.onText = { [weak self] text in
            guard let self, self.continuation != nil else { return }
            self.transcript = text
            self.onPartial?(text)
            self.armSilenceTimer(silence)
        }
        session.onError = { [weak self] error in
            #if DEBUG
            print("[OSKAR.Sprache] SpeechAnalyzer-Fehler: \(error)")
            #endif
            self?.complete(self?.transcript.isEmpty == false ? nil : error)
        }
        analyzerFinish = { await session.finish() }
        analyzerCancel = { session.cancel() }
        // Mikrofon zuerst starten: Puffer landen im Stream, bis der Analyzer sie abholt.
        // `start` darf nicht vorher abgewartet werden – es kann auf die erste Eingabe warten.
        let feeder = session.feeder
        do {
            try startEngine { buffer in feeder.append(buffer) }
        } catch {
            analyzerFinish = nil
            analyzerCancel = nil
            session.cancel()
            teardown()
            throw error
        }
        #if DEBUG
        print("[OSKAR.Sprache] SpeechAnalyzer aktiv"); fflush(stdout)
        #endif
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            armSilenceTimer(8)
            session.start()
        }
    }

    private func startEngine(_ sink: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        #if os(macOS)
        // Bei Bluetooth-Kopfhörern über das Mac-Mikrofon zuhören – sonst rutschen sie in den dumpfen Headset-Modus.
        // Nach dem Umstellen kennt nur inputFormat das aktuelle Gerät, outputFormat zeigt evtl. noch das vorige.
        MicChoice.apply(to: input.audioUnit)
        let format = input.inputFormat(forBus: 0)
        #else
        let format = input.outputFormat(forBus: 0)
        #endif
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink(buffer)
            let db = Self.decibels(buffer)
            Task { @MainActor in self.feedLevel(db) }
        }
        engine.prepare()
        try engine.start()
        SwarmSignal.shared.mode = .listening
    }

    func stop() { complete(nil) }

    func cancel() {
        silenceTimer?.cancel()
        task?.cancel()
        analyzerCancel?()
        analyzerCancel = nil
        analyzerFinish = nil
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
        let finish = analyzerFinish
        analyzerFinish = nil
        analyzerCancel = nil
        teardown()
        if let error { cont.resume(throwing: error); return }
        guard let finish else { cont.resume(returning: transcript); return }
        // Analyzer: Mikrofon ist schon aus, jetzt noch das endgültige Ergebnis abholen (max. ~2 s).
        let soFar = transcript
        Task { @MainActor in
            let final = await finish()
            cont.resume(returning: final.isEmpty ? soFar : final)
        }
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

    nonisolated private static func decibels(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return -100 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        return 20 * log10(sqrt(sum / Float(n)) + 1e-7)
    }

    /// Pegel relativ zu Grundrauschen und jüngsten Spitzen → 0…1 für den Schwarm.
    private func feedLevel(_ db: Float) {
        // Grundrauschen folgt nach unten sofort, nach oben nur langsam; Spitzen klingen langsam ab
        noiseFloor = db < noiseFloor ? db : noiseFloor + (db - noiseFloor) * 0.003
        peak = max(db, peak - 0.08)
        let range = max(14, peak - noiseFloor)
        let level = max(0, min(1, (db - noiseFloor - 4) / range))
        SwarmSignal.shared.level = max(SwarmSignal.shared.level, level)
        #if DEBUG
        levelLog += 1
        if levelLog % 25 == 0 { print("[OSKAR.Pegel] dB \(Int(db)) Rauschen \(Int(noiseFloor)) Spitze \(Int(peak)) → \(String(format: "%.2f", level))"); fflush(stdout) }
        #endif
    }
}
