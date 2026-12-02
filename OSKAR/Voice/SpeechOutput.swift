import AVFoundation
import NaturalLanguage

/// Sprachausgabe mit den besten installierten Apple-Stimmen (Premium > Erweitert > Standard).
/// Premium-Stimmen müssen einmalig geladen werden:
/// iOS: Einstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen
/// macOS: Systemeinstellungen → Bedienungshilfen → Gesprochene Inhalte → Systemstimme → Stimmen verwalten
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = SpeechOutput()
    private let synth = AVSpeechSynthesizer()
    private var continuation: CheckedContinuation<Void, Never>?
    /// Emotions-Markierungen des gerade gesprochenen Texts.
    private var current = EmotionText("")

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { synth.isSpeaking }

    /// Spricht den Text und kehrt zurück, wenn er fertig gesprochen ist.
    /// Emotions-Tags wie „[freude]“ werden nicht vorgelesen, sondern steuern den Schwarm,
    /// sobald die Stimme die markierte Stelle erreicht.
    func speak(_ raw: String) async {
        stop()
        current = EmotionText(raw)
        let text = current.plain
        guard !text.isEmpty else { return }
        if let first = current.emotion(at: 0) { SwarmSignal.shared.feel(first, hold: 600) }
        #if os(iOS)
        // duckOthers: Musik wird beim Sprechen nur leiser, nicht pausiert. Kein .spokenAudio – das
        // lässt manche Apps pausieren statt leiser werden.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let utterance = AVSpeechUtterance(string: text)
        let lang = Self.detectLanguage(text)
        utterance.voice = Self.bestVoice(for: lang)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.pitchMultiplier = 0.95
        utterance.postUtteranceDelay = 0.1
        SwarmSignal.shared.mode = .speaking
        await withCheckedContinuation { cont in
            continuation = cont
            synth.speak(utterance)
        }
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        finish()
    }

    private func finish() {
        let wasSpeaking = continuation != nil
        continuation?.resume()
        continuation = nil
        #if os(iOS)
        // Audio freigeben, damit andere Apps (Spotify) wieder in voller Lautstärke spielen dürfen.
        if wasSpeaking { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        if SwarmSignal.shared.mode == .speaking { SwarmSignal.shared.mode = .idle }
        // Gefühl nach dem Sprechen noch kurz nachklingen lassen
        if wasSpeaking { SwarmSignal.shared.linger(7) }
    }

    private func reached(_ offset: Int) {
        if let e = current.emotion(at: offset), e != SwarmSignal.shared.currentEmotion {
            SwarmSignal.shared.feel(e, hold: 600)
        }
    }

    static func detectLanguage(_ text: String) -> String {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.german, .english]
        r.processString(text)
        return r.dominantLanguage == .english ? "en-US" : "de-DE"
    }

    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let prefix = String(language.prefix(2))
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) && !$0.voiceTraits.contains(.isNoveltyVoice) }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            var score = 0
            switch v.quality {
            case .premium: score += 300
            case .enhanced: score += 200
            default: score += 100
            }
            if v.language == language { score += 20 }
            if v.voiceTraits.contains(.isPersonalVoice) { score -= 50 }
            return score
        }
        return voices.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: language)
    }

    /// Liste der verfügbaren Stimmen für die Einstellungen.
    static func voiceSummary() -> String {
        ["de-DE", "en-US"].map { lang in
            guard let v = bestVoice(for: lang) else { return "\(lang): keine" }
            let q = v.quality == .premium ? "Premium" : v.quality == .enhanced ? "Erweitert" : "Standard"
            return "\(lang): \(v.name) (\(q))"
        }.joined(separator: "\n")
    }

    // MARK: Delegate – Wort-Impulse lassen den Schwarm "sprechen"

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let amount = Float.random(in: 0.45...0.9) * min(1, Float(range.length) / 6 + 0.4)
        let offset = range.location
        Task { @MainActor in
            SwarmSignal.shared.pulse(amount)
            self.reached(offset)
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }
}
