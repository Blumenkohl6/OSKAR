import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Ergebnis eines Tool-Aufrufs – entweder Text oder fertige Content-Blöcke (z. B. Screenshot).
struct ToolOutput {
    var content: JSON
    var isError = false
    static func text(_ s: String) -> ToolOutput { ToolOutput(content: .string(s)) }
    static func error(_ s: String) -> ToolOutput { ToolOutput(content: .string(s), isError: true) }
}

/// Alle Werkzeuge, die OSKAR nutzen kann, plus ihre Beschreibungen für Claude.
@MainActor
enum ToolBox {
    static var definitions: [JSON] {
        var tools: [JSON] = [
            tool("get_calendar_events", "Liest Termine aus allen Kalendern des Nutzers in einem Zeitraum.",
                 ["from": str("Beginn, lokale Zeit, Format yyyy-MM-dd'T'HH:mm"),
                  "to": str("Ende, lokale Zeit, Format yyyy-MM-dd'T'HH:mm")], required: ["from", "to"]),
            tool("create_calendar_event", "Legt einen neuen Termin im Standardkalender an.",
                 ["title": str("Titel"), "start": str("Beginn yyyy-MM-dd'T'HH:mm"), "end": str("Ende yyyy-MM-dd'T'HH:mm"),
                  "location": str("Ort (optional)"), "notes": str("Notizen (optional)")], required: ["title", "start", "end"]),
            tool("get_reminders", "Liest offene Erinnerungen/Aufgaben, optional nur die bis zu einem Datum fälligen.",
                 ["due_before": str("Optional, yyyy-MM-dd'T'HH:mm")], required: []),
            tool("create_reminder", "Erstellt eine Erinnerung, optional mit Fälligkeit und Alarm.",
                 ["title": str("Text der Erinnerung"), "due": str("Optional, yyyy-MM-dd'T'HH:mm")], required: ["title"]),
            tool("get_weather", "Aktuelles Wetter und Vorhersage für heute am Standort des Nutzers.", [:], required: []),
            tool("get_travel_time", "Geschätzte Autofahrzeit in Minuten vom aktuellen Standort zu einer Adresse.",
                 ["destination": str("Adresse oder Ortsname")], required: ["destination"]),
            tool("play_music", "Spielt einen Song, Künstler oder eine Playlist in der Spotify-App ab.",
                 ["query": str("Suchbegriff, z. B. 'Last Christmas Wham!'")], required: ["query"]),
            tool("music_control", "Steuert die laufende Spotify-Wiedergabe: pausieren, fortsetzen, nächster/vorheriger Song, Lautstärke.",
                 ["action": str("Eins von: pause, resume, next, previous, volume"),
                  "volume": num("Nur bei action=volume: Lautstärke 0–100")], required: ["action"]),
            tool("remember_fact", "Merkt sich dauerhaft etwas über den Nutzer (Menschen, Arbeit, Vorlieben, Gewohnheiten, Gesundheit). Nur für bleibende Fakten – einmalige Aufgaben mit Zeitpunkt sind Erinnerungen (create_reminder).",
                 ["text": str("Kurzer Satz aus Sicht des Nutzers, z. B. 'Ich bin Vegetarier' oder 'Meine Schwester heißt Anna'"),
                  "topic": str("Optional: alltag, arbeit, menschen, zuhause, vorlieben oder gesundheit")], required: ["text"]),
            tool("forget_fact", "Löscht eine gemerkte Notiz über den Nutzer.",
                 ["text": str("Worum es ging, z. B. 'Vegetarier'")], required: ["text"]),
            tool("manage_alarms", "Verwaltet OSKARs Wecker: auflisten, stellen, ein-/ausschalten, löschen, SafeWake an/aus, Morning Briefing an/aus, laufende Nachwecker stoppen. 'change' ändert einzeln nur die übergebenen Felder (Uhrzeit, Wiederholung, Datum, Bezeichnung, Briefing). Vor Änderungen ohne Uhrzeitangabe erst 'list'. Timer/Dauern rechnet die App selbst – nenne in der Antwort nur die Uhrzeit aus dem Werkzeug-Ergebnis.",
                 ["action": str("Eins von: list, set, change, enable, disable, delete, safewake_on, safewake_off, briefing_on, briefing_off, stop_followups"),
                  "time": str("Uhrzeit des Weckers HH:mm (bei set die neue Weckzeit, sonst zum Finden des Weckers)"),
                  "repeat": str("Optional: einmalig, täglich, werktags, wochenende oder Tage wie 'mo,mi,fr'"),
                  "date": str("Optional bei einmalig: yyyy-MM-dd, 'heute' oder 'morgen'"),
                  "label": str("Optional: Bezeichnung/Beschreibung (bei set oder change; '-' entfernt sie)"),
                  "new_time": str("Nur bei change: neue Uhrzeit HH:mm"),
                  "briefing": str("Optional bei set/change: 'ja', wenn nach dem Wecker Morning Briefing mit Musik laufen soll (z. B. bei 'weck mich'), sonst 'nein'. Im Zweifel 'nein'.")], required: ["action"]),
            tool("browser", "OSKARs eigener Webbrowser für Informationen aus dem Internet und Aufgaben auf Webseiten. Ablauf: 'search' (Websuche) oder 'open' (URL) → Ergebnis lesen → mit 'click'/'type' über die Element-Nummern [n] weiter. Kaufen, Bezahlen und Absenden bestätigt der Nutzer selbst in der App; Passwörter gibst du nie ein ('show' öffnet den Browser für den Nutzer).",
                 ["action": str("Eins von: search, open, read, click, type, back, show"),
                  "url": str("Bei open: Adresse"),
                  "query": str("Bei search: Suchbegriff"),
                  "target": str("Bei click/type: Element-Nummer aus der letzten Seitenbeschreibung (z. B. '7') oder sichtbarer Text"),
                  "text": str("Bei type: einzutragender Text"),
                  "submit": bool("Bei type: danach abschicken (Enter)")], required: ["action"]),
            tool("find_places", "Sucht Orte in der Nähe des Nutzers (Restaurants, Pizzeria, Apotheke, Tankstelle …), sortiert nach Entfernung, mit Adresse und Website.",
                 ["query": str("Was gesucht wird, z. B. 'Pizzeria' oder 'vegetarisches Restaurant'"),
                  "radius_km": num("Optional: Suchradius in km (Standard 5)")], required: ["query"]),
            tool("show_places", "Zeigt die passenden Orte aus der letzten find_places-Suche zusätzlich auf der Karte an (Apple Karten, mehrere Stecknadeln).",
                 ["numbers": str("Nummern aus find_places, z. B. '1, 3' – leer für alle")], required: []),
            tool("navigate", "Startet die Navigation zu einem Ziel in Google Maps (falls installiert) oder Apple Karten.",
                 ["destination": str("Nummer aus find_places, Ortsname oder Adresse"),
                  "app": str("Optional: google, apple oder auto (Standard)"),
                  "mode": str("Optional: driving, walking, transit oder bicycling")], required: ["destination"]),
            tool("open_app", "Öffnet eine andere App, optional direkt mit Aktion: Google Maps, Apple Karten, WhatsApp, Telegram, Nachrichten, Telefon, FaceTime, Mail, YouTube, Spotify, Instagram, Uber, DB Navigator, Netflix, Kalender, Fotos, Notizen, Einstellungen, Safari.",
                 ["app": str("Name der App"),
                  "text": str("Optional: Suchbegriff, Nachrichtentext, Telefonnummer oder Ziel")], required: ["app"]),
            tool("open_url", "Öffnet eine URL oder ein App-URL-Schema (z. B. maps://, mailto:).",
                 ["url": str("Vollständige URL")], required: ["url"]),
        ]
        #if os(macOS)
        if Prefs.computerControl {
            tools += [
                tool("mac_screenshot", "Macht einen Screenshot des Mac-Bildschirms (1280 px breit). Vor jedem Klick nutzen, um Koordinaten zu bestimmen.", [:], required: []),
                tool("mac_click", "Klickt an Pixel-Koordinaten des letzten Screenshots.",
                     ["x": num("x im Screenshot"), "y": num("y im Screenshot"),
                      "double": bool("Doppelklick"), "right": bool("Rechtsklick")], required: ["x", "y"]),
                tool("mac_type", "Tippt Text an der aktuellen Cursorposition.", ["text": str("Text")], required: ["text"]),
                tool("mac_key", "Drückt eine Tastenkombination, z. B. 'cmd+space', 'return', 'cmd+w'.",
                     ["combo": str("Tastenkombination")], required: ["combo"]),
                tool("mac_scroll", "Scrollt vertikal. Positiv = nach unten.", ["lines": num("Zeilen")], required: ["lines"]),
                tool("mac_open_app", "Öffnet eine Mac-App nach Namen, z. B. 'Safari', 'Mail', 'Notizen'.",
                     ["name": str("App-Name wie im Programme-Ordner")], required: ["name"]),
                tool("mac_applescript", "Führt AppleScript aus, um Apps direkt zu steuern (zuverlässiger als Klicks, wo möglich).",
                     ["script": str("AppleScript-Quelltext")], required: ["script"]),
            ]
        }
        #endif
        return tools
    }

