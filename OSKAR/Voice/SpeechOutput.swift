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

    // Thorsten (Piper) – eigene Wiedergabe über AVAudioEngine
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var engineFormat: AVAudioFormat?
    private var thorstenToken = UUID()
    private var thorstenActive = false

    override init() {
        super.init()
        synth.delegate = self
        engine.attach(player)
        if Self.useThorsten(for: "de-DE") { ThorstenVoice.shared.prewarm() }
    }

    var isSpeaking: Bool { synth.isSpeaking || thorstenActive }

    /// Kennung der Thorsten-Stimme in den Einstellungen.
    static let thorstenID = "thorsten"

    /// Thorsten spricht Deutsch, wenn verfügbar und automatisch oder ausdrücklich gewählt.
    static func useThorsten(for language: String) -> Bool {
        language.hasPrefix("de") && ThorstenVoice.isAvailable
            && (Prefs.voiceID.isEmpty || Prefs.voiceID == thorstenID)
    }

    /// Spricht den Text und kehrt zurück, wenn er fertig gesprochen ist.
    /// Emotions-Tags wie „[freude]“ werden nicht vorgelesen, sondern steuern den Schwarm,
    /// sobald die Stimme die markierte Stelle erreicht.
    func speak(_ raw: String) async {
        stop()
        // Wurde gerade eine andere App geöffnet: kurz warten, bis der Wechsel durch ist
        await BackgroundSpeech.waitAfterSwitch()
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
        let lang = Self.detectLanguage(text)
        if Self.useThorsten(for: lang) {
            await speakThorsten(text)
            return
        }
        let utterance = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(text, german: lang.hasPrefix("de")))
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
        if thorstenActive {
            thorstenToken = UUID()
            player.stop()
        }
        finish()
    }

    // MARK: Thorsten

    /// Satzweise: Satz 1 erzeugen und abspielen, währenddessen Satz 2 berechnen usw.
    private func speakThorsten(_ text: String) async {
        let token = UUID()
        thorstenToken = token
        thorstenActive = true
        SwarmSignal.shared.mode = .speaking
        let parts = Self.sentences(text)
        var pending: Task<AVAudioPCMBuffer?, Never>? = parts.first.map { p in
            Task { await ThorstenVoice.shared.synthesize(p.text) }
        }
        var index = 0
        var spokeAnything = false
        while let task = pending, thorstenToken == token {
            let t0 = Date()
            let buf = await task.value
            #if DEBUG
            SpotifyService.log("Thorsten Satz \(index + 1)/\(parts.count): \(buf.map { String(format: "%.1f s Audio", Double($0.frameLength) / $0.format.sampleRate) } ?? "nichts"), gewartet \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
            #endif
            guard thorstenToken == token else { break }
            let next = index + 1
            pending = next < parts.count ? Task { [t = parts[next].text] in await ThorstenVoice.shared.synthesize(t) } : nil
            if let buf {
                reached(parts[index].offset)
                let playStart = Date()
                await play(buf, token: token)
                #if DEBUG
                SpotifyService.log("Thorsten gespielt: \(String(format: "%.1f", Date().timeIntervalSince(playStart))) s von \(String(format: "%.1f", Double(buf.frameLength) / buf.format.sampleRate)) s")
                #endif
                spokeAnything = true
            }
            index = next
        }
        guard thorstenToken == token else { return } // gestoppt – stop() hat aufgeräumt
        if !spokeAnything {
            // Modell fehlt oder lieferte nichts → Apple-Stimme als Rückfall
            thorstenActive = false
            let u = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(text))
            u.voice = Self.appleVoice(for: "de-DE")
            u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
            await withCheckedContinuation { cont in
                continuation = cont
                synth.speak(u)
            }
            return
        }
        finish()
    }

    private func play(_ buf: AVAudioPCMBuffer, token: UUID) async {
        if engineFormat != buf.format {
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: buf.format)
            engineFormat = buf.format
        }
        if !engine.isRunning {
            do { try engine.start() } catch { SpotifyService.log("Thorsten-Audio: \(error.localizedDescription)"); return }
        }
        // Schwarm im Rhythmus der Stimme pulsieren lassen
        let env = ThorstenVoice.envelope(buf)
        let pulses = Task { @MainActor in
            for v in env {
                if Task.isCancelled { break }
                if v > 0.2 { SwarmSignal.shared.pulse(0.3 + 0.6 * v) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        if !player.isPlaying { player.play() }
        await player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack)
        pulses.cancel()
        _ = token
    }

    /// Sätze mit ihrer Position im Text (für die Emotions-Markierungen).
    static func sentences(_ text: String) -> [(offset: Int, text: String)] {
        let tok = NLTokenizer(unit: .sentence)
        tok.string = text
        var out: [(offset: Int, text: String)] = []
        tok.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            let s = text[r].trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out.append((text.utf16.distance(from: text.utf16.startIndex, to: r.lowerBound), s)) }
            return true
        }
        // Sehr kurze Sätze („Okay.“) an den nächsten hängen – klingt flüssiger
        var merged: [(offset: Int, text: String)] = []
        for p in out {
            if let last = merged.last, last.text.count < 20 {
                merged[merged.count - 1].text = last.text + " " + p.text
            } else {
                merged.append(p)
            }
        }
        return merged.isEmpty ? [(0, text)] : merged
    }

    private func finish() {
        let wasSpeaking = continuation != nil || thorstenActive
        continuation?.resume()
        continuation = nil
        if thorstenActive {
            thorstenActive = false
            player.stop()
            engine.stop()
        }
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

    /// Roboterhafte Stimmen (Eloquence wie „Eddy“, „Grandpa“ u. ä.) und Spaßstimmen nie automatisch wählen.
    static func isRobotic(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.contains("eloquence") || v.identifier.contains("speech.synthesis")
            || v.voiceTraits.contains(.isNoveltyVoice)
    }

    static func rank(_ v: AVSpeechSynthesisVoice, language: String) -> Int {
        var score = 0
        switch v.quality {
        case .premium: score += 300
        case .enhanced: score += 200
        default: score += 100
        }
        // Siri-Stimmen klingen am natürlichsten, danach die neuen Apple-Stimmen (Anna …)
        if v.identifier.contains("siri") { score += 40 }
        else if v.identifier.contains("com.apple.voice") { score += 25 }
        if v.language == language { score += 20 }
        if v.voiceTraits.contains(.isPersonalVoice) { score -= 50 }
        if isRobotic(v) { score -= 500 }
        return score
    }

    /// Alle brauchbaren Stimmen einer Sprache, beste zuerst.
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        let prefix = String(language.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) && !isRobotic($0) }
            .sorted { rank($0, language: language) > rank($1, language: language) }
    }

    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? { appleVoice(for: language) }

    static func appleVoice(for language: String) -> AVSpeechSynthesisVoice? {
        // Eigene Wahl gilt, solange sie zur Sprache passt und installiert ist.
        if !Prefs.voiceID.isEmpty, Prefs.voiceID != thorstenID, let v = AVSpeechSynthesisVoice(identifier: Prefs.voiceID),
           v.language.hasPrefix(String(language.prefix(2))) { return v }
        let prefix = String(language.prefix(2))
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(prefix) }
        return all.max { rank($0, language: language) < rank($1, language: language) }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    static func qualityLabel(_ v: AVSpeechSynthesisVoice) -> String {
        v.quality == .premium ? "Premium" : v.quality == .enhanced ? "Erweitert" : "Einfach"
    }

    /// Aktuell genutzte Stimmen für die Einstellungen.
    static func voiceSummary() -> String {
        ["de-DE", "en-US"].map { lang in
            if useThorsten(for: lang) { return "\(lang): Thorsten (natürlich, offline)" }
            guard let v = bestVoice(for: lang) else { return "\(lang): keine" }
            return "\(lang): \(v.name) (\(qualityLabel(v)))"
        }.joined(separator: "\n")
    }

    /// true, wenn für die Sprache nur einfache (komprimierte) Stimmen installiert sind.
    static func onlyBasicVoices(for language: String) -> Bool {
        !voices(for: language).contains { $0.quality != .default }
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
