import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Verfügbarkeit des Apple-Intelligence-Modells auf diesem Gerät (ohne Verfügbarkeits-Gating im Aufrufer).
enum LocalModel {
    struct Status { let available: Bool; let reason: String }

    static var status: Status {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return Status(available: true, reason: "Apple Intelligence bereit (auf dem Gerät)")
            case .unavailable(.deviceNotEligible):
                return Status(available: false, reason: "Dieses Gerät unterstützt Apple Intelligence nicht (ab iPhone 15 Pro, iPad/Mac mit M-Chip).")
            case .unavailable(.appleIntelligenceNotEnabled):
                return Status(available: false, reason: "Apple Intelligence ist ausgeschaltet – in den Einstellungen unter „Apple Intelligence & Siri“ aktivieren.")
            case .unavailable(.modelNotReady):
                return Status(available: false, reason: "Das Apple-Intelligence-Modell wird noch geladen. Bitte später erneut versuchen.")
            case .unavailable:
                return Status(available: false, reason: "Apple Intelligence ist nicht verfügbar.")
            }
        }
        #endif
        return Status(available: false, reason: "Lokales Modell braucht iOS 26 / macOS 26 mit Apple Intelligence.")
    }
}

#if canImport(FoundationModels)

/// OSKAR mit Apples On-Device-Modell (Foundation Models, ~3 Mrd. Parameter).
/// Läuft komplett offline und kostenlos. Grenzen: kleines Kontextfenster (~4k Tokens),
/// keine Bilder (also keine Mac-Bildschirmsteuerung) und schwächeres Planen als Claude.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
final class LocalAgent {
    static var onStatus: ((String) -> Void)?
    private var session: LanguageModelSession?
    private var sessionPersona = -1

    private static var instructions: String {
        let name = Prefs.userName.isEmpty ? "" : " Der Nutzer heißt \(Prefs.userName)."
        return """
        Du bist OSKAR, ein persönlicher Assistent für Termine, Aufgaben, Wetter und Musik.\(name)
        Deine Antworten werden vorgelesen: natürlich gesprochen, ohne Markdown, Listen, Emojis oder Abkürzungen; \
        Daten und Uhrzeiten so, wie man sie sagt.
        Antworte in der Sprache des Nutzers. Nutze deine Werkzeuge, statt zu raten. \
        Erfinde nie Termine, Erinnerungen, Wetter oder Fakten – nur was Werkzeuge liefern oder der Nutzer sagt. \
        Für aktuelle Infos aus dem Internet oder Aufgaben auf Webseiten nutze das Werkzeug browser \
        (Cookie-Banner: immer ablehnen bzw. nur notwendige). \
        Gesuchte Orte nach dem Antworten mit show_places auf der Karte zeigen, bei „bring mich hin“ navigate. \
        \(AppAction.promptLine) \
        Sag nicht vorschnell, dass etwas nicht geht – such mit deinen Werkzeugen eine Lösung. \
        Fehlt Wesentliches (woran erinnert werden soll, worum es beim Termin geht), frag erst nach, statt etwas anzulegen. \
        Datumsangaben für Werkzeuge im Format yyyy-MM-dd'T'HH:mm in lokaler Zeit.
        \(Prefs.personaPrompt(limit: 1200))
        \(Emotion.silentHint)
        \(Emotion.promptHint)
        """
    }

    private func makeSession() -> LanguageModelSession {
        var tools: [any Tool] = [CalendarTool(), CreateEventTool(), RemindersTool(), CreateReminderTool(), EditReminderTool(),
                                 WeatherTool(), TravelTool(), MusicTool(), MusicControlTool(), RememberTool(), ForgetTool(), AlarmTool(), BrowserTool(), PlacesTool(), ShowPlacesTool(), NavigateTool(), OpenAppTool()]
        #if os(macOS)
        tools.append(SituationReminderTool())
        tools.append(RewindAgentTool())
        tools.append(SendMessageAgentTool())
        #endif
        let s = LanguageModelSession(tools: tools, instructions: Self.instructions)
        sessionPersona = Prefs.personaVersion
        s.prewarm()
        return s
    }

    func prewarm() { if session == nil { session = makeSession() } }
    func reset() { session = nil }

    func ask(_ text: String) async throws -> String {
        let prompt = "[Jetzt: \(Self.now()); \(DayContext.line())]\n\(text)"
        // Persönlichkeit oder Kontext geändert → Sitzung mit neuen Anweisungen aufsetzen
        if sessionPersona != Prefs.personaVersion { session = nil }
        let s = session ?? makeSession()
        session = s
        do {
            return try await s.respond(to: prompt).content
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            // Kontext voll → frische Sitzung, Anfrage einmal wiederholen.
            let fresh = makeSession()
            session = fresh
            return try await fresh.respond(to: prompt).content
        }
    }

