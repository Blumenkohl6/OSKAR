import Foundation

struct Briefing: Codable, Sendable {
    let briefing: String
    let language: String
    let song_query: String
    let song_reason: String
}

/// Erzeugt das Morning Briefing: erster Termin, Zeit bis dahin, Wetter + Kleidung,
/// Erinnerungen – und wählt einen zum Tag passenden Song.
@MainActor
enum BriefingService {
    /// „in 40 Minuten“, „in einer Stunde“, „in 2 Stunden und 10 Minuten“ (gerundet auf 5 Minuten ab einer Stunde).
    static func relative(_ minutes: Int) -> String {
        if minutes <= 0 { return "jetzt gleich" }
        if minutes < 60 { return "in \(minutes) Minuten" }
        let rounded = Int((Double(minutes) / 5).rounded()) * 5
        let h = rounded / 60, m = rounded % 60
        let hours = h == 1 ? "einer Stunde" : "\(h) Stunden"
        return m == 0 ? "in \(hours)" : "in \(hours) und \(m) Minuten"
    }

    /// Entfernt aus Termintiteln, was man nicht vorlesen will: Links, IDs, lange Nummern, Codes.
    static func spokenTitle(_ raw: String) -> String {
        var t = raw
        let rules: [String] = [
            #"https?://\S+"#,                                              // Links
            #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F-]{9,}\b"#,          // UUIDs
            #"(?i)\b(?:id|ref|nr|no|ticket|meeting-id|kennung)\s*[:#.]?\s*[\w-]*\d[\w-]*"#, // „ID: 4711“, „Nr. 12“
            #"#\s?[\w-]*\d[\w-]*"#,                                        // „#12345“
            #"\b(?=[\w-]*\d)(?=[\w-]*[A-Za-z])[\w-]{8,}\b"#,               // Codes aus Buchstaben+Ziffern, z. B. „X7F3K9Q2“
            #"\b\d{4,}\b"#,                                                  // lange Zahlen
            #"[\(\[\{]\s*[^\p{L}]*\s*[\)\]\}]"#,                          // nun leere Klammern
        ]
        for r in rules { t = t.replacingOccurrences(of: r, with: " ", options: .regularExpression) }
        t = t.replacingOccurrences(of: #"\s*[-–|/:,]+\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*[-–|/:,]+\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? raw : t
    }

    /// Entfernt Sätze, die Termine, Erinnerungen oder eine Losfahrzeit nennen, die es laut den Daten nicht gibt.
    /// Schutz gegen Halluzinationen – vor allem des kleinen lokalen Modells.
    static func ground(_ text: String, events: [String], reminders: [String], canLeave: Bool) -> String {
        func words(_ s: String) -> Set<String> {
            let stop: Set<String> = ["termin", "der", "die", "das", "und", "mit", "bei", "für", "von", "zum", "zur", "the", "and"]
            return Set(s.lowercased().components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count >= 3 && !stop.contains($0) })
        }
        let eventWords = events.map(words)
        let reminderWords = reminders.map(words)
        let negation = #"(?i)\b(kein\w*|nichts|frei|no|nothing)\b"#
        let eventCue = #"(?i)\b(termin\w*|meeting\w*|vorlesung\w*|besprechung\w*|sitzung\w*|seminar\w*|call|treffen|verabredung\w*|appointment\w*|zahnarzt\w*|arzt\w*|praxis)\b|\bin\s+(\d+|\p{L}+)\s+(minuten|stunden?|minutes|hours?)\b"#
        let reminderCue = #"(?i)erinner|reminder"#
        let leaveCue = #"(?i)auf den weg|losfahr|losgehen|aufbrechen|leave"#

        func has(_ s: String, _ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
        func mentionsAny(_ s: String, _ sets: [Set<String>]) -> Bool {
            let w = words(s)
            // Titel ohne prüfbare Wörter (z. B. nur „Termin“) gelten als erwähnt
            return sets.contains { $0.isEmpty || !$0.isDisjoint(with: w) }
        }

        // In Sätze teilen (Emotions-Tags bleiben am Satz)
        let sentences = text.replacingOccurrences(of: #"([.!?])\s+"#, with: "$1\u{1E}", options: .regularExpression)
            .components(separatedBy: "\u{1E}")
        var kept: [String] = []
        for s in sentences {
            let plain = EmotionText(s).plain
            var ok = true
            if has(plain, leaveCue) && !canLeave { ok = false }
            if has(plain, eventCue) && !has(plain, negation) && !has(plain, leaveCue) {
                ok = ok && !events.isEmpty && mentionsAny(plain, eventWords)
            }
            if has(plain, reminderCue) && !has(plain, negation) {
                ok = ok && !reminders.isEmpty && mentionsAny(plain, reminderWords)
            }
            if ok { kept.append(s) } else { SpotifyService.log("Faktencheck entfernt: \(plain)") }
        }
        let result = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? text : result
    }

    /// Reihenfolge der Abschnitte – nur die eingeschalteten.
    static func order(music: BriefingMusic) -> String {
        let use = Prefs.briefingIncludes
        var parts = ["kurzer Gruß"]
        if use(.events) { parts.append("erster Termin und in wie viel Zeit er beginnt" + (use(.travel) ? " (mit Losfahrhinweis, falls bekannt)" : "")) }
        if use(.weather) { parts.append("Wetter mit konkreter Kleidungsempfehlung") }
        if use(.reminders) { parts.append("wichtige Erinnerungen") }
        if use(.outro) { parts.append("ein kurzer motivierender Abschluss") }
        var skip: [String] = []
        if !use(.events) { skip.append("Termine") }
        if !use(.weather) { skip.append("Wetter und Kleidung") }
        if !use(.reminders) { skip.append("Erinnerungen") }
        if !use(.travel) { skip.append("Losfahrzeiten") }
        return "Reihenfolge: " + parts.joined(separator: ", ") + "."
            + (skip.isEmpty ? "" : " Erwähne NICHT: " + skip.joined(separator: ", ") + " – der Nutzer möchte das nicht hören.")
    }

    static let songRules = """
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

    /// Gesammelte Fakten für Briefing und Radioshow.
    struct Gathered {
        var facts: [String]
        var eventTitles: [String]
        var reminderTitles: [String]
        var canLeave: Bool
    }

    /// Sammelt Termine, Wetter, Erinnerungen, Anlässe (nur die eingeschalteten Inhalte).
    static func gather(now: Date = Date()) async -> Gathered {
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
        // Abgewählte Inhalte gar nicht erst ans Modell geben – was es nicht kennt, kann es nicht erwähnen
        let use = Prefs.briefingIncludes
        let events = use(.events) ? await eventsTask.filter { !$0.allDay } : []
        let allDay = use(.events) ? await eventsTask.filter(\.allDay) : []
        let reminders = use(.reminders) ? await remindersTask : []
        let weather = use(.weather) ? await weatherTask : nil
        let music = Prefs.briefingMusic

        var travel: Int?
        if use(.travel), let first = events.first, let place = first.location, let location {
            travel = await TravelService.travelMinutes(to: place, from: location)
        }

        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        var facts = ["Jetzt: \(f.string(from: now))", "Jahreszeit: \(DayContext.season(now))"]
        let occasions = DayContext.occasions(now)
        if use(.occasion) || music == .auto {
            facts.append(occasions.isEmpty ? "Besonderer Anlass heute: keiner" : "Besonderer Anlass heute: " + occasions.joined(separator: ", "))
        }
        if let mood = DayContext.weekdayMood(now) { facts.append("Wochentag: \(mood)") }
        if !Prefs.userName.isEmpty { facts.append("Name: \(Prefs.userName)") }
        if let first = events.first {
            let mins = Int(first.start.timeIntervalSince(now) / 60)
            facts.append("Erster Termin: „\(spokenTitle(first.title))“ \(relative(mins))\(first.location.map { ", Ort: \($0)" } ?? "")")
            if let travel {
                let leaveIn = mins - travel - 5
                facts.append(leaveIn > 0 ? "Losfahren in etwa \(leaveIn) Minuten" : "Losfahren: am besten sofort")
            }
            if events.count > 1 { facts.append("Weitere Termine heute: " + events.dropFirst().prefix(4).map { "„\(spokenTitle($0.title))“ \(relative(Int($0.start.timeIntervalSince(now) / 60)))" }.joined(separator: "; ")) }
        } else if use(.events) {
            facts.append("Heute keine festen Termine.")
        }
        if !allDay.isEmpty { facts.append("Ganztägig: " + allDay.map(\.title).joined(separator: ", ")) }
        if let w = weather {
            facts.append("Wetter: jetzt \(Int(w.temperatureNow))°C (gefühlt \(Int(w.feelsLike))°C), \(w.conditionNow), Wind \(Int(w.windKmh)) km/h. Heute \(Int(w.tempMin)) bis \(Int(w.tempMax))°C, Regenwahrscheinlichkeit bis \(w.precipitationChanceMax)%, UV max \(w.uvIndexMax).")
            facts.append("Verlauf: " + w.nextHours.prefix(10).joined(separator: " | "))
        } else if use(.weather) {
            facts.append("Wetter: nicht verfügbar.")
        }
        if !reminders.isEmpty { facts.append("Erinnerungen heute: " + reminders.prefix(6).map(\.title).joined(separator: "; ")) }
        let recent = Prefs.recentSongs
        if music == .auto, !recent.isEmpty { facts.append("Zuletzt gespielte Weck-Songs (nicht wiederholen): " + recent.joined(separator: "; ")) }

        if use(.news) {
            let news = await NewsService.headlines()
            facts.append(news.isEmpty ? "Nachrichten: nicht verfügbar." : "Schlagzeilen (\(NewsService.sourceName)): " + news.prefix(5).joined(separator: " | "))
        }
        return Gathered(facts: facts,
                        eventTitles: events.map { spokenTitle($0.title) } + allDay.map { spokenTitle($0.title) },
                        reminderTitles: reminders.map(\.title), canLeave: travel != nil)
    }

    static func generate(now: Date = Date()) async throws -> Briefing {
        let g = await gather(now: now)
        let use = Prefs.briefingIncludes
        let music = Prefs.briefingMusic
        let facts = g.facts
        let system = """
        Du bist OSKAR und weckst den Nutzer mit einem kurzen gesprochenen Morgenbriefing (Morning Briefing).
        WICHTIGSTE REGEL: Verwende ausschließlich die Fakten aus der Nutzernachricht. Erfinde nichts – keine Termine, \
        Erinnerungen, Orte, Personen, Zeitangaben oder Wetterwerte, die dort nicht stehen. Steht dort „Heute keine festen \
        Termine“, erwähne keinen Termin (höchstens, dass heute nichts ansteht). Fehlt eine Angabe, lass das Thema weg.
        Das Briefing wird vorgelesen: warm, wach machend, natürlich gesprochen, maximal 65 Wörter, \
        keine Aufzählungszeichen, keine Emojis, Uhrzeiten so wie man sie spricht.
        \(order(music: music))
        Sag beim Termin immer, was für ein Termin es ist – mit seinem Titel aus den Fakten, nie nur „dein erster Termin“.
        Lass Teile des Titels weg, die man nicht sinnvoll sprechen kann (IDs, Nummern, Codes, Links, Kürzel ohne Bedeutung).
        Termine nur relativ nennen, genau mit der Zeitspanne aus den Fakten (Form: „<Titel> in <Zeitspanne>“), nie mit Uhrzeit.
        Nenne NICHT das Datum, den Wochentag oder die aktuelle Uhrzeit – das weiß der Nutzer selbst; diese Angaben \
        dienen nur dir zur Einordnung (Anlass, Song). Ist eine Losfahrzeit bekannt, sag sie nur relativ in einem \
        kurzen Satz mit genau der Minutenzahl aus den Fakten (Form: „Mach dich in etwa <Minuten> auf den Weg.“) – \
        keine Fahrzeit und keine Abfahrtsuhrzeit.
        Sprache: \(Prefs.language.hasPrefix("en") ? "Englisch" : "Deutsch").
        \(Prefs.briefingFormat == .radio ? "Du sprichst wie ein Radiomoderator über den bereits laufenden Song. \(music == .none ? "" : "Nenne am Ende kurz den Song, der gerade läuft – mit Titel und Künstler wie in song_query.")" : "")
        \(use(.occasion) ? "Ist heute ein besonderer Anlass, erwähne ihn kurz im Briefing." : "Erwähne keine Anlässe oder Feiertage.")
        Sprich nur über die Fakten – nichts aus früheren Gesprächen, Notizen, Wünschen oder Aufgaben.
        \(Prefs.personality.promptBlock)
        Im Briefing-Text darfst du Emotions-Tags setzen (zählen nicht als Wörter). \(Emotion.promptHint)

        \(music == .auto ? "" : "Es wird kein Song ausgewählt: song_query und song_reason leer lassen. Erwähne keine Musik.")
        \(music == .auto ? songRules : "")
        """
        let factText = facts.joined(separator: "\n")
        let eventTitles = g.eventTitles
        let reminderTitles = g.reminderTitles
        var lastError: Error?
        for backend in try Assistant.plan() {
            do {
                var b: Briefing
                switch backend {
                case .claude: b = try await viaClaude(system: system, facts: factText)
                case .kit: b = try await KitToolboxAgent.briefing(system: system, facts: factText)
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    #if canImport(FoundationModels)
                    b = try await LocalAgent.briefing(system: system, facts: factText)
                    #else
                    continue
                    #endif
                }
                // Faktencheck: Sätze über Termine/Erinnerungen, die nicht in den Daten stehen, fliegen raus
                let checked = ground(b.briefing, events: eventTitles, reminders: reminderTitles, canLeave: g.canLeave)
                if checked != b.briefing { SpotifyService.log("Briefing-Faktencheck (\(backend.rawValue)) hat Erfundenes entfernt") }
                b = Briefing(briefing: checked, language: b.language, song_query: b.song_query, song_reason: b.song_reason)
                return b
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
