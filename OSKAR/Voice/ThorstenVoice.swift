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

    /// Modell im Hintergrund vorladen (dauert knapp eine Sekunde).
    func prewarm() { queue.async { _ = self.load() } }

    private func load() -> SherpaOnnxOfflineTtsWrapper? {
        if let tts { return tts }
        guard !failed, let dir = Self.modelURL else { return nil }
        let t: SherpaOnnxOfflineTtsWrapper? = autoreleasepool {
            let vits = sherpaOnnxOfflineTtsVitsModelConfig(
                model: dir.appendingPathComponent("de_DE-thorsten-high.onnx").path,
                lexicon: "",
                tokens: dir.appendingPathComponent("tokens.txt").path,
                dataDir: dir.appendingPathComponent("espeak-ng-data").path,
                noiseScale: 0.6, noiseScaleW: 0.8, lengthScale: 1.0)
            let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
            var cfg = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: threads, debug: 0))
            let w = SherpaOnnxOfflineTtsWrapper(config: &cfg)
            return w.tts == nil ? nil : w
        }
        if t == nil { failed = true }
        tts = t
        return t
    }

    /// Erzeugt einen Satz als Audio-Puffer (im Hintergrund).
    func synthesize(_ text: String, speed: Float = 1.05) async -> AVAudioPCMBuffer? {
        await withCheckedContinuation { cont in
            queue.async {
                guard let tts = self.load() else { cont.resume(returning: nil); return }
                let audio = autoreleasepool { tts.generate(text: Self.normalize(text), sid: 0, speed: speed) }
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
    static func normalize(_ s: String) -> String {
        var t = s
        let rules: [(String, String)] = [
            (#"\b(\d{1,2}):00\s*Uhr\b"#, "$1 Uhr"),
            (#"\b(\d{1,2}):00\b"#, "$1 Uhr"),
            (#"\b(\d{1,2}):(\d{2})\s*Uhr\b"#, "$1 Uhr $2"),
            (#"\b(\d{1,2}):(\d{2})\b"#, "$1 Uhr $2"),
            (#"\s*°\s*C\b"#, " Grad"),
            (#"\s*°"#, " Grad"),
            (#"\s*%"#, " Prozent"),
            (#"\bkm/h\b"#, "Kilometer pro Stunde"),
            (#"\bz\.\s?B\."#, "zum Beispiel"),
            (#"\bca\."#, "circa"),
            (#"\bbzw\."#, "beziehungsweise"),
            (#"\busw\."#, "und so weiter"),
            (#"\bggf\."#, "gegebenenfalls"),
            (#"(\d)\s*–\s*(\d)"#, "$1 bis $2"),
            (#"[–—]"#, ","),
            (#"[*_#`]"#, ""),
        ]
        for (p, r) in rules { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return t
    }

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
