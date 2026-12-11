import Foundation
import AVFoundation
import SilentSpeechKit
import Observation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ChatLine: Identifiable, Equatable {
    enum Role { case user, oskar, system, tool }
    let id: UUID
    let role: Role
    let text: String
    /// Nur bei role == .tool: der Arbeitsschritt.
    var step: ToolStep?

    init(role: Role, text: String, id: UUID = UUID(), step: ToolStep? = nil) {
        self.id = id; self.role = role; self.text = text; self.step = step
    }
}

/// Ein Werkzeugaufruf, wie er im Verlauf erscheint.
struct ToolStep: Equatable {
    enum State: Equatable { case running, done, failed, denied, needsInfo }
    let name: String
    let input: JSON
    var state: State = .running
    var result = ""
    let started = Date()
    var duration: TimeInterval = 0
}

/// Zentrale App-Logik: verbindet Agent, Stimme, Schwarm und SafeWake.
@MainActor
@Observable
final class AppModel {
    var lines: [ChatLine] = []
    /// Letzte echte Aufgabe (für „nochmal“).
    @ObservationIgnored private var lastTask: String?
    var status = ""
    var partial = ""
    var isBusy = false
    var voiceMode = false
    var lastBriefing: Briefing?
    /// Welches Modell zuletzt geantwortet hat ("lokal", "KIT KI-Toolbox", "Claude").
    var backendLabel = ""
    /// Lautlos sprechen (Lippenlesen über die Frontkamera)
    @ObservationIgnored let silent = SilentSpeech()

    private let agent = Assistant()
    private var voiceTask: Task<Void, Never>?