    static func now() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Prefs.language)
        f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        return f.string(from: Date())
    }

    // MARK: - Briefing

    @Generable
    struct LocalBriefing {
        @Guide(description: "Das gesprochene Morgenbriefing, höchstens 90 Wörter")
        var briefing: String
        @Guide(description: "Spotify-Suchbegriff für den Weck-Song: Titel und Künstler")
        var songQuery: String
        @Guide(description: "Ein kurzer Satz, warum dieser Song heute passt")
        var songReason: String
    }

    static func briefing(system: String, facts: String) async throws -> Briefing {
        let s = LanguageModelSession(instructions: system)
        // Niedrige Temperatur: am Faktenmaterial bleiben statt auszuschmücken
        let r = try await s.respond(to: facts, generating: LocalBriefing.self, options: GenerationOptions(temperature: 0.2))
        let b = r.content
        return Briefing(briefing: b.briefing, language: Prefs.language.hasPrefix("en") ? "en" : "de",
                        song_query: b.songQuery, song_reason: b.songReason)
    }
}

// MARK: - Werkzeuge (dünne Hüllen um ToolBox, damit Claude und lokales Modell dieselbe Logik nutzen)

@available(iOS 26.0, macOS 26.0, *)
private func runTool(_ name: String, _ input: JSON) async -> String {
    await MainActor.run { LocalAgent.onStatus?(ToolBox.statusText(for: name)) }
    let out = await ToolBox.run(name, input: input)
    let text = out.content.string ?? out.content.prettyString
    // Kleines Kontextfenster: Ergebnisse knapp halten.
    let limit = name == "browser" ? 3000 : 1500 // Webseiten brauchen etwas mehr Platz
    let clipped = text.count > limit ? String(text.prefix(limit)) + " …" : text
    return out.isError ? "Fehler: \(clipped)" : clipped
}

