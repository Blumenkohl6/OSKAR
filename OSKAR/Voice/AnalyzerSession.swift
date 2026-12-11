import AVFoundation
import Speech

/// Neue Apple-Spracherkennung (SpeechAnalyzer + SpeechTranscriber, ab macOS/iOS 26) – komplett lokal,
/// genauer und schneller als SFSpeechRecognizer. Eine Sitzung pro Zuhören.
@available(macOS 26.0, iOS 26.0, *)
@MainActor
final class AnalyzerSession {
    /// Bekommt die Puffer aus dem Mikrofon-Tap (Audio-Thread), wandelt sie ins Analyzer-Format und reicht sie weiter.
    final class Feeder: @unchecked Sendable {
        private let input: AsyncStream<AnalyzerInput>.Continuation
        private let target: AVAudioFormat
        private var converter: AVAudioConverter?

        init(input: AsyncStream<AnalyzerInput>.Continuation, target: AVAudioFormat) {
            self.input = input
            self.target = target
        }

        private var count = 0

        func append(_ buffer: AVAudioPCMBuffer) {
            #if DEBUG
            count += 1
            if count == 1 { print("[OSKAR.Sprache] erster Puffer: \(buffer.format) → \(target)"); fflush(stdout) }
            #endif
            if buffer.format == target { input.yield(AnalyzerInput(buffer: buffer)); return }
            if converter == nil || converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: target)
            }
            guard let converter else { return }
            let ratio = target.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        }

        func finish() { input.finish() }
    }

    let feeder: Feeder
    var onText: ((String) -> Void)?
    var onError: ((Error) -> Void)?

    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private let stream: AsyncStream<AnalyzerInput>
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""
    private var text: String { (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }

    private static var downloading = false

    /// Liefert eine Sitzung, wenn Gerät und Sprache unterstützt werden und das Sprachmodell installiert ist.
    /// Fehlt das Modell, startet der Download im Hintergrund und es gibt `nil` (dieses Mal greift der alte Erkenner).
    static func make(language: String) async -> AnalyzerSession? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language))
        else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            break
        case .supported, .downloading:
            download(for: transcriber)
            return nil
        default:
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        return AnalyzerSession(transcriber: transcriber, format: format)
    }

    private static func download(for transcriber: SpeechTranscriber) {
        guard !downloading else { return }
        downloading = true
        Task {
            defer { downloading = false }
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
            } catch {
                #if DEBUG
                print("[OSKAR.Sprache] Sprachmodell-Download fehlgeschlagen: \(error)")
                #endif
            }
        }
    }

    private init(transcriber: SpeechTranscriber, format: AVAudioFormat) {
        self.transcriber = transcriber
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.stream = stream
        self.feeder = Feeder(input: input, target: format)
    }

    /// Startet Ergebnis-Empfang und Analyse im Hintergrund; Fehler kommen über `onError`.
    func start() {
        resultsTask = Task { @MainActor [weak self, transcriber] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let piece = String(result.text.characters)
                    if result.isFinal {
                        self.finalized += piece
                        self.volatile = ""
                    } else {
                        self.volatile = piece
                    }
                    self.onText?(self.text)
                }
            } catch {
                if !Task.isCancelled { self?.onError?(error) }
            }
        }
        let analyzer = analyzer, stream = stream
        Task { @MainActor [weak self] in
            do { try await analyzer.start(inputSequence: stream) } catch { self?.onError?(error) }
        }
    }

    /// Beendet die Eingabe, wartet (höchstens 2 s) auf das endgültige Ergebnis und liefert den Text.
    func finish() async -> String {
        feeder.finish()
        let analyzer = analyzer
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { await analyzer.cancelAndFinishNow() }
        }
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        watchdog.cancel()
        await resultsTask?.value
        onText = nil
        onError = nil
        return text
    }

    func cancel() {
        feeder.finish()
        onText = nil
        onError = nil
        resultsTask?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}