    /// Kurztext für die UI, während ein Tool läuft.
    static func statusText(for name: String) -> String {
        switch name {
        case "get_calendar_events": return "Schaue in deinen Kalender …"
        case "create_calendar_event": return "Trage Termin ein …"
        case "get_reminders": return "Prüfe Erinnerungen …"
        case "create_reminder": return "Lege Erinnerung an …"
        case "get_weather": return "Checke das Wetter …"
        case "get_travel_time": return "Berechne Fahrzeit …"
        case "play_music": return "Starte Musik …"
        case "music_control": return "Steuere Musik …"
        case "remember_fact": return "Merke es mir …"
        case "forget_fact": return "Vergesse es …"
        case "manage_alarms": return "Kümmere mich um den Wecker …"
        case "browser": return "Schaue im Internet nach …"
        case "find_places": return "Suche in der Nähe …"
        case "navigate": return "Starte die Navigation …"
        case "show_places": return "Zeige es auf der Karte …"
        case "open_app": return "Öffne die App …"
        case "mac_screenshot": return "Schaue auf den Bildschirm …"
        default: return name.hasPrefix("mac_") ? "Bediene den Mac …" : "Arbeite …"
        }
    }

    /// Werkzeuge, die seit der letzten Nutzernachricht aufgerufen wurden (für die Behauptungs-Prüfung).
    static var callsThisTurn: [String] = []

