import AVFoundation
#if canImport(SherpaOnnxC)
import SherpaOnnxC
#endif

/// Offline-Stimme „Thorsten“ (Piper-Modell von Thorsten Müller, Lizenz CC0) über sherpa-onnx.
/// Läuft komplett auf dem Gerät und kostenlos. Erzeugt Sprache satzweise, damit OSKAR sofort
/// losspricht, während der nächste Satz schon berechnet wird.
/// Modell und Frameworks lädt `Tools/fetch-thorsten.sh` nach `Vendor/`.
final class ThorstenVoice: @unchecked Sendable {
    static let shared = ThorstenVoice()

    private let queue = DispatchQueue(label: "oskar.thorsten", qos: .userInitiated)
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var failed = false

    static var modelURL: URL? { Bundle.main.url(forResource: "Thorsten", withExtension: nil) }
    static var isAvailable: Bool { modelURL != nil }

    /// Emotionale Variante: gleiche Stimme mit acht Sprechstilen. Wird bevorzugt, wenn vorhanden –
    /// die Stimmung kommt dann aus dem Modell selbst statt aus nachträglicher Tonhöhen-Verschiebung.
    static let emotionalFile = "de_DE-thorsten_emotional-medium.onnx"
    static var hasStyles: Bool {
        modelURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(emotionalFile).path) } ?? false
    }

    /// Sprechstile des emotionalen Modells (Sprecher-IDs aus der Modellbeschreibung).
    enum Style: Int32 { case amused = 0, angry, disgusted, drunk, neutral, sleepy, surprised, whisper }

    /// Thorsten auf Kokoro (StyleTTS2-Architektur): deutlich natürlicher und flüssiger als Piper.
    /// Liegt als lokal konvertiertes ONNX-Modell in Thorsten/kokoro/ – fehlt es, spricht weiter Piper.
    static var kokoroDir: URL? {
        guard let dir = modelURL?.appendingPathComponent("kokoro"),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("model.onnx").path) else { return nil }
        return dir
    }
    /// Welche Engine tatsächlich geladen wurde (für Anzeige/Diagnose).
    private(set) var engineName = "–"

    /// Modell im Hintergrund vorladen (dauert knapp eine Sekunde).
    func prewarm() { queue.async { _ = self.load() } }

    private func load() -> SherpaOnnxOfflineTtsWrapper? {
        if let tts { return tts }
        guard !failed, let dir = Self.modelURL else { return nil }
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        if let k = Self.kokoroDir {
            let kt: SherpaOnnxOfflineTtsWrapper? = autoreleasepool {
                let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                    model: k.appendingPathComponent("model.onnx").path,
                    voices: k.appendingPathComponent("voices.bin").path,
                    tokens: k.appendingPathComponent("tokens.txt").path,
                    dataDir: dir.appendingPathComponent("espeak-ng-data").path,
                    lengthScale: 1.0, lang: "de")
                let debug = UserDefaults.standard.bool(forKey: "ttsDebug") ? 1 : 0
                var cfg = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: threads, debug: debug))
                let w = SherpaOnnxOfflineTtsWrapper(config: &cfg)
                return w.tts == nil ? nil : w
            }
            if let kt { tts = kt; engineName = "Kokoro"; return kt }
            Task { @MainActor in SpotifyService.log("Kokoro-Stimme ließ sich nicht laden – nutze Piper.") }
        }
        let t: SherpaOnnxOfflineTtsWrapper? = autoreleasepool {
            let vits = sherpaOnnxOfflineTtsVitsModelConfig(
                model: dir.appendingPathComponent(Self.hasStyles ? Self.emotionalFile : "de_DE-thorsten-high.onnx").path,
                lexicon: "",
                tokens: dir.appendingPathComponent("tokens.txt").path,
                dataDir: dir.appendingPathComponent("espeak-ng-data").path,
                // Werte des Modells (0.667/0.8) mit etwas mehr Variation in der Dauer – lebendiger, ohne zu leiern.
                noiseScale: 0.667, noiseScaleW: 0.85, lengthScale: 1.0)
            var cfg = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: threads, debug: 0))
            let w = SherpaOnnxOfflineTtsWrapper(config: &cfg)
            return w.tts == nil ? nil : w
        }
        if t == nil { failed = true } else { engineName = "Piper" }
        tts = t
        return t
    }

    /// Erzeugt einen Satz als Audio-Puffer (im Hintergrund).
    func synthesize(_ text: String, speed: Float = 1.05, style: Style = .neutral) async -> AVAudioPCMBuffer? {
        let sid = Self.hasStyles && Self.kokoroDir == nil ? Int(style.rawValue) : 0
        return await withCheckedContinuation { cont in
            queue.async {
                guard let tts = self.load() else { cont.resume(returning: nil); return }
                let audio = autoreleasepool { tts.generate(text: Self.normalize(text), sid: sid, speed: speed) }
                let samples = audio.samples
                guard !samples.isEmpty, audio.sampleRate > 0,
                      let format = AVAudioFormat(standardFormatWithSampleRate: Double(audio.sampleRate), channels: 1),
                      let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
                else { cont.resume(returning: nil); return }
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { src in
                    buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
                }
                cont.resume(returning: buf)
            }
        }
    }

    /// Schreibweisen, die eSpeak sonst holprig vorliest.
    static func normalize(_ s: String) -> String { Pronunciation.prepare(s) }

    /// Lautstärkeverlauf in 50-ms-Fenstern (0…1), damit der Schwarm im Takt der Stimme pulsiert.
    static func envelope(_ buf: AVAudioPCMBuffer, window: Double = 0.05) -> [Float] {
        guard let p = buf.floatChannelData?[0] else { return [] }
        let n = Int(buf.frameLength)
        let w = max(1, Int(buf.format.sampleRate * window))
        var out: [Float] = []
        var i = 0
        while i < n {
            let end = min(n, i + w)
            var sum: Float = 0
            for k in i..<end { sum += p[k] * p[k] }
            out.append(sqrt(sum / Float(end - i)))
            i = end
        }
        let peak = out.max() ?? 0
        return peak > 0 ? out.map { $0 / peak } : out
    }
}
