import Foundation

struct Briefing: Codable, Sendable {
    let briefing: String
    let language: String
    let song_query: String
    let song_reason: String
}

/// Erzeugt das SafeWake-Morgenbriefing: erster Termin, Zeit bis dahin, Wetter + Kleidung,
/// Erinnerungen – und wählt einen zum Tag passenden Song.
@MainActor
enum BriefingService {
    static func generate(now: Date = Date()) async throws -> Briefing {
        let cal = Calendar.current
        let endOfDay = cal.date(bySettingHour: 23, minute: 59, second: 0, of: now)!
        let location = await LocationService.shared.current()

        async let eventsTask = (try? CalendarService.shared.events(from: now, to: endOfDay)) ?? []
        // Nur Erinnerungen, die für heute geplant sind – keine überfälligen von früheren Tagen, keine ohne Datum
        let startOfDay = cal.startOfDay(for: now)
        async let remindersTask = ((try? CalendarService.shared.openReminders(dueBefore: endOfDay, dueFrom: startOfDay)) ?? [])
            .filter { $0.due.map { cal.isDate($0, inSameDayAs: now) } ?? false }
        async let weatherTask: WeatherReport? = {
            guard let location else { return nil }
            return try? await WeatherService.report(for: location)
        }()
        let events = await eventsTask.filter { !$0.allDay }
        let allDay = await eventsTask.filter(\.allDay)
        let reminders = await remindersTask
        let weather = await weatherTask

        var travel: Int?
        if let first = events.first, let place = first.location, let location {
            travel = await TravelService.travelMinutes(to: place, from: location)
        }

        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        var facts = ["Jetzt: \(f.string(from: now))", "Jahreszeit: \(DayContext.season(now))"]
        let occasions = DayContext.occasions(now)
        facts.append(occasions.isEmpty ? "Besonderer Anlass heute: keiner" : "Besonderer Anlass heute: " + occasions.joined(separator: ", "))
        if let mood = DayContext.weekdayMood(now) { facts.append("Wochentag: \(mood)") }
        if !Prefs.userName.isEmpty { facts.append("Name: \(Prefs.userName)") }
        if let first = events.first {
            let mins = Int(first.start.timeIntervalSince(now) / 60)
            facts.append("Erster Termin: \(first.title) um \(time(first.start)) (in \(mins) Minuten)\(first.location.map { ", Ort: \($0)" } ?? "")")
            if let travel { facts.append("Fahrzeit dorthin: ca. \(travel) Minuten → losfahren spätestens \(time(first.start.addingTimeInterval(Double(-travel - 5) * 60)))") }
            if events.count > 1 { facts.append("Weitere Termine heute: " + events.dropFirst().prefix(4).map { "\($0.title) \(time($0.start))" }.joined(separator: "; ")) }
        } else {
            facts.append("Heute keine festen Termine.")
        }
        if !allDay.isEmpty { facts.append("Ganztägig: " + allDay.map(\.title).joined(separator: ", ")) }
        if let w = weather {
            facts.append("Wetter: jetzt \(Int(w.temperatureNow))°C (gefühlt \(Int(w.feelsLike))°C), \(w.conditionNow), Wind \(Int(w.windKmh)) km/h. Heute \(Int(w.tempMin)) bis \(Int(w.tempMax))°C, Regenwahrscheinlichkeit bis \(w.precipitationChanceMax)%, UV max \(w.uvIndexMax).")
            facts.append("Verlauf: " + w.nextHours.prefix(10).joined(separator: " | "))
        } else {
            facts.append("Wetter: nicht verfügbar.")
        }
        if !reminders.isEmpty { facts.append("Erinnerungen heute: " + reminders.prefix(6).map(\.title).joined(separator: "; ")) }
        let recent = Prefs.recentSongs
        if !recent.isEmpty { facts.append("Zuletzt gespielte Weck-Songs (nicht wiederholen): " + recent.joined(separator: "; ")) }

        let system = """
        Du bist OSKAR und weckst den Nutzer mit einem kurzen gesprochenen Morgenbriefing (SafeWake).
        Das Briefing wird vorgelesen: warm, wach machend, natürlich gesprochen, maximal 90 Wörter, \
        keine Aufzählungszeichen, keine Emojis, Uhrzeiten so wie man sie spricht.
        Reihenfolge: kurzer Gruß, erster Termin und wie viel Zeit bis dahin (inkl. Losfahrzeit, falls bekannt), \
        Wetter mit konkreter Kleidungsempfehlung, wichtige Erinnerungen, ein kurzer motivierender Abschluss.
        Sprache: \(Prefs.language.hasPrefix("en") ? "Englisch" : "Deutsch").
        Ist heute ein besonderer Anlass, erwähne ihn kurz im Briefing.
        Im Briefing-Text darfst du Emotions-Tags setzen (zählen nicht als Wörter). \(Emotion.promptHint)

        Wähle außerdem einen real existierenden, bekannten Song zum Aufwachen. Rangfolge:
        1. Besonderer Anlass heute hat Vorrang: Adventszeit, Nikolaus, Weihnachten → Weihnachtssong; \
        Ostern/Osterzeit → österlich oder frühlingshaft-fröhlich; Muttertag → Song über Mütter oder Dankbarkeit; \
        Vatertag → Song über Väter; Valentinstag → Liebeslied; Karneval → Karnevals- oder Partysong; \
        Halloween → schaurig-lustig; Silvester/Neujahr → Neuanfang und Feiern; Geburtstag → Geburtstagssong; \
        Tag der Deutschen Einheit → passender deutscher Song.
        2. Sonst die Jahreszeit: Frühling → leicht und aufblühend, Sommer → sonnig, Herbst → herbstlich und warm, \
        Winter → gemütlich und winterlich.
        3. Feinabstimmung nach Wetter, Wochentag (Freitag feierlich, Montag motivierend) und Tagesprogramm.
        Gib song_query als präzisen Spotify-Suchbegriff "Titel Künstler" an und begründe die Wahl in song_reason.
        """
        let factText = facts.joined(separator: "\n")
        var lastError: Error?
        for backend in try Assistant.plan() {
            do {
                switch backend {
                case .claude: return try await viaClaude(system: system, facts: factText)
                case .kit: return try await KitToolboxAgent.briefing(system: system, facts: factText)
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    #if canImport(FoundationModels)
                    return try await LocalAgent.briefing(system: system, facts: factText)
                    #endif
                }
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "OSKAR", code: 31, userInfo: [NSLocalizedDescriptionKey: "Kein Modell für das Briefing verfügbar."])
    }

    private static func viaClaude(system: String, facts: String) async throws -> Briefing {
        var client = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
        client.effort = "low" // einfache Aufgabe – schnell ist wichtiger, wenn der Wecker klingelt
        let schema: JSON = [
            "type": "object",
            "properties": [
                "briefing": ["type": "string"],
                "language": ["type": "string", "enum": ["de", "en"]],
                "song_query": ["type": "string"],
                "song_reason": ["type": "string"],
            ],
            "required": ["briefing", "language", "song_query", "song_reason"],
            "additionalProperties": false,
        ]
        let response = try await client.send(
            system: system,
            messages: [["role": "user", "content": .string(facts)]],
            outputSchema: schema, maxTokens: 4000)
        if response["stop_reason"]?.string == "refusal" {
            throw ClaudeClient.ClientError.refusal("Briefing konnte nicht erstellt werden.")
        }
        let text = ClaudeClient.text(of: response)
        return try JSONDecoder().decode(Briefing.self, from: Data(text.utf8))
    }

    private static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
