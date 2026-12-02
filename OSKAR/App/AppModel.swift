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
            Task { try? await Task.sleep(for: .seconds(2)); SpotifyService.log("Ergebnis: \(await SpotifyService.play(query: q))") }
        }
        #if os(iOS) && canImport(AlarmKit)
        // Diagnose: „-oskarTestSafeWake 1“ → Aufstehkontrolle ohne Nachwecker, nur Protokoll
        if UserDefaults.standard.string(forKey: "oskarTestSafeWake") != nil, #available(iOS 26.0, *) {
            Task {
                try? await Task.sleep(for: .seconds(2))
                WakeCheck.requestMotionPermission()
                WakeCheck.shared.begin(dryRun: true)
                WakeCheck.shared.keepAliveUntilDeadline()
            }
        }
        #endif
        #if os(iOS) && canImport(AlarmKit)
        if UserDefaults.standard.string(forKey: "oskarTestNotify") != nil, #available(iOS 26.0, *) {
            Task { try? await Task.sleep(for: .seconds(2)); WakeCheck.postAwake(round: 0, walked: true) }
        }
        #endif
        // Diagnose: „-oskarTestListen 1“ → einmal zuhören (Pegel im Protokoll)
        if UserDefaults.standard.string(forKey: "oskarTestListen") != nil {
            Task { try? await Task.sleep(for: .seconds(2)); listenOnce() }
        }
        // Diagnose: „-oskarTestProfile 1“ → Export, Änderung, Import mit falschem/richtigem Passwort
        if UserDefaults.standard.string(forKey: "oskarTestProfile") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let before = (Prefs.userName, Prefs.personality.summary, Prefs.facts.count, AlarmStore.shared.alarms.count, Keychain.get("kitToolboxKey"))
                Keychain.set("kitToolboxKey", "test-geheim-123")
                do {
                    let data = try ProfileTransfer.export(password: "richtig123", options: .init())
                    SpotifyService.log("Profil: \(data.count) Bytes, enthält Klartext-Schlüssel: \(String(data: data, encoding: .utf8)?.contains("test-geheim") == true)")
                    Prefs.userName = "GEÄNDERT"; Keychain.set("kitToolboxKey", "")
                    do { _ = try await ProfileTransfer.importProfile(data, password: "falsch") } catch { SpotifyService.log("Falsches Passwort → \(error.localizedDescription)") }
                    let s = try await ProfileTransfer.importProfile(data, password: "richtig123")
                    SpotifyService.log("Import: \(s.settings) Einstellungen, \(s.secrets) Schlüssel")
                    let after = (Prefs.userName, Prefs.personality.summary, Prefs.facts.count, AlarmStore.shared.alarms.count, Keychain.get("kitToolboxKey"))
                    SpotifyService.log("Vorher: \(before) | Nachher: \(after)")
                } catch { SpotifyService.log("Profil-Fehler: \(error.localizedDescription)") }
                Keychain.set("kitToolboxKey", before.4)
            }
        }
        // Diagnose: „-oskarTestBrowser 'search;Wetter Karlsruhe|read|click;3'“
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestBrowser") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                for c in cmds.split(separator: "|") {
                    let p = c.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                    let arg = p.count > 1 ? p[1] : nil
                    let r = await OskarBrowser.shared.run(action: p[0], url: arg, query: arg, target: arg,
                                                          text: p.count > 2 ? p[2] : nil, submit: false)
                    SpotifyService.log("Browser „\(c)“ → \(r.prefix(700).replacingOccurrences(of: "\n", with: " ⏎ "))")
                }
            }
        }
        // Diagnose: „-oskarTestAlarm 'set;06:30;werktags|list|disable;06:30|delete;06:30'“
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestAlarm") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                for c in cmds.split(separator: "|") {
                    let p = c.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
                    func at(_ i: Int) -> String? { i < p.count && !p[i].isEmpty ? p[i] : nil }
                    let r = await AlarmControl.run(action: p[0], time: at(1), repeatRule: at(2), date: at(3), label: at(4), newTime: at(5))
                    SpotifyService.log("Wecker „\(c)“ → \(r)")
                }
            }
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
        // „Stopp die Nachwecker“ direkt ausführen
        if AlarmControl.matchesStop(text) {
            let reply = AlarmControl.stopFollowUps()
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // Eindeutige Änderungen an Weckern direkt ausführen („SafeWake beim Wecker um 7 aus“, „nenn ihn Frühschicht“ …)
        if let e = AlarmControl.matchEdit(text) {
            let reply = AlarmControl.confirm(await AlarmControl.run(action: e.action, time: e.time, repeatRule: e.repeatRule,
                                                                    date: e.date, label: e.label, newTime: e.newTime))
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Stell mir einen Wecker für morgen um 9“ direkt ausführen – zuverlässig ohne Modell
        if let req = AlarmControl.matchSet(text) {
            let reply = await AlarmControl.runSet(req)
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Merk dir …“ / „Vergiss …“ direkt ausführen – kurze Bestätigung
        if let mem = Memory.match(text) {
            let reply = Memory.run(mem)
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) } else {
                SwarmSignal.shared.feel(.zuneigung, hold: 4)
                SwarmSignal.shared.pulse(0.5)
            }
            return reply
        }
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
            ToolBox.callsThisTurn = []
            var answer = try await agent.ask(text)
            // Behauptet das Modell, einen Wecker bearbeitet zu haben, ohne das Werkzeug zu benutzen? Dann nachhaken.
            let aboutAlarm = text.lowercased().contains("wecker") || text.lowercased().contains("weck mich")
            if aboutAlarm, !ToolBox.callsThisTurn.contains("manage_alarms"), !answer.contains("?") {
                SpotifyService.log("Wecker-Antwort ohne Werkzeugaufruf – frage nach")
                answer = try await agent.ask("Du hast das noch nicht ausgeführt. Benutze jetzt wirklich das Werkzeug manage_alarms für meinen Wunsch: \(text)")
                if !ToolBox.callsThisTurn.contains("manage_alarms") {
                    answer = "Das hat leider nicht geklappt – ich konnte den Wecker nicht bearbeiten. Du findest alle Wecker im Morning Briefing."
                }
            }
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
                lines.append(.init(role: .system, text: "Morning Briefing: \(error.localizedDescription)"))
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
