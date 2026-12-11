#if os(macOS)
import AVFoundation
import Observation

extension Prefs {
    /// Die letzten 60 Sekunden Ton im Arbeitsspeicher behalten (nie gespeichert), um nachzufragen.
    static var rewindAudio: Bool {
        get { UserDefaults.standard.bool(forKey: "rewindAudio") }
        set { UserDefaults.standard.set(newValue, forKey: "rewindAudio") }
    }
}

/// „Was hat sie gerade gesagt?“ – hält die letzten 60 Sekunden vom Mikrofon nur im Arbeitsspeicher (Ringpuffer,
/// ältester Ton wird laufend überschrieben, nichts landet auf der Platte). Erst auf Nachfrage wird er auf dem Gerät
/// in Text umgewandelt. Solange das läuft, zeigt macOS den orangen Mikrofon-Punkt.
@MainActor
@Observable
final class AudioRewind {
    static let shared = AudioRewind()
    static let seconds = 60
    private static let rate = 16_000.0

    private(set) var running = false
    private(set) var problem = ""

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let ring = Ring(capacity: Int(rate) * seconds)

    private init() {}

    func start() {
        guard Prefs.rewindAudio, !running else { return }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { problem = "Kein Zugriff aufs Mikrofon."; return }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            MicChoice.apply(to: input.audioUnit) // Bluetooth-Kopfhörer nicht in den Headset-Modus zwingen
            let format = input.inputFormat(forBus: 0)
            guard format.sampleRate > 0,
                  let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: format, to: target) else { problem = "Mikrofon nicht verfügbar."; return }
            let ring = self.ring
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                let cap = AVAudioFrameCount(Double(buffer.frameLength) * Self.rate / format.sampleRate) + 16
                guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
                var fed = false
                converter.convert(to: out, error: nil) { _, status in
                    if fed { status.pointee = .noDataNow; return nil }
                    fed = true; status.pointee = .haveData; return buffer
                }
                if let p = out.floatChannelData?[0] { ring.write(UnsafeBufferPointer(start: p, count: Int(out.frameLength))) }
            }
            do {
                try engine.start()
                self.engine = engine
                running = true
                problem = ""
                SpotifyService.log("Rewind-Ton: an (nur Arbeitsspeicher, \(Self.seconds) s)")
            } catch {
                input.removeTap(onBus: 0)
                problem = "Mikrofon ließ sich nicht starten."
            }
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        running = false
        ring.clear()
    }

    /// Wandelt die letzten `seconds` Sekunden in Text um (auf dem Gerät).
    func transcribe(last seconds: Int = 60) async -> String {
        guard running else { return "Der Ton-Rückblick ist aus (Einstellungen → Rewind)." }
        let samples = ring.last(Int(Self.rate) * min(Self.seconds, max(5, seconds)))
        guard samples.count > Int(Self.rate) else { return "Noch nichts aufgenommen." }
        guard #available(macOS 26.0, *) else { return "Das Umwandeln in Text braucht macOS 26." }
        guard let session = await AnalyzerSession.make(language: Prefs.language) else {
            return "Die Spracherkennung ist noch nicht bereit (Sprachmodell wird evtl. gerade geladen)."
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false) else { return "" }
        session.start()
        // In 1-Sekunden-Stücken einspeisen
        let chunk = Int(Self.rate)
        var i = 0
        while i < samples.count {
            let n = min(chunk, samples.count - i)
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
            b.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { src in b.floatChannelData![0].update(from: src.baseAddress! + i, count: n) }
            session.feeder.append(b)
            i += n
        }
        let text = await session.finish()
        return text.isEmpty ? "In den letzten \(samples.count / chunk) Sekunden wurde nichts Verständliches gesagt." : text
    }

    /// Ringpuffer, vom Audio-Thread beschrieben.
    final class Ring: @unchecked Sendable {
        private var data: [Float]
        private var pos = 0
        private var filled = 0
        private let lock = NSLock()

        init(capacity: Int) { data = [Float](repeating: 0, count: capacity) }

        func write(_ p: UnsafeBufferPointer<Float>) {
            lock.lock(); defer { lock.unlock() }
            for v in p {
                data[pos] = v
                pos = (pos + 1) % data.count
            }
            filled = min(data.count, filled + p.count)
        }

        func last(_ n: Int) -> [Float] {
            lock.lock(); defer { lock.unlock() }
            let n = min(n, filled)
            var out = [Float](repeating: 0, count: n)
            let start = (pos - n + data.count) % data.count
            for k in 0..<n { out[k] = data[(start + k) % data.count] }
            return out
        }

        func clear() {
            lock.lock(); defer { lock.unlock() }
            for k in data.indices { data[k] = 0 }
            pos = 0; filled = 0
        }
    }
}
#endif
