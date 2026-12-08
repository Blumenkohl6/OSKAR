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
        tools.append(tool("run_shortcut", "Führt einen Kurzbefehl (Apple Shortcuts) des Nutzers aus und liefert sein Ergebnis. Brücke zu allem, was Kurzbefehle können: HomeKit, iPhone-Funktionen, Fokus, Apps mit App Intents. Mit action=list zuerst die vorhandenen Namen holen.",
                          ["action": str("run (Standard) oder list"),
                           "name": str("Bei run: exakter Name des Kurzbefehls"),
                           "input": str("Optional: Text, der dem Kurzbefehl als Eingabe übergeben wird")], required: []))
        if Prefs.computerControl {
            tools += [
                tool("mac_apps", "Apps auf dem Mac: 'open' startet/aktiviert eine App (auch deutsche Namen wie 'Notizen', 'Erinnerungen', 'Systemeinstellungen'), 'activate' holt eine laufende App nach vorne, 'running' listet laufende Apps, 'installed' sucht installierte Apps.",
                     ["action": str("Eins von: open, activate, running, installed"),
                      "name": str("Bei open/activate: App-Name; bei installed optional Filter")], required: ["action"]),
                tool("mac_ui", "Bedient JEDE Mac-App über die Bedienungshilfen – bevorzugter Weg für Apps ohne eigenes Werkzeug. 'inspect' liefert die Bedienelemente des vordersten Fensters als nummerierte Liste [n] mit Texten und Werten (damit liest du auch Inhalte). Danach 'press' (Taste/Zeile/Link/Tab), 'set_text' (Feld füllen, optional abschicken), 'read' (vollständiger Text eines Elements) über die Nummer. 'menu' wählt Menüpunkte, z. B. path='Ablage > Neue Notiz'; ohne path bzw. mit nur dem Menünamen werden die Einträge gelistet. Nummern gelten nur für die letzte inspect-Liste – nach Aktionen, die das Fenster ändern, erneut inspect.",
                     ["action": str("Eins von: inspect, press, set_text, read, menu"),
                      "app": str("Optional: Name der Ziel-App (Standard: vorderste App außer OSKAR)"),
                      "ref": num("Bei press/set_text/read: Element-Nummer aus inspect"),
                      "text": str("Bei set_text: einzutragender Text (ersetzt den Inhalt)"),
                      "submit": bool("Bei set_text: danach Enter drücken"),
                      "path": str("Bei menu: Menüpfad mit '>' getrennt")], required: ["action"]),
                tool("mac_notes", "Apple Notizen direkt (schneller als die Oberfläche): 'search' durchsucht Titel und Inhalt, 'list' zeigt die zuletzt geänderten, 'folders' listet Ordner, 'read' liest eine Notiz vollständig, 'create' legt eine an, 'append' hängt Text an, 'show' öffnet sie in der Notizen-App. Löschen nur nach Rückfrage über mac_ui.",
                     ["action": str("Eins von: search, list, folders, read, create, append, show"),
                      "query": str("Bei search: Suchbegriff"),
                      "id": str("Bei read/append/show: id aus search/list (bevorzugt)"),
                      "title": str("Bei create: Titel; bei read/append/show alternativ zur id: Teil des Titels"),
                      "text": str("Bei create: Inhalt; bei append: anzuhängender Text"),
                      "folder": str("Optional: Ordnername (bei list/search/create)")], required: ["action"]),
                tool("mac_screenshot", "Macht einen Screenshot des Mac-Bildschirms (1280 px breit). Für Inhalte, die mac_ui nicht erfasst (Bilder, Canvas, Spiele, Webinhalte in fremden Apps), und zur Sichtkontrolle.", [:], required: []),
                tool("mac_click", "Klickt an Pixel-Koordinaten des letzten Screenshots. Nur, wenn mac_ui das Element nicht kennt.",
                     ["x": num("x im Screenshot"), "y": num("y im Screenshot"),
                      "double": bool("Doppelklick"), "right": bool("Rechtsklick")], required: ["x", "y"]),
                tool("mac_type", "Tippt Text an der aktuellen Cursorposition.", ["text": str("Text")], required: ["text"]),
                tool("mac_key", "Drückt eine Tastenkombination, z. B. 'cmd+space', 'return', 'cmd+w', 'cmd+f'.",
                     ["combo": str("Tastenkombination")], required: ["combo"]),
                tool("mac_scroll", "Scrollt vertikal. Positiv = nach unten.", ["lines": num("Zeilen")], required: ["lines"]),
                tool("mac_applescript", "Führt AppleScript aus – ideal für skriptfähige Apps (Mail, Kalender, Finder, Safari, Musik, Kontakte, Erinnerungen, Pages, Numbers, Keynote, Microsoft Office …) und 'do shell script'. Liefert das Ergebnis als Text.",
                     ["script": str("AppleScript-Quelltext")], required: ["script"]),
            ]
        }
        #else
        tools.append(tool("run_shortcut", "Startet einen Kurzbefehl (Apple Shortcuts) des Nutzers über die Kurzbefehle-App – Brücke zu Apps und Gerätefunktionen, die OSKAR sonst nicht steuern kann (HomeKit, Fokus, App Intents). Das Ergebnis kommt nicht zurück.",
                          ["name": str("Exakter Name des Kurzbefehls"),
                           "input": str("Optional: Text als Eingabe")], required: ["name"]))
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
        case "mac_notes": return "Schaue in deine Notizen …"
        case "mac_ui": return "Bediene die App …"
        case "run_shortcut": return "Starte Kurzbefehl …"
        default: return name.hasPrefix("mac_") ? "Bediene den Mac …" : "Arbeite …"
        }
    }

    /// Werkzeuge, die seit der letzten Nutzernachricht aufgerufen wurden (für die Behauptungs-Prüfung).
    static var callsThisTurn: [String] = []

    /// Meldet jeden Werkzeugaufruf an die Oberfläche (Chat-Verlauf zeigt ihn als Arbeitsschritt).
    enum Event {
        case started(id: UUID, name: String, input: JSON)
        case finished(id: UUID, output: ToolOutput)
    }
    static var onEvent: ((Event) -> Void)?

    /// Einziger Einstieg für alle Gehirne: Sicherheitsprüfung, Ausführung, Meldung an den Verlauf.
    static func run(_ name: String, input: JSON) async -> ToolOutput {
        let input = normalized(name, input)
        let id = UUID()
        onEvent?(.started(id: id, name: name, input: input))
        var out = await perform(name, input: input)
        onEvent?(.finished(id: id, output: out))
        // Dreht sich das Modell im Kreis (gleicher Aufruf zum dritten Mal)? Dann deutlich darauf hinweisen.
        let signature = name + input.prettyString
        signaturesThisTurn.append(signature)
        if signaturesThisTurn.filter({ $0 == signature }).count >= 3, let text = out.content.string {
            out.content = .string(text + "\n[Hinweis: Diesen Aufruf hast du jetzt mehrfach identisch gemacht. Wähle einen anderen Weg.]")
        }
        return out
    }
    static var signaturesThisTurn: [String] = []

    /// Häufige Fehlbenennungen kleinerer Modelle auf die echten Aktionen abbilden (spart Fehlversuche).
    private static func normalized(_ name: String, _ input: JSON) -> JSON {
        guard name == "mac_ui", case .object(var o) = input, let a = o["action"]?.string?.lowercased() else { return input }
        let map = ["type": "set_text", "fill": "set_text", "enter_text": "set_text", "input": "set_text", "write": "set_text",
                   "click": "press", "tap": "press", "select": "press", "open": "press",
                   "list": "inspect", "describe": "inspect", "read_window": "inspect", "look": "inspect", "snapshot": "inspect"]
        if let real = map[a] { o["action"] = .string(real) }
        return .object(o)
    }

    #if os(macOS)
    /// Nach einer Aktion den neuen Fensterzustand gleich mitliefern – spart den separaten „Fenster lesen“-Schritt.
    private static func afterAction(_ message: String, wait: Int = 350) async -> String {
        try? await Task.sleep(for: .milliseconds(wait))
        guard let state = try? MacUI.inspect(app: nil) else { return message }
        return message + "\n\nFenster jetzt (Nummern gelten ab sofort):\n" + state
    }
    #endif

    /// Für Direktwege ohne Modell (Musik-, Wecker-, Merk-Befehle, Briefing): Aktion als Arbeitsschritt im Verlauf zeigen.
    /// Keine Rückfrage – der Nutzer hat den Befehl ausdrücklich selbst gegeben.
    @discardableResult
    static func report(_ name: String, _ input: JSON, _ work: () async -> ToolOutput) async -> ToolOutput {
        let id = UUID()
        onEvent?(.started(id: id, name: name, input: input))
        let out = await work()
        onEvent?(.finished(id: id, output: out))
        return out
    }

    private static func perform(_ name: String, input: JSON) async -> ToolOutput {
        SpotifyService.log("Werkzeug \(name): \(input.prettyString.replacingOccurrences(of: "\n", with: " "))")
        callsThisTurn.append(name)
        // Destruktives oder Unumkehrbares nur nach ausdrücklicher Erlaubnis im Popup – gilt für alle Gehirne.
        if let question = Safety.question(for: name, input: input) {
            guard await ConfirmGate.shared.ask(question) else {
                return .error("Abgebrochen: Der Nutzer hat das nicht erlaubt (\(question.prefix(120))). Versuche es nicht auf anderem Weg; sag kurz, dass du es gelassen hast.")
            }
            #if os(macOS)
            try? await Task.sleep(for: .milliseconds(350)) // Ziel-App ist nach dem Popup wieder vorne
            #endif
        }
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
                #if os(macOS)
                // Ohne Aktion lieber die echte Mac-App starten (kennt jede installierte App, auch „Notizen“).
                if (input["text"]?.string ?? "").isEmpty, let r = try? await MacApps.open(input["app"]?.string ?? "") {
                    return .text(r)
                }
                #endif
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
                try MacControl.type(input["text"]?.string ?? ""); return .text(await afterAction("Getippt."))
            case "mac_key":
                try MacControl.key(input["combo"]?.string ?? ""); return .text(await afterAction("Gedrückt: \(input["combo"]?.string ?? "")."))
            case "mac_scroll":
                try MacControl.scroll(dy: input["lines"]?.int ?? 3); return .text("Gescrollt.")
            case "mac_apps":
                let name = input["name"]?.string ?? ""
                switch input["action"]?.string ?? "open" {
                case "open": return .text(await afterAction(try await MacApps.open(name), wait: 600))
                case "activate": return .text(await afterAction(try MacApps.activate(name)))
                case "running": return .text(MacApps.running())
                case "installed": return .text(MacApps.installed(matching: name))
                default: return .error("Unbekannte Aktion. Erlaubt: open, activate, running, installed.")
                }
            case "mac_ui":
                let app = input["app"]?.string
                let ref = input["ref"]?.int ?? Int(input["ref"]?.string ?? "") ?? 0
                switch input["action"]?.string ?? "inspect" {
                case "inspect": return .text(try MacUI.inspect(app: app))
                case "press":
                    return .text(await afterAction(try MacUI.press(ref)))
                case "set_text":
                    // Ohne Nummer: ins gerade fokussierte Eingabefeld schreiben.
                    let target = ref > 0 ? ref : try MacUI.focusedRef(app: app)
                    return .text(await afterAction(try await MacUI.setText(target, input["text"]?.string ?? "",
                                                                         submit: input["submit"]?.bool ?? false)))
                case "read": return .text(try MacUI.read(ref))
                case "menu":
                    let path = input["path"]?.string ?? ""
                    let r = try await MacUI.menu(app: app, path: path)
                    // Reines Auflisten eines Menüs ändert nichts am Fenster.
                    return .text(path.contains(">") || path.contains("›") ? await afterAction(r) : r)
                default: return .error("Unbekannte Aktion. Erlaubt: inspect, press, set_text, read, menu.")
                }
            case "mac_notes":
                return .text(try await MacNotes.run(action: input["action"]?.string ?? "search", query: input["query"]?.string,
                                                    id: input["id"]?.string, title: input["title"]?.string,
                                                    text: input["text"]?.string, folder: input["folder"]?.string))
            case "mac_applescript":
                return .text(try await MacScript.appleScript(input["script"]?.string ?? ""))
            case "run_shortcut":
                if input["action"]?.string == "list" { return .text(try await MacScript.listShortcuts()) }
                guard let n = input["name"]?.string, !n.isEmpty else { return .error("Name des Kurzbefehls fehlt.") }
                return .text(try await MacScript.runShortcut(n, input: input["input"]?.string))
            #else
            case "run_shortcut":
                guard let n = input["name"]?.string, !n.isEmpty else { return .error("Name des Kurzbefehls fehlt.") }
                var c = URLComponents(string: "shortcuts://run-shortcut")!
                c.queryItems = [URLQueryItem(name: "name", value: n)]
                if let t = input["input"]?.string, !t.isEmpty {
                    c.queryItems! += [URLQueryItem(name: "input", value: "text"), URLQueryItem(name: "text", value: t)]
                }
                guard let url = c.url else { return .error("Ungültiger Name.") }
                BackgroundSpeech.hold()
                return await UIApplication.shared.open(url) ? .text("Kurzbefehl „\(n)“ gestartet.") : .error("Kurzbefehle-App nicht verfügbar.")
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