    static func run(_ name: String, input: JSON) async -> ToolOutput {
        SpotifyService.log("Werkzeug \(name): \(input.prettyString.replacingOccurrences(of: "\n", with: " "))")
        callsThisTurn.append(name)
        do {
            switch name {
            case "get_calendar_events":
                let events = try await CalendarService.shared.events(from: try date(input["from"]), to: try date(input["to"]))
                return .text(events.isEmpty ? "Keine Termine im Zeitraum." : encode(events))
            case "create_calendar_event":
                _ = try await CalendarService.shared.createEvent(
                    title: input["title"]?.string ?? "Termin", start: try date(input["start"]), end: try date(input["end"]),
                    location: input["location"]?.string, notes: input["notes"]?.string)
                return .text("Termin angelegt.")
            case "get_reminders":
                let due = try? date(input["due_before"])
                let r = try await CalendarService.shared.openReminders(dueBefore: due)
                return .text(r.isEmpty ? "Keine offenen Erinnerungen." : encode(r))
            case "create_reminder":
                try await CalendarService.shared.createReminder(title: input["title"]?.string ?? "", due: try? date(input["due"]))
                return .text("Erinnerung erstellt.")
            case "get_weather":
                guard let loc = await LocationService.shared.current() else { return .error("Standort nicht verfügbar.") }
                return .text(encode(try await WeatherService.report(for: loc)))
            case "get_travel_time":
                guard let loc = await LocationService.shared.current() else { return .error("Standort nicht verfügbar.") }
                let min = await TravelService.travelMinutes(to: input["destination"]?.string ?? "", from: loc)
                return min.map { .text("Ca. \($0) Minuten mit dem Auto.") } ?? .error("Route nicht gefunden.")
            case "play_music":
                return .text(await SpotifyService.play(query: input["query"]?.string ?? ""))
            case "music_control":
                return .text(await SpotifyService.control(input["action"]?.string ?? "", volume: input["volume"]?.int))
            case "remember_fact":
                guard let text = input["text"]?.string, !text.isEmpty else { return .error("Kein Text.") }
                let f = Memory.remember(text, topic: input["topic"]?.string.flatMap { Fact.Topic(rawValue: $0.lowercased()) })
                return .text("Gemerkt unter \(f.topic.label): \(f.text)")
            case "forget_fact":
                return Memory.forget(input["text"]?.string ?? "").map { .text("Vergessen: \($0.text)") } ?? .error("Keine passende Notiz gefunden.")
            case "find_places":
                return .text(await AppLauncher.findPlaces(input["query"]?.string ?? "", radiusKm: input["radius_km"]?.double ?? 5))
            case "show_places":
                let r = AppLauncher.showPlaces(input["numbers"]?.string ?? "")
                return r.hasPrefix("Fehler") ? .error(r) : .text(r)
            case "navigate":
                return .text(await AppLauncher.navigate(to: input["destination"]?.string ?? "", app: input["app"]?.string ?? "auto",
                                                        mode: input["mode"]?.string ?? "driving"))
            case "open_app":
                let r = await AppLauncher.openApp(input["app"]?.string ?? "", text: input["text"]?.string)
                return r.hasPrefix("Fehler") ? .error(r) : .text(r)
            case "browser":
                let r = await OskarBrowser.shared.run(action: input["action"]?.string ?? "", url: input["url"]?.string,
                                                      query: input["query"]?.string, target: input["target"]?.string ?? input["target"]?.int.map(String.init),
                                                      text: input["text"]?.string, submit: input["submit"]?.bool ?? false)
                return r.hasPrefix("Fehler") ? .error(r) : .text(r)
            case "manage_alarms":
                let r = await AlarmControl.run(action: input["action"]?.string ?? "", time: input["time"]?.string,
                                               repeatRule: input["repeat"]?.string, date: input["date"]?.string,
                                               label: input["label"]?.string, newTime: input["new_time"]?.string,
                                               briefing: AlarmControl.parseBool(input["briefing"]))
                return r.hasPrefix("Fehler") ? .error(r) : .text(r)
            case "open_url":
                guard let s = input["url"]?.string, let url = URL(string: s) else { return .error("Ungültige URL.") }
                #if os(iOS)
                BackgroundSpeech.hold() // Antwort danach noch im Hintergrund vorlesen
                await UIApplication.shared.open(url)
                #else
                NSWorkspace.shared.open(url)
                #endif
                return .text("Geöffnet.")
            #if os(macOS)
            case "mac_screenshot":
                let shot = try await MacControl.screenshot()
                return ToolOutput(content: [
                    ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(shot.base64)]],
                    ["type": "text", "text": .string("Screenshot \(shot.width)×\(shot.height) px.")],
                ])
            case "mac_click":
                try MacControl.click(x: input["x"]?.double ?? 0, y: input["y"]?.double ?? 0,
                                     double: input["double"]?.bool ?? false, right: input["right"]?.bool ?? false)
                return .text("Geklickt.")
            case "mac_type":
                try MacControl.type(input["text"]?.string ?? ""); return .text("Getippt.")
            case "mac_key":
                try MacControl.key(input["combo"]?.string ?? ""); return .text("Gedrückt.")
            case "mac_scroll":
                try MacControl.scroll(dy: input["lines"]?.int ?? 3); return .text("Gescrollt.")
            case "mac_open_app":
                return .text(try await MacControl.openApp(input["name"]?.string ?? ""))
            case "mac_applescript":
                return .text(try MacControl.appleScript(input["script"]?.string ?? ""))
            #endif
            default:
                return .error("Unbekanntes Werkzeug \(name).")
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: - Helfer

    private static let dateFormats = ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"]

    static func date(_ value: JSON?) throws -> Date {
        guard let s = value?.string else { throw NSError(domain: "OSKAR", code: 3, userInfo: [NSLocalizedDescriptionKey: "Datum fehlt."]) }
        if let d = ISO8601DateFormatter().date(from: s) { return d }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for fmt in dateFormats { f.dateFormat = fmt; if let d = f.date(from: s) { return d } }
        throw NSError(domain: "OSKAR", code: 3, userInfo: [NSLocalizedDescriptionKey: "Datum „\(s)“ nicht lesbar."])
    }

    static func encode<T: Encodable>(_ v: T) -> String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            let f = DateFormatter(); f.dateFormat = "EEE yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "de_DE")
            try c.encode(f.string(from: date))
        }
        e.outputFormatting = [.withoutEscapingSlashes]
        return (try? String(data: e.encode(v), encoding: .utf8)) ?? ""
    }

    private static func tool(_ name: String, _ desc: String, _ props: [String: JSON], required: [String]) -> JSON {
        ["name": .string(name), "description": .string(desc),
         "input_schema": ["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) })]]
    }
    private static func str(_ d: String) -> JSON { ["type": "string", "description": .string(d)] }
    private static func num(_ d: String) -> JSON { ["type": "number", "description": .string(d)] }
    private static func bool(_ d: String) -> JSON { ["type": "boolean", "description": .string(d)] }
}
