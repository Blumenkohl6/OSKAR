import Foundation
import Observation

struct ChatLine: Identifiable, Equatable {
    enum Role { case user, oskar, system }
    let id = UUID()
    let role: Role
    let text: String
}

/// Zentrale App-Logik: verbindet Agent, Stimme, Schwarm und SafeWake.
@MainActor
@Observable
final class AppModel {
    var lines: [ChatLine] = []
    var status = ""
    var partial = ""
    var isBusy = false
    var voiceMode = false
    var lastBriefing: Briefing?
    /// Welches Modell zuletzt geantwortet hat ("lokal", "KIT KI-Toolbox", "Claude").
    var backendLabel = ""

    private let agent = Assistant()
    private var voiceTask: Task<Void, Never>?

    init() {
        agent.onStatus = { [weak self] s in self?.status = s }
        SafeWakeRunner.onBriefing = { [weak self] b, result in
            guard let self else { return }
            self.lastBriefing = b
            if !self.lines.contains(where: { $0.text == b.briefing }) {
                self.lines.append(.init(role: .oskar, text: b.briefing))
            }
            self.lines.append(.init(role: .system, text: "\(result) – \(b.song_reason)"))
        }
        NotificationCenter.default.addObserver(forName: .startSafeWake, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.runSafeWake() }
        }
    }

    /// True, wenn gerade kein einziges Modell nutzbar ist.
    var needsSetup: Bool { (try? Assistant.plan()) == nil }

    /// Nach dem Start prüfen, ob die App von einem Wecker/Kurzbefehl geöffnet wurde.
    func onLaunch() {
        agent.prewarm()
        #if DEBUG
        // Diagnose: App mit Startargument „-oskarTestSpotify <Song>“ starten → spielt den Song und protokolliert.
        if let q = UserDefaults.standard.string(forKey: "oskarTestSpotify") {
            Task { SpotifyService.log("Ergebnis: \(await SpotifyService.play(query: q))") }
        }
        if let say = UserDefaults.standard.string(forKey: "oskarTestSpeak") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let t0 = Date()
                SpotifyService.log("Sprechtest startet")
                await SpeechOutput.shared.speak(say)
                SpotifyService.log("Sprechtest fertig nach \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            }
        }
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestSend") {
            Task {
                for c in cmds.split(separator: "|") {
                    let r = await send(String(c), speak: false)
                    SpotifyService.log("Befehl „\(c)“ → \(r?.isEmpty == true ? "still erledigt" : r ?? "Fehler")")
                    try? await Task.sleep(for: .seconds(4))
                    SpotifyService.log("Läuft: \(String(describing: await SpotifyService.isAnythingPlaying()))")
                }
            }
        }
        if let actions = UserDefaults.standard.string(forKey: "oskarTestControl") {
            Task {
                for a in actions.split(separator: ",") {
                    SpotifyService.log("Steuerung \(a): \(await SpotifyService.control(String(a), volume: 60))")
                    try? await Task.sleep(for: .seconds(3))
                    SpotifyService.log("Läuft: \(String(describing: await SpotifyService.isAnythingPlaying()))")
                }
            }
        }
        #endif
        if SafeWakeTrigger.consumePending() { runSafeWake() }
    }

    // MARK: Text & Sprache

    @discardableResult
    func send(_ text: String, speak: Bool = true) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lines.append(.init(role: .user, text: text))
        // Eindeutige Musikbefehle direkt ausführen – ohne Modell und ohne Kommentar
        if let cmd = MusicCommand.match(text) {
            isBusy = true
            status = "♪"
            defer { isBusy = false; status = "" }
            SwarmSignal.shared.mode = .idle
            if let problem = await cmd.run() {
                lines.append(.init(role: .system, text: problem))
                if speak { await SpeechOutput.shared.speak(problem) }
                return problem
            }
            return ""
        }
        isBusy = true
        status = "Denke nach …"
        SwarmSignal.shared.mode = .thinking
        defer { isBusy = false; status = "" }
        do {
            let answer = try await agent.ask(text)
            backendLabel = agent.lastBackend?.rawValue ?? ""
            // Reine Aktion erledigt → kein Kommentar, nichts vorlesen
            if answer.contains(Emotion.silentMarker) {
                let rest = answer.replacingOccurrences(of: Emotion.silentMarker, with: "")
                if EmotionText(rest).plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SwarmSignal.shared.mode = .idle
                    return ""
                }
            }
            lines.append(.init(role: .oskar, text: answer))
            if speak {
                await SpeechOutput.shared.speak(answer)
            } else {
                SwarmSignal.shared.mode = .idle
                if let e = EmotionText(answer).last { SwarmSignal.shared.feel(e, hold: 8) }
            }
            return answer
        } catch {
            lines.append(.init(role: .system, text: error.localizedDescription))
            SwarmSignal.shared.mode = .idle
            return nil
        }
    }

    func submitTyped(_ text: String) {
        Task { await send(text, speak: voiceMode) }
    }

    private(set) var isListening = false
    /// Nur während des Zuhörens Zwischenergebnisse annehmen (späte Ergebnisse ließen den Text sonst stehen).
    private var hearing = false

    /// Erkannten Satz 3 s nach der Bearbeitung ausblenden – außer es wird schon wieder etwas anderes angezeigt.
    private func fadeOutHeard(_ heard: String) {
        Task {
            try? await Task.sleep(for: .seconds(3))
            if partial == heard && !hearing { partial = "" }
        }
    }

    /// Tippen irgendwo: zuhören starten – oder, falls OSKAR gerade zuhört, beenden und abschicken.
    /// Spricht OSKAR gerade, unterbricht das Tippen ihn und er hört zu.
    func tapToTalk() {
        if isListening { SpeechInput.shared.stop(); return }
        if SpeechOutput.shared.isSpeaking {
            SpeechOutput.shared.stop()
            // kurz warten, bis die laufende Antwort-Runde abgeschlossen ist
            Task { try? await Task.sleep(for: .milliseconds(250)); listenOnce() }
            return
        }
        listenOnce()
    }

    /// Einmal zuhören, dann antworten.
    func listenOnce() {
        guard !isBusy else { return }
        SpeechOutput.shared.stop()
        Task {
            do {
                SpeechInput.shared.onPartial = { [weak self] in if self?.hearing == true { self?.partial = $0 } }
                isListening = true
                hearing = true
                defer { isListening = false; hearing = false }
                let heard = try await SpeechInput.shared.listen()
                isListening = false
                hearing = false
                // Erkannten Satz während der Bearbeitung zeigen, danach ausblenden
                partial = heard
                await send(heard)
                fadeOutHeard(heard)
            } catch {
                partial = ""
                if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
            }
        }
    }

    /// Sprachmodus: hören → denken → sprechen → wieder hören, bis ausgeschaltet.
    func toggleVoiceMode() {
        voiceMode.toggle()
        voiceTask?.cancel()
        guard voiceMode else {
            SpeechInput.shared.cancel()
            SpeechOutput.shared.stop()
            return
        }
        voiceTask = Task {
            var silentRounds = 0
            SpeechInput.shared.onPartial = { [weak self] in if self?.hearing == true { self?.partial = $0 } }
            while voiceMode && !Task.isCancelled {
                do {
                    hearing = true
                    let heard = try await SpeechInput.shared.listen()
                    hearing = false
                    partial = heard
                    if heard.isEmpty {
                        silentRounds += 1
                        if silentRounds >= 3 { voiceMode = false }
                        continue
                    }
                    silentRounds = 0
                    let lower = heard.lowercased()
                    if ["stopp", "stop", "danke oskar", "thanks oskar", "ende"].contains(where: lower.hasSuffix) {
                        voiceMode = false
                        await SpeechOutput.shared.speak(Prefs.language.hasPrefix("en") ? "Okay, talk soon." : "Alles klar, bis gleich.")
                        break
                    }
                    await send(heard)
                    fadeOutHeard(heard)
                } catch {
                    hearing = false
                    partial = ""
                    if !(error is CancellationError) {
                        lines.append(.init(role: .system, text: error.localizedDescription))
                        voiceMode = false
                    }
                    break
                }
            }
        }
    }

    func newConversation() {
        agent.reset()
        lines.removeAll()
    }

    // MARK: SafeWake

    func runSafeWake() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            status = "Bereite dein Briefing vor …"
            defer { isBusy = false; status = "" }
            do {
                try await SafeWakeRunner.run()
            } catch {
                SwarmSignal.shared.mode = .idle
                lines.append(.init(role: .system, text: "SafeWake: \(error.localizedDescription)"))
            }
        }
    }

    /// App kommt nach vorn (z. B. nach dem Entsperren): Briefing anzeigen und ggf. den Song nachholen.
    func didBecomeActive() {
        if let text = SafeWakeRunner.recentBriefingText(), !lines.contains(where: { EmotionText($0.text).plain == EmotionText(text).plain }) {
            lines.append(.init(role: .oskar, text: text))
        }
        SafeWakeRunner.playPendingSong()
    }

}
