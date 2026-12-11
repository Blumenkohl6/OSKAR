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
    /// Verändert Tonhöhe/Tempo je nach Emotion des Satzes.
    private let pitch = AVAudioUnitTimePitch()
    /// Apple-Stimme: Startposition jedes Abschnitts im Gesamttext (für Schwarm-Emotionen) und letzter Abschnitt.
    private var utteranceOffsets: [ObjectIdentifier: Int] = [:]
    private var lastUtterance: ObjectIdentifier?
    private var engineFormat: AVAudioFormat?
    private var thorstenToken = UUID()
    private var thorstenActive = false

    override init() {
        super.init()
        synth.delegate = self
        engine.attach(player)
        engine.attach(pitch)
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
        current = EmotionText(MarkdownText.speakable(raw)) // keine Rauten/Sternchen/Trennlinien vorlesen
        let text = current.plain
        guard !text.isEmpty else { return }
        #if os(macOS)
        // Musik leiser, solange OSKAR spricht (iOS macht das über duckOthers selbst)
        MusicDucker.shared.duck()
        defer { MusicDucker.shared.release() }
        #endif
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
        // Ein Abschnitt pro Emotion – jeder mit eigener Stimmlage.
        let voice = Self.bestVoice(for: lang)
        let chunks = Self.emotionChunks(current)
        utteranceOffsets = [:]
        var utterances: [AVSpeechUtterance] = []
        for c in chunks {
            let spoken = lang.hasPrefix("de") ? Anglicisms.apply(c.text) : c.text   // englische Begriffe englisch aussprechen
            let u = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(spoken, german: lang.hasPrefix("de")))
            u.voice = voice
            let v = (c.emotion ?? .neutral).voice
            // Dezente Stimmlage je Emotion, Tempo vom eingestellten Grundtempo aus – ohne Pause zwischen den Abschnitten.
            u.pitchMultiplier = Float(pow(2, Double(v.pitchCents) / 1200))
            u.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Self.appleRate(v.rate))
            u.postUtteranceDelay = 0
            utteranceOffsets[ObjectIdentifier(u)] = c.offset
            utterances.append(u)
        }
        lastUtterance = utterances.last.map(ObjectIdentifier.init)
        SwarmSignal.shared.mode = .speaking
        await withCheckedContinuation { cont in
            continuation = cont
            for u in utterances { synth.speak(u) }
        }
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        if thorstenActive {
            thorstenToken = UUID()
            player.stop()
        }
        queuedBuffers = []
        pulseTask?.cancel()
        finish()
    }

    // MARK: Thorsten

    /// Tempo der Apple-Stimme: Grundtempo aus den Einstellungen, Emotion nur leicht darauf.
    static func appleRate(_ emotionRate: Float) -> Float {
        let base = Float(Prefs.speechRate)
        // Apple-Rate wirkt nicht linear – Abweichungen etwas dämpfen
        return 1 + (base * (1 + (emotionRate - 1) * 0.6) - 1) * 0.55
    }

    /// Tempo für Thorsten: Grundtempo × leichte Emotions-Variation (direkt im Modell – klingt natürlich,
    /// im Gegensatz zu nachträglichem Zeitstrecken).
    static func thorstenSpeed(_ e: Emotion?) -> Float {
        // Stimmung nur als leichte Tempo-Abweichung direkt im Modell – keine Nachbearbeitung, die das Audio verfärbt.
        1.03 * Float(Prefs.speechRate) * (e ?? .neutral).thorstenStyle.speed
    }

    /// Lückenlos: Abschnitte werden im Voraus erzeugt und direkt hintereinander in den Player gelegt,
    /// statt jeden erst nach dem Ende des vorigen zu starten.
    private func speakThorsten(_ text: String) async {
        let token = UUID()
        thorstenToken = token
        thorstenActive = true
        SwarmSignal.shared.mode = .speaking
        let parts = Self.speechChunks(current)
        func render(_ i: Int) -> Task<AVAudioPCMBuffer?, Never> {
            let p = parts[i]
            let spoken = Anglicisms.apply(p.text)   // englische Begriffe englisch aussprechen
            let style = (p.emotion ?? .neutral).thorstenStyle.style
            return Task { await ThorstenVoice.shared.synthesize(spoken, speed: Self.thorstenSpeed(p.emotion), style: style) }
        }
        var pending: Task<AVAudioPCMBuffer?, Never>? = parts.isEmpty ? nil : render(0)
        var index = 0
        var scheduled = 0
        var played = 0
        var spokeAnything = false
        var waiter: CheckedContinuation<Void, Never>?
        var finishedSynth = false

        while let task = pending, thorstenToken == token {
            let t0 = Date()
            let buf = await task.value
            guard thorstenToken == token else { break }
            let next = index + 1
            pending = next < parts.count ? render(next) : nil   // nächsten schon berechnen, während dieser läuft
            #if DEBUG
            SpotifyService.log("Thorsten Teil \(index + 1)/\(parts.count): \(buf.map { String(format: "%.1f s", Double($0.frameLength) / $0.format.sampleRate) } ?? "nichts"), gewartet \(String(format: "%.2f", Date().timeIntervalSince(t0))) s, Puffer in Warteschlange: \(scheduled - played)")
            #endif
            if let buf {
                let part = parts[index]
                // Player gerade leer → Abschnitt beginnt sofort, sonst wartet er hinter dem laufenden
                if scheduled == played { begin(part, buf) } else { queuedBuffers.append((part, buf)) }
                scheduled += 1
                spokeAnything = true
                schedule(buf) { [weak self] in
                    guard let self, self.thorstenToken == token else { return }
                    played += 1
                    // Der nächste Abschnitt klingt jetzt → Stimmlage/Schwarm umstellen
                    if !self.queuedBuffers.isEmpty {
                        let q = self.queuedBuffers.removeFirst()
                        self.begin(q.part, q.buf)
                    }
                    if played == scheduled, finishedSynth { waiter?.resume(); waiter = nil }
                }
            }
            index = next
        }
        finishedSynth = true
        // Auf das Ende der Wiedergabe warten
        if thorstenToken == token, played < scheduled {
            await withCheckedContinuation { c in waiter = c }
        }
        guard thorstenToken == token else { return } // gestoppt – stop() hat aufgeräumt
        if !spokeAnything {
            // Modell fehlt oder lieferte nichts → Apple-Stimme als Rückfall
            thorstenActive = false
            let u = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(Anglicisms.apply(text)))
            u.voice = Self.appleVoice(for: "de-DE")
            u.rate = AVSpeechUtteranceDefaultSpeechRate * Self.appleRate(1)
            await withCheckedContinuation { cont in
                continuation = cont
                synth.speak(u)
            }
            return
        }
        finish()
    }

    /// Puffer, die nach dem gerade laufenden noch im Player liegen (für Stimmlage/Schwarm beim Übergang).
    private var queuedBuffers: [(part: (offset: Int, emotion: Emotion?, text: String), buf: AVAudioPCMBuffer)] = []
    private var pulseTask: Task<Void, Never>?

    /// Ein Abschnitt fängt an zu klingen: Emotion an den Schwarm, Stimmlage einstellen, im Takt pulsieren.
    private func begin(_ part: (offset: Int, emotion: Emotion?, text: String), _ buf: AVAudioPCMBuffer) {
        reached(part.offset)
        applyVoice(part.emotion)
        // Stimmungswechsel mitten im Abschnitt: Schwarm zeitlich passend nachziehen (Position im Text ≈ Position im Audio).
        let length = max(1, (part.text as NSString).length)
        let seconds = Double(buf.frameLength) / buf.format.sampleRate
        for m in current.marks where m.offset > part.offset && m.offset < part.offset + length {
            let delay = seconds * Double(m.offset - part.offset) / Double(length)
            let emotion = m.emotion
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.thorstenActive else { return }
                SwarmSignal.shared.feel(emotion, hold: 600)
            }
        }
        pulseTask?.cancel()
        let env = ThorstenVoice.envelope(buf)
        pulseTask = Task { @MainActor in
            for v in env {
                if Task.isCancelled { break }
                if v > 0.2 { SwarmSignal.shared.pulse(0.3 + 0.6 * v) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func schedule(_ buf: AVAudioPCMBuffer, done: @escaping @MainActor () -> Void) {
        if engineFormat != buf.format {
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(pitch)
            engine.connect(player, to: pitch, format: buf.format)
            engine.connect(pitch, to: engine.mainMixerNode, format: buf.format)
            engineFormat = buf.format
        }
        if !engine.isRunning {
            do { try engine.start() } catch { SpotifyService.log("Thorsten-Audio: \(error.localizedDescription)"); done(); return }
        }
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in done() }
        }
        if !player.isPlaying { player.play() }
    }

    /// Thorsten klingt unbearbeitet am natürlichsten – Tonhöhen-Verschiebung erzeugt hörbare Artefakte.
    /// Die Stimmung steckt im Tempo, mit dem der Abschnitt erzeugt wurde.
    private func applyVoice(_ e: Emotion?) {
        pitch.pitch = 0
        pitch.rate = 1
        pitch.bypass = true
    }

    /// Sprechabschnitte: der erste kurz (OSKAR fängt sofort an), danach längere zusammenhängende Stücke
    /// gleicher Emotion – weniger Übergänge, natürlichere Satzmelodie.
    static func speechChunks(_ t: EmotionText) -> [(offset: Int, emotion: Emotion?, text: String)] {
        var out: [(offset: Int, emotion: Emotion?, text: String)] = []
        // Erst an Stimmungswechseln trennen, dann in Sätze – so behält auch „Super!“ seine eigene Stimmung.
        let pieces = emotionChunks(t).flatMap { c in sentences(c.text).map { (offset: c.offset + $0.offset, emotion: c.emotion, text: $0.text) } }
        for s in pieces {
            let e = s.emotion
            let limit = out.count <= 1 ? 140 : 320
            // Ohne Sprechstile entscheidet die Stimmung nicht über Abschnittsgrenzen – weniger Brüche in der Satzmelodie.
            let sameVoice = !ThorstenVoice.hasStyles || out.last?.emotion == e
            if out.count >= 1, let last = out.last, sameVoice, last.text.count + s.text.count < limit,
               out.count > 1 || last.text.count < 40 {
                out[out.count - 1].text += " " + s.text
            } else {
                out.append((s.offset, e, s.text))
            }
        }
        return out
    }

    /// Text in Abschnitte gleicher Emotion zerlegen (Positionen in UTF-16, wie die Markierungen).
    static func emotionChunks(_ t: EmotionText) -> [(offset: Int, emotion: Emotion?, text: String)] {
        let ns = t.plain as NSString
        var bounds = [0] + t.marks.map(\.offset).filter { $0 > 0 && $0 < ns.length } + [ns.length]
        bounds = Array(Set(bounds)).sorted()
        var out: [(offset: Int, emotion: Emotion?, text: String)] = []
        for i in 0..<(bounds.count - 1) {
            let piece = ns.substring(with: NSRange(location: bounds[i], length: bounds[i + 1] - bounds[i]))
            guard !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append((bounds[i], t.emotion(at: bounds[i]), piece))
        }
        return out.isEmpty ? [(0, t.emotion(at: 0), t.plain)] : out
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
        lastUtterance = nil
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
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            SwarmSignal.shared.pulse(amount)
            self.reached((self.utteranceOffsets[id] ?? 0) + offset)
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            // Bei mehreren Abschnitten erst nach dem letzten fertig melden.
            if self.lastUtterance == nil || self.lastUtterance == id { self.finish() }
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }
}