@available(iOS 26.0, macOS 26.0, *)
struct CalendarTool: Tool {
    let name = "get_calendar_events"
    let description = "Liest Termine des Nutzers in einem Zeitraum."
    @Generable struct Arguments {
        @Guide(description: "Beginn, yyyy-MM-dd'T'HH:mm") var from: String
        @Guide(description: "Ende, yyyy-MM-dd'T'HH:mm") var to: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["from": .string(a.from), "to": .string(a.to)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct CreateEventTool: Tool {
    let name = "create_calendar_event"
    let description = "Legt einen Termin im Kalender an."
    @Generable struct Arguments {
        @Guide(description: "Titel") var title: String
        @Guide(description: "Beginn, yyyy-MM-dd'T'HH:mm") var start: String
        @Guide(description: "Ende, yyyy-MM-dd'T'HH:mm") var end: String
        @Guide(description: "Ort, leer wenn unbekannt") var location: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["title": .string(a.title), "start": .string(a.start), "end": .string(a.end)]
        if !a.location.isEmpty { input["location"] = .string(a.location) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct RemindersTool: Tool {
    let name = "get_reminders"
    let description = "Liest offene Erinnerungen und Aufgaben."
    @Generable struct Arguments {
        @Guide(description: "Nur fällig bis zu diesem Zeitpunkt (yyyy-MM-dd'T'HH:mm), leer für alle") var dueBefore: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, a.dueBefore.isEmpty ? [:] : ["due_before": .string(a.dueBefore)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct CreateReminderTool: Tool {
    let name = "create_reminder"
    let description = "Erstellt eine Erinnerung, optional mit Fälligkeit."
    @Generable struct Arguments {
        @Guide(description: "Text der Erinnerung") var title: String
        @Guide(description: "Fälligkeit yyyy-MM-dd'T'HH:mm, leer wenn keine") var due: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["title": .string(a.title)]
        if !a.due.isEmpty { input["due"] = .string(a.due) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct EditReminderTool: Tool {
    let name = "edit_reminder"
    let description = "Ändert eine bestehende Erinnerung: umbenennen, verschieben, abhaken oder löschen."
    @Generable struct Arguments {
        @Guide(description: "Titel oder eindeutiger Teil der Erinnerung") var match: String
        @Guide(description: "rename, reschedule, complete oder delete") var action: String
        @Guide(description: "Neuer Titel bei rename, sonst leer") var newTitle: String
        @Guide(description: "Neue Fälligkeit yyyy-MM-dd'T'HH:mm bei reschedule, sonst leer") var due: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["match": .string(a.match), "action": .string(a.action)]
        if !a.newTitle.isEmpty { input["new_title"] = .string(a.newTitle) }
        if !a.due.isEmpty { input["due"] = .string(a.due) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct WeatherTool: Tool {
    let name = "get_weather"
    let description = "Aktuelles Wetter und Vorhersage für heute am Standort des Nutzers."
    @Generable struct Arguments {
        @Guide(description: "Immer 'heute'") var day: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, [:]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct TravelTool: Tool {
    let name = "get_travel_time"
    let description = "Autofahrzeit in Minuten vom Standort zu einer Adresse."
    @Generable struct Arguments {
        @Guide(description: "Zieladresse oder Ortsname") var destination: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["destination": .string(a.destination)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct MusicControlTool: Tool {
    let name = "music_control"
    let description = "Steuert die laufende Spotify-Wiedergabe: pausieren, fortsetzen, nächster/vorheriger Song, Lautstärke."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["pause", "resume", "next", "previous", "volume"])) var action: String
        @Guide(description: "Nur bei volume: Lautstärke 0 bis 100, sonst -1") var volume: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["action": .string(a.action), "volume": .int(a.volume)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct RememberTool: Tool {
    let name = "remember_fact"
    let description = "Merkt sich dauerhaft etwas über den Nutzer (Menschen, Arbeit, Vorlieben, Gewohnheiten). Nicht für einmalige Termine."
    @Generable struct Arguments {
        @Guide(description: "Kurzer Satz aus Sicht des Nutzers, z. B. 'Ich bin Vegetarier'") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct SituationReminderTool: Tool {
    let name = "situation_reminder"
    let description = "Erinnert in einer Situation statt zu einer Uhrzeit: wenn eine App vorne ist (optional mit Wörtern im Fenstertitel, z. B. Termius + InvoiceFlow), wenn ein Termin beginnt, im WLAN X oder wenn der Nutzer wieder am Mac ist."
    @Generable struct Arguments {
        @Guide(description: "Woran erinnert wird, kurz") var text: String
        @Guide(description: "app, meeting, wifi oder back") var when: String
        @Guide(description: "Bei app: App-Name, sonst leer") var app: String
        @Guide(description: "Kommagetrennte Wörter im Fenstertitel, Termin oder WLAN-Namen, sonst leer") var words: String
        @Guide(description: "Wie oft: 1 = einmalig, z. B. 3 = die nächsten 3 Male, 0 = jedes Mal") var times: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text), "when": .string(a.when), "app": .string(a.app), "words": .string(a.words), "times": .int(a.times)])
    }
}

#if os(macOS)
@available(macOS 26.0, *)
struct RewindAgentTool: Tool {
    let name = "rewind"
    let description = "Gedächtnis des Macs: sucht in dem, was früher auf dem Bildschirm war (Text, Fenster, Apps), zeigt was zu einer Zeit offen war, fasst einen Zeitraum zusammen oder wandelt die letzten Sekunden Ton in Text."
    @Generable struct Arguments {
        @Guide(description: "search, at, summary oder audio") var action: String
        @Guide(description: "Bei search: Suchwörter, sonst leer") var query: String
        @Guide(description: "Bei at: Zeitpunkt ISO 8601 lokal, z. B. 2026-12-10T15:00; bei summary: Beginn; sonst leer") var time: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action), "query": .string(a.query)]
        if !a.time.isEmpty { input[a.action == "summary" ? "from" : "time"] = .string(a.time) }
        return await runTool(name, .object(input))
    }
}
#endif

#if os(macOS)
@available(iOS 26.0, macOS 26.0, *)
struct SendMessageAgentTool: Tool {
    let name = "send_message"
    let description = "Schickt eine WhatsApp- oder iMessage-Nachricht an eine Person aus den Kontakten. Du KANNST Nachrichten schicken – benutze dafür immer dieses Werkzeug. Der Nutzer gibt vorher im Freigabe-Fenster sein OK."
    @Generable struct Arguments {
        @Guide(description: "Name des Empfängers, z. B. Clemens") var to: String
        @Guide(description: "Die Nachricht, so wie der Nutzer sie schicken würde") var text: String
        @Guide(description: "whatsapp oder imessage") var app: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, .object(["to": .string(a.to), "text": .string(a.text), "app": .string(a.app.isEmpty ? "whatsapp" : a.app)]))
    }
}
#endif

@available(iOS 26.0, macOS 26.0, *)
struct PlacesTool: Tool {
    let name = "find_places"
    let description = "Sucht Orte in der Nähe (Restaurants, Geschäfte …), nach Entfernung sortiert."
    @Generable struct Arguments {
        @Guide(description: "Was gesucht wird, z. B. Pizzeria") var query: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, ["query": .string(a.query)]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct ShowPlacesTool: Tool {
    let name = "show_places"
    let description = "Zeigt passende Orte aus find_places zusätzlich auf der Karte an."
    @Generable struct Arguments {
        @Guide(description: "Nummern aus find_places, z. B. '1, 3', leer für alle") var numbers: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, ["numbers": .string(a.numbers)]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct NavigateTool: Tool {
    let name = "navigate"
    let description = "Startet die Navigation (Google Maps oder Apple Karten) zu einer Nummer aus find_places, einem Ort oder einer Adresse."
    @Generable struct Arguments {
        @Guide(description: "Nummer aus find_places, Ortsname oder Adresse") var destination: String
        @Guide(description: "Fortbewegung", .anyOf(["driving", "walking", "transit", "bicycling"])) var mode: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["destination": .string(a.destination), "mode": .string(a.mode)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct OpenAppTool: Tool {
    let name = "open_app"
    let description = "Öffnet eine App (WhatsApp, YouTube, Google Maps, Telefon, Mail …), optional mit Text/Suche."
    @Generable struct Arguments {
        @Guide(description: "Name der App") var app: String
        @Guide(description: "Suchbegriff, Nachricht oder Nummer, sonst leer") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["app": .string(a.app)]
        if !a.text.isEmpty { input["text"] = .string(a.text) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct BrowserTool: Tool {
    let name = "browser"
    let description = "Eigener Webbrowser: im Internet suchen, Seiten öffnen, lesen, Elemente anklicken, Felder ausfüllen."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["search", "open", "read", "click", "type", "back", "show"])) var action: String
        @Guide(description: "Bei search: Suchbegriff; bei open: Adresse; sonst leer") var value: String
        @Guide(description: "Bei click/type: Element-Nummer aus der Seitenbeschreibung, sonst leer") var target: String
        @Guide(description: "Bei type: einzutragender Text, sonst leer") var text: String
        @Guide(description: "Bei type: danach abschicken") var submit: Bool
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action), "submit": .bool(a.submit)]
        if !a.value.isEmpty { input[a.action == "open" ? "url" : "query"] = .string(a.value) }
        if !a.target.isEmpty { input["target"] = .string(a.target) }
        if !a.text.isEmpty { input["text"] = .string(a.text) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct AlarmTool: Tool {
    let name = "manage_alarms"
    let description = "Wecker auflisten, stellen, ändern, ein-/ausschalten, löschen, SafeWake an/aus, Morning Briefing an/aus, Nachwecker stoppen."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["list", "set", "change", "enable", "disable", "delete", "safewake_on", "safewake_off", "briefing_on", "briefing_off", "stop_followups"])) var action: String
        @Guide(description: "Uhrzeit HH:mm, leer wenn unbekannt") var time: String
        @Guide(description: "Nur wenn der Nutzer ausdrücklich eine Wiederholung nennt: täglich, werktags, wochenende oder Tage wie 'mo,fr'. Sonst leer.") var repeatRule: String
        @Guide(description: "Bei einmalig: heute, morgen oder yyyy-MM-dd, sonst leer") var date: String
        @Guide(description: "Nur bei change: neue Uhrzeit HH:mm, sonst leer") var newTime: String
        @Guide(description: "Bezeichnung/Beschreibung des Weckers (bei set oder change), '-' zum Entfernen, sonst leer") var label: String
        @Guide(description: "Bei set/change: 'ja' nur wenn danach Morning Briefing mit Musik laufen soll (z. B. 'weck mich'), 'nein' sonst, leer bei change ohne Briefing-Wunsch") var briefing: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action)]
        if !a.time.isEmpty { input["time"] = .string(a.time) }
        if !a.repeatRule.isEmpty { input["repeat"] = .string(a.repeatRule) }
        if !a.date.isEmpty { input["date"] = .string(a.date) }
        if !a.newTime.isEmpty { input["new_time"] = .string(a.newTime) }
        if !a.label.isEmpty { input["label"] = .string(a.label) }
        if !a.briefing.isEmpty { input["briefing"] = .string(a.briefing) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct ForgetTool: Tool {
    let name = "forget_fact"
    let description = "Löscht eine gemerkte Notiz über den Nutzer."
    @Generable struct Arguments {
        @Guide(description: "Worum es ging, z. B. 'Vegetarier'") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct MusicTool: Tool {
    let name = "play_music"
    let description = "Spielt einen Song, Künstler oder eine Playlist in Spotify."
    @Generable struct Arguments {
        @Guide(description: "Suchbegriff, z. B. Titel und Künstler") var query: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["query": .string(a.query)])
    }
}

#endif