    init() {
        agent.onStatus = { [weak self] s in self?.status = s }
        ToolBox.onEvent = { [weak self] event in self?.record(event) }
        SafeWakeRunner.onBriefing = { [weak self] b, result in
            guard let self else { return }
            self.lastBriefing = b
            if !self.lines.contains(where: { $0.text == b.briefing }) {
                self.lines.append(.init(role: .oskar, text: b.briefing))
            }
            if !result.isEmpty {
                let ok = result.hasPrefix("Spiele „")
                Task { await ToolBox.report("play_music", ["query": .string(b.song_query)]) {
                    ok ? .text(result) : .error(result)
                } }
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
        #if os(macOS)
        // Diagnose: „-oskarTestInspect <App>“ → Fensterliste der App ins Protokoll (nur lesen)
        if let app = UserDefaults.standard.string(forKey: "oskarTestInspect") {
            Task { try? await Task.sleep(for: .seconds(2)); SpotifyService.log("Inspect:\n" + MacUI.dumpTree(app: app) + "\n---\n" + ((try? MacUI.inspect(app: app)) ?? "Fehler")) }
        }
        #endif
        // Diagnose: „-oskarTestListen 1“ → einmal zuhören (Pegel im Protokoll)
        if UserDefaults.standard.string(forKey: "oskarTestListen") != nil {
            Task { try? await Task.sleep(for: .seconds(2)); listenOnce() }
        }
        // Lautlos sprechen eingeschaltet → Lippenlese-Netz im Hintergrund laden, damit das erste Antippen schnell ist
        if Prefs.silentSpeech && englishLipModelBundled {
            Task { try? await Task.sleep(for: .seconds(3)); await prepareFreeReading() }
        }
        // Diagnose: „-oskarTestAVSR 1“ → englisches Lippenlese-Modell laden und Documents/sample.gray (88×88, 25 fps) lesen
        if UserDefaults.standard.string(forKey: "oskarTestAVSR") != nil {
            Task {
                var t = Date()
                let reader = await Task.detached { EnglishLipReader(bundle: .main) }.value
                SpotifyService.log("AVSR: geladen=\(reader != nil) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sample.gray")
                guard let reader, let gray = try? Data(contentsOf: url) else { SpotifyService.log("AVSR: keine Probe"); return }
                let total = gray.count / 7744
                for n in [total, total, 80, 63, 81] { // gleiche Länge = warm, andere Längen: neu übersetzen?
                    t = Date()
                    let text = (try? await reader.read(MouthClip(gray: gray.prefix(n * 7744), count: n, fps: 25))) ?? "Fehler"
                    SpotifyService.log("AVSR: \(n) Bilder „\(text)“ in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
                }
            }
        }
        // Diagnose: „-oskarTestEmbed 1“ → Rechenzeit der Netz-Merkmale für typische Satzlängen (ohne Kamera)
        if UserDefaults.standard.string(forKey: "oskarTestEmbed") != nil {
            Task {
                var t = Date()
                let reader = await Task.detached { EnglishLipReader(bundle: .main) }.value
                SpotifyService.log("Embed: geladen=\(reader != nil) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
                guard let reader else { return }
                for n in [45, 60, 90, 60, 45, 120, 75, 60] { // Bilder bei 30 fps
                    var g = Data(count: n * MouthClip.size * MouthClip.size)
                    for i in g.indices { g[i] = UInt8((i * 7 + i / 7744 * 13) % 256) }
                    t = Date()
                    let v = try? await reader.embed(MouthClip(gray: g, count: n, fps: 30))
                    SpotifyService.log("Embed: \(n) Bilder → \(v?.count ?? 0) Vektoren in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
                }
                SpotifyService.log("Embed fertig")
            }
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
        #if os(iOS)
        // Diagnose: „-oskarTestBgSpeak 1“ → App öffnen, 6 s „Modell-Wartezeit“, dann im Hintergrund sprechen
        if UserDefaults.standard.string(forKey: "oskarTestBgSpeak") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                _ = await AppLauncher.openApp("karten", text: "Schlossplatz Karlsruhe")
                SpotifyService.log("Sprechen startet, App-Zustand: \(UIApplication.shared.applicationState == .background ? "Hintergrund" : "vorne/inaktiv")")
                await SpeechOutput.shared.speak("Ich habe die Karte geöffnet. Bis zum Schlossplatz sind es nur wenige Minuten.")
                BackgroundSpeech.release()
                SpotifyService.log("Sprechen fertig")
            }
        }
        #endif
        // Diagnose: „-oskarTestPlaces Pizzeria“ → Ortssuche ohne Navigation
        if let q = UserDefaults.standard.string(forKey: "oskarTestPlaces") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                SpotifyService.log("Orte: " + (await AppLauncher.findPlaces(q)).replacingOccurrences(of: "\n", with: " | "))
                SpotifyService.log(AppLauncher.showPlaces("1, 2, 3"))
                let t = Date()
                await SpeechOutput.shared.speak("Ich habe dir drei Pizzerien in der Nähe auf der Karte markiert.")
                BackgroundSpeech.release()
                SpotifyService.log("Gesprochen, Start nach \(String(format: "%.1f", Date().timeIntervalSince(t))) s inkl. Sprechen")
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
                let size = try? await OskarBrowser.shared.webView.evaluateJavaScript("innerWidth + 'x' + innerHeight")
                SpotifyService.log("Browser-Ansicht: \(size ?? "?") (Bildschirm \(OskarBrowser.screenSize))")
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
        // Diagnose: „-oskarTestRender <Ordner>::<Satz1>|<Satz2>“ → Thorsten-Ausgabe als piper_1.wav … speichern (Stimmvergleich)
        if let spec = UserDefaults.standard.string(forKey: "oskarTestRender"), let sep = spec.range(of: "::") {
            let dir = URL(fileURLWithPath: String(spec[..<sep.lowerBound]))
            let texts = spec[sep.upperBound...].split(separator: "|").map(String.init)
            Task {
                for (i, t) in texts.enumerated() {
                    let t0 = Date()
                    guard let buf = await ThorstenVoice.shared.synthesize(Anglicisms.apply(t), speed: SpeechOutput.thorstenSpeed(nil)) else { continue }
                    let secs = Date().timeIntervalSince(t0)
                    let url = dir.appendingPathComponent("\(ThorstenVoice.shared.engineName.lowercased())_\(i + 1).wav")
                    if let f = try? AVAudioFile(forWriting: url, settings: buf.format.settings) { try? f.write(from: buf) }
                    SpotifyService.log("Render \(i + 1): \(String(format: "%.2f", secs)) s Rechenzeit für \(String(format: "%.2f", Double(buf.frameLength) / buf.format.sampleRate)) s Audio")
                }
                SpotifyService.log("Render fertig")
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
        // Diagnose: „-oskarTestCancel <Frage>“ → Frage stellen, nach 4 s abbrechen, dann prüfen, ob die nächste Frage normal klappt
        if let q = UserDefaults.standard.string(forKey: "oskarTestCancel") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let t0 = Date()
                Task { try? await Task.sleep(for: .seconds(4)); self.cancelThinking() }
                let r = await send(q, speak: false)
                SpotifyService.log("Abbruch-Test: Ergebnis \(r ?? "nil") nach \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, letzte Zeile: \(lines.last?.text ?? "")")
                let r2 = await send("Antworte nur mit dem Wort Hallo.", speak: false)
                SpotifyService.log("Abbruch-Test: Folgefrage → \(r2 ?? "nil")")
            }
        }
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestSend") {
            Task {
                for c in cmds.split(separator: "|") {
                    let r = await send(String(c), speak: false)
                    SpotifyService.log("Befehl „\(c)“ → \(r?.isEmpty == true ? "still erledigt" : r ?? "Fehler: \(self.lines.last?.text ?? "")")")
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
        startSituationWatch()
        #if os(macOS)
        MusicDucker.shared.recover()
        RewindRecorder.shared.start()
        AudioRewind.shared.start()
        #endif
    }

    /// Situations-Erinnerungen: beim Eintreten in den Chat schreiben und – wenn OSKAR gerade frei ist – sagen.
    private func startSituationWatch() {
        let watch = SituationWatch.shared
        watch.onFire = { [weak self] r in
            guard let self else { return }
            self.lines.append(.init(role: .oskar, text: "Erinnerung: \(r.text)"))
            SwarmSignal.shared.feel(.neugierig, hold: 4)
            guard !self.isBusy, !self.isListening, !SpeechOutput.shared.isSpeaking else { return }
            Task { await SpeechOutput.shared.speak("Kleine Erinnerung: \(r.text)") }
        }
        watch.start()
        #if os(macOS)
        let presence = PresenceWatch.shared
        presence.onTrustedReturn = { SituationWatch.shared.markReturned() }
        presence.onWelcome = { [weak self] text, speak in
            guard let self else { return }
            self.lines.append(.init(role: .oskar, text: text))
            SwarmSignal.shared.feel(.zuneigung, hold: 4)
            guard speak, !self.isBusy, !self.isListening, !SpeechOutput.shared.isSpeaking else { return }
            Task { await SpeechOutput.shared.speak(text) }
        }
        presence.start()
        #if DEBUG
        if UserDefaults.standard.string(forKey: "oskarTestFaceModel") != nil { _ = FaceGate.shared } // loggt das Verfahren
        if let q = UserDefaults.standard.string(forKey: "oskarTestRewind") {
            Task {
                try? await Task.sleep(for: .seconds(14))
                for input: JSON in [["action": "search", "query": .string(q)], ["action": "summary"], ["action": "at", "time": .string(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]))]] {
                    let out = await RewindTool.run(input)
                    SpotifyService.log("Rewind-Test \(input["action"]?.string ?? ""): \(out.content.string?.prefix(300) ?? "-")")
                }
            }
        }
        if UserDefaults.standard.bool(forKey: "oskarRunShow") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                self.runSafeWake()
            }
        }
        if UserDefaults.standard.bool(forKey: "oskarTestShow") {
            Task {
                print("NEWS \(await NewsService.headlines().prefix(3).joined(separator: " | "))")
                do {
                    let b = try await BriefingService.generate()
                    print("BRIEF \(b.briefing)\nSONG \(b.song_query) – \(b.song_reason)")
                } catch { print("SHOWFEHLER \(error.localizedDescription)") }
                exit(0)
            }
        }
        if let chat = UserDefaults.standard.string(forKey: "oskarTestReact") {
            Task {
                let out = await MacMessages.react(chat: chat, match: UserDefaults.standard.string(forKey: "oskarTestReactMatch") ?? "", emoji: "👍")
                print("REACT \(out.isError ? "FEHLER" : "ok"): \(out.content.string ?? "")")
                exit(0)
            }
        }
        if let chat = UserDefaults.standard.string(forKey: "oskarTestOpenChat") {
            Task {
                let r = await MacMessages.openChat(chat)
                switch r { case .success(let t): print("OPENCHAT ok: \(t)"); case .failure(let p): print("OPENCHAT nein: \(p.message)") }
                try? await Task.sleep(for: .milliseconds(800))
                if let wa = NSWorkspace.shared.runningApplications.first(where: { MacMessages.whatsAppIDs.contains($0.bundleIdentifier ?? "") }) {
                    print("TITLE \(MacMessages.chatTitle(pid: wa.processIdentifier) ?? "-")")
                    if let m = UserDefaults.standard.string(forKey: "oskarTestMenu") {
                        for line in await MacMessages.dumpMenu(pid: wa.processIdentifier, match: m) { print("MENU \(line)") }
                    }
                }
                exit(0)
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestResolve") != nil {
            Task {
                print("RESOLVE \(Self.expandAbbreviations("schreibe Philipp Weiß bei WA Hallo Welt"))")
                for (to, text) in [("WA Hallo Welt", "Philipp Weiß"), ("Philipp Weiß", "Hallo Welt"), ("Philipp", "Hallo Welt")] {
                    switch await MacMessages.resolve(["to": .string(to), "text": .string(text)]) {
                    case .success(let n): print("RESOLVE ok | \(to) → \(n)")
                    case .failure(let p): print("RESOLVE nein | \(to) → \(p.message)")
                    }
                }
                exit(0)
            }
        }
        if let who = UserDefaults.standard.string(forKey: "oskarTestMessage") {
            // Nur ins Eingabefeld legen, nie senden
            Task {
                let out = await MacMessages.run(["to": .string(who), "text": .string(UserDefaults.standard.string(forKey: "oskarTestMessageText") ?? "Test"), "send": false])
                print("MESSAGE \(out.isError ? "FEHLER" : "ok"): \(out.content.string ?? "")")
                exit(0)
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestSafety") != nil {
            let cases: [(String, String, JSON)] = [
                ("Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "mac_ui", ["action": "set_text", "submit": true, "text": "x"]),
                ("Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "mac_key", ["combo": "return"]),
                ("Frag Max in Signal, ob er morgen Zeit hat", "mac_key", ["combo": "return"]),
                ("Schreib Lisa, dass ich später komme, aber schick es noch nicht ab", "mac_key", ["combo": "return"]),
                ("Bereite eine Mail an Jonas als Entwurf vor", "mac_key", ["combo": "cmd+shift+d"]),
                ("Öffne WhatsApp und zeig mir den Chat mit Clemens", "mac_key", ["combo": "return"]),
                ("Lösch den Wecker um 7", "manage_alarms", ["action": "delete", "time": "07:00"]),
                ("Was steht morgen an?", "manage_alarms", ["action": "delete", "time": "07:00"]),
                ("Du musst mich nicht mehr an die JC Vergabe erinnern", "edit_reminder", ["action": "delete", "match": "JC"]),
                ("Beende Spotify", "mac_key", ["combo": "cmd+q"]),
                ("Öffne Spotify", "mac_key", ["combo": "cmd+q"]),
                ("Lösch die Datei test.txt", "mac_key", ["combo": "cmd+delete"]),
                ("Führe den Kurzbefehl Licht an aus", "run_shortcut", ["name": "Licht an"]),
            ]
            for (req, tool, input) in cases {
                ToolBox.currentRequest = req
                let q = Safety.question(for: tool, input: input)
                print("SAFETY \(q == nil ? "ohne Frage" : "FRAGT     ") | \(tool) \(input["combo"]?.string ?? input["action"]?.string ?? "") | \(req)")
            }
            for (req, label) in [("Schreib Clemens auf WhatsApp hallo", "Senden"), ("Schreib Clemens auf WhatsApp hallo", "Löschen"),
                                 ("Lösch die Mail von Amazon", "Löschen Wirklich löschen?"), ("Bestell mir das Buch", "Jetzt kaufen"),
                                 ("Schreib Max eine Mail", "Weiterleiten"), ("Leite die Mail an Max weiter", "Weiterleiten"),
                                 ("Lösch das Foto", "Bestätigen Foto löschen?"), ("Schreib Max", "Bezahlen senden")] {
                ToolBox.currentRequest = req
                print("SAFETY Taste \(Safety.coveredByRequest(label) ? "ohne Frage" : "FRAGT     ") | „\(label)“ | \(req)")
            }
            for req in ["Schreib Lisa, dass ich später komme, aber schick es noch nicht ab", "Öffne WhatsApp und zeig mir den Chat mit Clemens",
                        "Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "Frag Max in Signal, ob er morgen Zeit hat",
                        "Sag Anna, dass das Meeting ausfällt", "Antworte Paul mit ja", "Was hat Clemens geschrieben?", "Lies mir die letzte Nachricht vor",
                        "Wie wird das Wetter?", "Schreib mir einen Text über Katzen", "Sag mir Bescheid, wenn es regnet", "Schreib das in meine Notizen", "Schreib Max auf WhatsApp: bin gleich da", "Teil Paul mit, dass ich krank bin", "Tipp die Nachricht an Max nur ein, ich schicke selbst", "Schick Mama ein Foto vom Hund", "Schreib eine Nachricht an Jonas, dass ich komme", "Schick mir den Link", "Mail an Frau Berg, dass der Termin steht", "Frag mich morgen nochmal"] {
                print("SAFETY senden \(Safety.requested(.send, in: req) ? "beauftragt" : "nein      ") | \(req)")
            }
            for req in ["Schrieb eine WhatsApp an clemens in der ich frage wann sein TGI Tut morgen nochmal anfängt?", "Whatsapp an Max: bin gleich da"] {
                ToolBox.currentRequest = req
                let q = Safety.question(for: "send_message", input: ["to": "Clemens", "text": "x"])
                print("SAFETY send_message \(q == nil ? "ohne Frage" : "FRAGT     ") | \(req)")
            }
            for raw in ["Task-Ergebnis erledigt: Erfolg\nApp: Telegram\nEvidence: „Bin jetzt bis ca. 17 Uhr im Office, falls jemand vorbei kommen möchte“ – das ist die letzte Nachricht im WikiQuery-Chat von Nico Hörter.",
                        "Task erledigt: Nachricht an Clemens gesendet und zugestellt.",
                        "Ergebnis: Erfolg\nBeleg: VPN ist verbunden",
                        "Morgen wird es 5 Grad.\nAm Nachmittag regnet es.",
                        "App: WhatsApp\nStatus: erledigt"] {
                print("PROSE \(OskarAgent.prose(raw).replacingOccurrences(of: "\n", with: " ⏎ "))")
            }
            for raw in ["Ich konnte leider keine Nachricht an Nils senden, da ich seine Kontaktdaten nicht finden konnte. Du könntest vielleicht nachfragen, wer in der Anfrage der Empfänger ist (Name einer Person, „bei WA“ heißt per WhatsApp). Ist er unklar, frag den Nutzer.",
                        "Erledigt. Rufe jetzt send_message mit current_chat=true auf."] {
                print("PROSE \(OskarAgent.prose(raw))")
            }
            for t in ["reagiere mit daumenrunter auf die Nachricht 16:30Uhr in der WhatsApp Gruppe Bibrunde", "Schick Hallo Welt per WhatsApp an Philipp",
                      "Wie wird das Wetter?", "Verbinde mich mit dem InvoiceFlow-Server in Termius", "Was hat Nils in WhatsApp geschrieben?", "Erinnere mich morgen an Mail"] {
                print("APPCTL \(Assistant.needsAppControl(t) ? "stark" : "lokal") | \(t)")
            }
            ToolBox.currentRequest = "Wie wird das Wetter?"
            print("SAFETY send_message \(Safety.question(for: "send_message", input: ["to": "Clemens", "text": "x"]) == nil ? "ohne Frage" : "FRAGT     ") | Wie wird das Wetter?")
            for t in ["fast versuche neu", "nochmal bitte", "Probier es noch einmal", "Versuch nicht, Max zu erreichen, sondern ruf Paul an und frag ihn nach dem Termin", "Wie spät ist es?", "Schreib Max"] {
                print("SAFETY retry \(Self.isRetry(t) ? "ja  " : "nein") | \(t)")
            }
            ToolBox.currentRequest = ""
            exit(0)
        }
        if UserDefaults.standard.string(forKey: "oskarTestDuck") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard await SpotifyService.isAnythingPlaying() == true else { SpotifyService.log("Duck-Test: Spotify spielt nicht – übersprungen"); return }
                MusicDucker.shared.duck()
                try? await Task.sleep(for: .seconds(2.5))
                SpotifyService.log("Duck-Test: während des Sprechens \(String(describing: await MusicDucker.shared.debugVolume()))")
                MusicDucker.shared.release()
                try? await Task.sleep(for: .seconds(3))
                SpotifyService.log("Duck-Test: danach \(String(describing: await MusicDucker.shared.debugVolume()))")
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestPresence") != nil {
            Task {
                try? await Task.sleep(for: .seconds(3))
                await presence.debugCycle(awayFor: 23 * 60)
                SpotifyService.log("Willkommen-Test: \(self.lines.last?.text ?? "-")")
            }
        }
        #endif
        #endif
        #if DEBUG
        // Diagnose: „-oskarTestSituation <App>“ → Erinnerung für diese App anlegen (feuert beim nächsten Wechsel dorthin)
        if let app = UserDefaults.standard.string(forKey: "oskarTestSituation") {
            let words = UserDefaults.standard.string(forKey: "oskarTestSituationWords") ?? ""
            SpotifyService.log("Situation-Test: " + ToolBox.situationReminder(["app": .string(app), "text": .string("Test für \(app)"), "words": .string(words)]).content.prettyString)
        }
        #endif
    }

    // MARK: Arbeitsschritte

    #if os(macOS)
    /// Hat OSKAR für die Aufgabe andere Apps bedient, holt er sich danach wieder nach vorne –
    /// außer der Nutzer wollte gerade etwas geöffnet oder gezeigt bekommen („Öffne Spotify“, „Zeig mir die Datei“).
    static func returnToOskar(request: String) {
        let acting = ToolBox.callsThisTurn.contains { $0.hasPrefix("mac_") || $0 == "open_app" || $0 == "send_message" }
        guard acting, NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let r = request.lowercased()
        let wantsToSee = r.range(of: #"\b(öffne\w*|mach\w* .*\bauf\b|zeig\w*|starte\w*|wechsel\w*|geh\w* (zu|in)|bring\w* .*nach vorn\w*|open|show|launch|switch to)\b"#,
                                 options: .regularExpression) != nil
        if wantsToSee && !Safety.requested(.send, in: request) { return }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
    #endif

    /// Gängige Kürzel für Kanäle: „bei WA“, „per TG“, „iMsg“ …
    static func expandAbbreviations(_ text: String) -> String {
        var t = text
        for (pattern, full) in [(#"\bWA\b"#, "WhatsApp"), (#"(?i)\bwhats ?app\b"#, "WhatsApp"), (#"(?i)\bwapp\b"#, "WhatsApp"),
                                (#"\bTG\b"#, "Telegram"), (#"(?i)\bimsg\b"#, "iMessage"), (#"(?i)\bi-message\b"#, "iMessage")] {
            t = t.replacingOccurrences(of: pattern, with: full, options: .regularExpression)
        }
        return t
    }

    /// „nochmal“, „versuch es neu“, „fast, versuche neu“, „probier nochmal“, „try again“ …
    static func isRetry(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard t.count <= 45 else { return false }
        return t.range(of: #"\b(nochmal|noch mal|noch einmal|erneut|versuch\w*|probier\w*|wiederhol\w*|try again|retry|again)\b"#,
                       options: .regularExpression) != nil
    }

    /// Klingt die Antwort nach einer ausgeführten Änderung (statt nach Auskunft oder Rückfrage)?
    static func claimsDone(_ answer: String) -> Bool {
        let t = EmotionText(answer).plain.lowercased()
        guard !t.contains("?") else { return false }
        let stems = ["gelöscht", "entfernt", " raus.", " raus!", " raus,", "rausgenommen", "rausgeworfen", "angelegt", "eingetragen", "gestellt", "gesetzt",
                     "gemerkt", "gespeichert", "abgehakt", "verschoben", "geändert", "umbenannt", "gesendet", "geschickt", "hinzugefügt",
                     "erledigt", "abgesagt", "deaktiviert", "aktiviert", "ausgeschaltet", "eingeschaltet", "storniert", "aufgehoben",
                     "erinnere dich nicht mehr", "erinnere ich dich nicht mehr", "werde dich nicht mehr"]
        return stems.contains { t.contains($0) }
    }

    /// Sehr knappe Bestätigung einer ausgeführten Aktion.
    static func shortConfirmation(_ tool: String, _ input: JSON) -> String {
        let action = input["action"]?.string ?? ""
        switch tool {
        case "create_reminder": return "Erinnerung gesetzt."
        case "edit_reminder":
            return ["rename": "Umbenannt.", "reschedule": "Verschoben.", "complete": "Abgehakt.", "delete": "Gelöscht."][action] ?? "Geändert."
        case "create_calendar_event": return "Termin eingetragen."
        case "play_music": return "Läuft."
        case "music_control":
            return ["pause": "Pausiert.", "resume": "Läuft weiter.", "next": "Nächster Song.",
                    "previous": "Vorheriger Song.", "volume": "Lautstärke angepasst."][action] ?? "Erledigt."
        case "manage_alarms":
            return ["set": "Wecker gestellt.", "change": "Wecker geändert.", "delete": "Wecker gelöscht.",
                    "enable": "Wecker an.", "disable": "Wecker aus.", "safewake_on": "SafeWake an.", "safewake_off": "SafeWake aus.",
                    "briefing_on": "Briefing an.", "briefing_off": "Briefing aus.", "stop_followups": "Nachwecker gestoppt."][action] ?? "Erledigt."
        case "remember_fact": return "Gemerkt."
        case "rewind": return "Hier ist es."
        case "send_message": return "Gesendet."
        case "situation_reminder": return ["delete": "Gelöscht.", "list": "Hier sind sie."][action] ?? "Ich melde mich dann."
        case "forget_fact": return "Vergessen."
        case "navigate": return "Navigation gestartet."
        case "show_places": return "Auf der Karte."
        case "open_app", "open_url", "mac_apps": return "Geöffnet."
        case "run_shortcut": return "Kurzbefehl ausgeführt."
        case "mac_files": return ["reveal": "Im Finder gezeigt.", "open": "Geöffnet."][action] ?? "Erledigt."
        case "mac_notes": return ["create": "Notiz angelegt.", "append": "Notiz ergänzt.", "show": "Notiz geöffnet."][action] ?? "Erledigt."
        default: return "Erledigt."
        }
    }

    /// Direktweg ausführen und als Arbeitsschritt im Verlauf zeigen.
    private static func direct(_ tool: String, _ input: JSON, _ work: () async -> String) async -> String {
        var text = ""
        await ToolBox.report(tool, input) {
            text = await work()
            return text.hasPrefix("Fehler") ? .error(text) : .text(text)
        }
        return text
    }

    private func record(_ event: ToolBox.Event) {
        switch event {
        case .started(let id, let name, let input):
            lines.append(.init(role: .tool, text: name, id: id, step: ToolStep(name: name, input: input)))
        case .finished(let id, let out):
            guard let i = lines.lastIndex(where: { $0.id == id }), var step = lines[i].step else { return }
            let text = out.content.string
                ?? (out.content.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
            step.result = text.count > 2000 ? String(text.prefix(2000)) + " …" : text
            step.state = text.hasPrefix("Rückfrage nötig") ? .needsInfo
                : !out.isError ? .done : text.hasPrefix("Abgebrochen: Der Nutzer") ? .denied : .failed
            step.duration = Date().timeIntervalSince(step.started)
            lines[i].step = step
        }
    }

    // MARK: Text & Sprache

    @discardableResult
    func send(_ text: String, speak: Bool = true) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lines.append(.init(role: .user, text: text))
        // „Stopp die Nachwecker“ direkt ausführen
        if AlarmControl.matchesStop(text) {
            let reply = await Self.direct("manage_alarms", ["action": "stop_followups"]) { AlarmControl.stopFollowUps() }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Timer auf 8 Minuten“ / „Weck mich in 20 Minuten“ – Uhrzeit selbst ausrechnen, nicht vom Modell
        if let req = AlarmControl.matchTimer(text) {
            let reply = await Self.direct("manage_alarms", ["action": "set", "time": .string("in \(req.minutes) min")]) { await AlarmControl.runTimer(req) }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // Eindeutige Änderungen an Weckern direkt ausführen („SafeWake beim Wecker um 7 aus“, „nenn ihn Frühschicht“ …)
        if let e = AlarmControl.matchEdit(text) {
            let reply = AlarmControl.confirm(await Self.direct("manage_alarms", ["action": .string(e.action), "time": .string(e.time ?? "")]) {
                await AlarmControl.run(action: e.action, time: e.time, repeatRule: e.repeatRule,
                                       date: e.date, label: e.label, newTime: e.newTime)
            })
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Stell mir einen Wecker für morgen um 9“ direkt ausführen – zuverlässig ohne Modell
        if let req = AlarmControl.matchSet(text) {
            let reply = await Self.direct("manage_alarms", ["action": "set", "time": .string(req.time)]) { await AlarmControl.runSet(req) }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Merk dir …“ / „Vergiss …“ direkt ausführen – kurze Bestätigung
        if let mem = Memory.match(text) {
            let memInput: JSON = { switch mem { case .remember(let t), .forget(let t): return ["text": .string(t)] } }()
            let memTool = { if case .remember = mem { return "remember_fact" } else { return "forget_fact" } }()
            let reply = await Self.direct(memTool, memInput) { Memory.run(mem) }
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
            let (tool, toolInput): (String, JSON) = {
                switch cmd {
                case .play(let q): return ("play_music", ["query": .string(q)])
                case .control(let a): return ("music_control", ["action": .string(a)])
                }
            }()
            var problem: String?
            await ToolBox.report(tool, toolInput) {
                problem = await cmd.run()
                return problem.map { .error($0) } ?? .text("Erledigt.")
            }
            if let problem {
                lines.append(.init(role: .system, text: problem))
                if speak { await SpeechOutput.shared.speak(problem) }
                return problem
            }
            // Ganz knapp bestätigen, was passiert ist.
            let done = Self.shortConfirmation(tool, toolInput)
            lines.append(.init(role: .oskar, text: done))
            if speak { await SpeechOutput.shared.speak(done) }
            return done
        }
        isBusy = true
        status = "Denke nach …"
        SwarmSignal.shared.mode = .thinking
        let firstLine = lines.count
        var finalAnswer = ""
        defer {
            isBusy = false; status = ""
            // Aus längeren oder holprigen Abläufen lernen (im Hintergrund, blockiert nichts).
            let steps = lines[min(firstLine, lines.count)...].compactMap(\.step)
            if Lessons.worthLearning(steps) {
                let task = text, answer = finalAnswer
                Task { await Lessons.learn(task: task, steps: steps, answer: answer) }
            }
        }
        do {
            ToolBox.callsThisTurn = []
            ToolBox.signaturesThisTurn = []
            Secrets.newTurn()
            // „Nochmal“, „versuch's neu“: die vorige Aufgabe meinen – sonst hält das Modell sie für erledigt und rät.
            // Abkürzungen ausschreiben („WA“ → WhatsApp), damit das Modell Empfänger und Kanal nicht verwechselt
            let text = Self.expandAbbreviations(text)
            var task = text
            #if os(macOS)
            // „Schick hinterher …“ ohne Empfänger → an wen zuletzt geschrieben wurde
            if let last = MacMessages.lastRecipient, Date().timeIntervalSince(last.at) < 1800,
               text.lowercased().range(of: #"\b(schick|schreib|send|antwort)\w*"#, options: .regularExpression) != nil {
                task += "\n[Kontext: Zuletzt hast du per \(last.app) an \(last.name) geschrieben. Nennt die Anfrage keinen anderen Empfänger, ist \(last.name) gemeint – nutze send_message.]"
            }
            #endif
            if let prev = lastTask, Self.isRetry(text) {
                task = "\(text)\n[Gemeint ist die vorige Aufgabe – mach sie jetzt erneut und vollständig: „\(prev)“]"
                ToolBox.currentRequest = prev + " – " + text
            } else {
                ToolBox.currentRequest = text
                lastTask = text
            }
            AlarmControl.setThisTurn = []
            AgentJournal.task(text)
            let run = Task { try await agent.ask(task) }
            askTask = run
            defer { askTask = nil }
            var answer = try await run.value
            defer { AgentJournal.answer(answer) }
            // Behauptet das Modell, einen Wecker bearbeitet zu haben, ohne das Werkzeug zu benutzen? Dann nachhaken.
            let aboutAlarm = text.lowercased().contains("wecker") || text.lowercased().contains("weck mich")
            if aboutAlarm, !ToolBox.callsThisTurn.contains("manage_alarms"), !answer.contains("?") {
                SpotifyService.log("Wecker-Antwort ohne Werkzeugaufruf – frage nach")
                answer = try await agent.ask("Du hast das noch nicht ausgeführt. Benutze jetzt wirklich das Werkzeug manage_alarms für meinen Wunsch: \(text)")
                if !ToolBox.callsThisTurn.contains("manage_alarms") {
                    answer = "Das hat leider nicht geklappt – ich konnte den Wecker nicht bearbeiten. Du findest alle Wecker im Morning Briefing."
                }
            }
            // Behauptet die Antwort, etwas erledigt zu haben („sind raus“, „gelöscht“, „angelegt“), obwohl in dieser
            // Anfrage kein einziges Werkzeug lief? Dann ist nichts passiert → einmal nachhaken, sonst ehrlich sagen.
            if ToolBox.callsThisTurn.isEmpty, Self.claimsDone(answer), !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") {
                SpotifyService.log("Erledigt behauptet, aber kein Werkzeug benutzt – hake nach")
                answer = try await agent.ask("""
                [System: Du hast geantwortet, als wäre etwas erledigt („\(answer.prefix(120))“), aber in dieser Anfrage wurde kein \
                Werkzeug aufgerufen – es ist also NICHTS passiert. Führe es jetzt wirklich mit dem passenden Werkzeug aus (erst \
                nachsehen, z. B. list, dann ändern). Ist keine Aktion nötig, sag das ehrlich, ohne „erledigt“ zu behaupten.]
                Meine Anfrage war: \(text)
                """)
                if ToolBox.callsThisTurn.isEmpty, Self.claimsDone(answer) {
                    answer = "Moment – das habe ich noch nicht wirklich erledigt, es wurde nichts geändert. Sag es mir bitte noch einmal etwas genauer."
                }
            }
            // Immer ausformuliert antworten – nie „Task-Ergebnis: … / App: … / Evidence: …“
            answer = OskarAgent.prose(answer)
            #if os(macOS)
            Self.returnToOskar(request: text)
            #endif
            // Nennt das Modell eine andere Uhrzeit als die tatsächlich gestellte? Dann die echte ansagen.
            answer = AlarmControl.checkedAnswer(answer)
            backendLabel = agent.lastBackend?.rawValue ?? ""
            // Antwortet das Modell nur mit „[still]“ oder gar nichts: selbst ganz knapp bestätigen, was getan wurde.
            if EmotionText(answer).plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || answer.trimmingCharacters(in: .whitespacesAndNewlines) == "Erledigt." {
                let last = lines[min(firstLine, lines.count)...].compactMap(\.step).last { $0.state == .done }
                answer = last.map { Self.shortConfirmation($0.name, $0.input) } ?? "Erledigt."
            }
            finalAnswer = answer
            // Bestätigter Erfolg an einer App → merken, wofür diese App genutzt wird (z. B. SSH → Termius).
            if let result = ToolBox.taskResult, result.success, let app = ToolBox.lastActedApp {
                let task = text
                Task { await Lessons.rememberApp(app, for: task) }
            }
            lines.append(.init(role: .oskar, text: answer))
            if speak {
                await SpeechOutput.shared.speak(answer)
                // Wurde für das Vorlesen im Hintergrund wach gehalten → jetzt freigeben
                BackgroundSpeech.release()
            } else {
                SwarmSignal.shared.mode = .idle
                if let e = EmotionText(answer).last { SwarmSignal.shared.feel(e, hold: 8) }
            }
            return answer
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                lines.append(.init(role: .system, text: "Abgebrochen."))
                AgentJournal.answer("(vom Nutzer abgebrochen)")
            } else {
                lines.append(.init(role: .system, text: error.localizedDescription))
            }
            SwarmSignal.shared.mode = .idle
            return nil
        }
    }

    /// Laufende Anfrage des Modells. Doppelklick auf OSKAR bricht sie ab.
    private var askTask: Task<String, Error>?

    /// Denkprozess (und laufende Werkzeug-Schleife) abbrechen; spricht OSKAR gerade, verstummt er.
    func cancelThinking() {
        if let t = askTask, !t.isCancelled {
            t.cancel()
            status = "Breche ab …"
            SpotifyService.log("Vom Nutzer per Doppelklick abgebrochen")
        }
        if SpeechOutput.shared.isSpeaking { SpeechOutput.shared.stop() }
    }

    func submitTyped(_ text: String) {
        // Auch getippte Fragen werden vorgelesen – abschaltbar unter Einstellungen → Stimme.
        Task { await send(text, speak: voiceMode || UserDefaults.standard.object(forKey: "speakTypedReplies") as? Bool ?? true) }
    }

    private(set) var isListening = false {
        didSet {
            #if os(macOS)
            // Musik leiser, solange OSKAR zuhört (wie beim Sprechen)
            guard isListening != oldValue else { return }
            isListening ? MusicDucker.shared.duck() : MusicDucker.shared.release()
            #endif
        }
    }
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
        if isListening { SpeechInput.shared.stop(); silent.cancel(); return }
        if SpeechOutput.shared.isSpeaking {
            SpeechOutput.shared.stop()
            // kurz warten, bis die laufende Antwort-Runde abgeschlossen ist
            Task { try? await Task.sleep(for: .milliseconds(250)); self.listenOrRead() }
            return
        }
        listenOrRead()
    }

    /// Mikrofon – oder Lippenlesen, wenn „Lautlos sprechen“ an ist und Sätze angelernt sind.
    private func listenOrRead() {
        configureLipServer()
        silent.usesPhrases = Prefs.silentPhrases
        let phrasesReady = Prefs.silentPhrases && !silent.trainedPhrases.isEmpty
        let freeReady = silent.server != nil || (Prefs.freeReading == .english && englishLipModelBundled)
        if Prefs.silentSpeech && (phrasesReady || freeReady) { readLips() } else { listenOnce() }
    }

    /// Freies Lippenlesen aus den Einstellungen übernehmen (Dienst sofort, englisches Modell sobald geladen).
    func configureLipServer() {
        let mode = Prefs.freeReading
        let s = Prefs.lipServer.trimmingCharacters(in: .whitespaces)
        silent.server = mode == .german
            ? URL(string: s).flatMap { $0.scheme?.hasPrefix("http") == true ? LipReadingServer(url: $0) : nil } : nil
        silent.englishReader = mode == .english ? loadedEnglishReader : nil
        // Das Netz macht auch angelernte (deutsche) Sätze trennscharf – unabhängig vom freien Lesen
        silent.encoder = Prefs.silentSpeech ? loadedEnglishReader : nil
    }

    /// Ist das englische Lippenlese-Modell in der App enthalten?
    var englishLipModelBundled: Bool { EnglishLipReader.isAvailable(in: .main) }
    @ObservationIgnored private var loadedEnglishReader: EnglishLipReader?
    @ObservationIgnored private var englishReaderLoad: Task<EnglishLipReader?, Never>?

    /// Richtet Lippenlesen ein und lädt das Lippenlese-Netz bei Bedarf (einmalig, ~1–3 s) –
    /// für freies Englisch und als Merkmalsgeber für angelernte Sätze.
    /// - Returns: ob freies Lippenlesen bereit ist.
    @discardableResult
    func prepareFreeReading() async -> Bool {
        configureLipServer()
        if Prefs.freeReading == .english || Prefs.silentSpeech, englishLipModelBundled, loadedEnglishReader == nil {
            let task = englishReaderLoad ?? Task.detached(priority: .userInitiated) { EnglishLipReader(bundle: .main) }
            englishReaderLoad = task
            loadedEnglishReader = await task.value
            if loadedEnglishReader == nil { englishReaderLoad = nil }
            // GPU-Programme einmal vorab übersetzen – sonst dauert der erste echte Versuch ~20 s
            if let r = loadedEnglishReader {
                let full = Prefs.freeReading == .english
                Task.detached(priority: .utility) { r.warmUp(decoder: full) }
            }
            configureLipServer()
        }
        return silent.readsFreeText
    }

    /// Einmal von den Lippen lesen und den erkannten Satz wie gesprochen ausführen.
    func readLips() {
        guard !isBusy else { return }
        SpeechOutput.shared.stop()
        silent.strictness = Prefs.silentStrictness
        Task {
            isListening = true
            SwarmSignal.shared.mode = .listening
            status = "Lese von deinen Lippen …"
            // Mundbewegung lässt den Schwarm pulsieren
            let pulse = Task { @MainActor in
                while !Task.isCancelled {
                    SwarmSignal.shared.level = max(SwarmSignal.shared.level, silent.level)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            defer { pulse.cancel(); isListening = false; status = "" }
            do {
                if (Prefs.freeReading == .english && silent.englishReader == nil) || (englishLipModelBundled && silent.encoder == nil) {
                    status = "Lade Lippenlese-Modell …"
                    await prepareFreeReading()
                    status = "Lese von deinen Lippen …"
                }
                if silent.englishReader != nil { status = "Lese von deinen Lippen … (Englisch)" }
                else if silent.server != nil { status = "Lese von deinen Lippen … (freier Text)" }
                let reading = try await silent.read()
                pulse.cancel()
                guard let text = reading.best, !text.isEmpty else {
                    SwarmSignal.shared.mode = .idle
                    lines.append(.init(role: .system, text: "Nicht erkannt – sprich den Satz noch einmal deutlich."))
                    return
                }
                // Knapp erkannt oder frei gelesen → lieber nachfragen als das Falsche tun. Antwort per Kopf, ohne Hände.
                if !reading.isCertain {
                    partial = text
                    status = "Meintest du „\(text)“? Nicken = ja · Kopfschütteln = nein"
                    let answer = await silent.listener.awaitNod(timeout: 6)
                    status = ""
                    partial = ""
                    guard answer == true else {
                        SwarmSignal.shared.mode = .idle
                        lines.append(.init(role: .system, text: answer == false ? "Verworfen – sprich den Satz noch einmal."
                                                                                : "Keine Bestätigung – „\(text)“ nicht ausgeführt."))
                        return
                    }
                }
                isListening = false
                status = ""
                partial = text
                await send(text)
                fadeOutHeard(text)
            } catch {
                SwarmSignal.shared.mode = .idle
                if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
            }
        }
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
