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
            tool("create_reminder", "Erstellt eine Erinnerung mit Fälligkeit und Hinweis. Das Ergebnis nennt genau, was gespeichert wurde – nicht in der App nachprüfen.",
                 ["title": str("Worum es geht, kurz und ohne Zeitangabe, z. B. „Vergabe sichten“ (nicht „Erinnerung für morgen“)"),
                  "due": str("Optional, yyyy-MM-dd'T'HH:mm")], required: ["title"]),
            tool("edit_reminder", "Ändert eine bestehende offene Erinnerung: umbenennen, verschieben, abhaken oder löschen. Für Korrekturen immer dieses Werkzeug, nie die Erinnerungen-App bedienen.",
                 ["match": str("Titel (oder eindeutiger Teil) der Erinnerung"),
                  "action": ["type": "string", "enum": ["rename", "reschedule", "complete", "delete"]],
                  "new_title": str("Neuer Titel (bei rename)"), "due": str("Neue Fälligkeit yyyy-MM-dd'T'HH:mm (bei reschedule)")],
                 required: ["match", "action"]),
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
        tools.append(tool("situation_reminder", "Erinnerung, die nicht zu einer Uhrzeit, sondern in einer Situation am Mac kommt: wenn eine App vorne ist (optional mit Wörtern im Fenstertitel, z. B. Termius + „InvoiceFlow“ für einen Server, Safari + „Amazon“ für eine Website), wenn ein Termin beginnt (Wörter aus Titel/Ort, z. B. ein Name), im WLAN X, oder wenn der Nutzer wieder am Mac ist. Für „wenn ich das nächste Mal …“, „sobald ich …“, „wenn ich wieder …“. Mit Uhrzeit → create_reminder. 'list' zeigt alle, 'delete' löscht eine.",
                          ["action": str("create (Standard), list oder delete"),
                           "text": str("Bei create: woran erinnert wird, kurz, z. B. „Backup prüfen“; bei delete: Text der Erinnerung"),
                           "when": str("Bei create: app, meeting, wifi oder back"),
                           "app": str("Bei when=app: App-Name, z. B. Termius, Safari, Mail, Xcode (leer = jede App)"),
                           "words": str("Kommagetrennt, alle müssen vorkommen: bei app im Fenstertitel (Server, Projekt, Website), bei meeting im Termin (Name, Thema), bei wifi im Netznamen. Kurz und eindeutig, z. B. „InvoiceFlow“"),
                           "times": num("Wie oft: 1 = einmalig (Standard), z. B. 3 = die nächsten 3 Male, 0 = jedes Mal")], required: []))
        tools.append(tool("rewind", "Gedächtnis des Macs (Rewind): was früher auf dem Bildschirm war. Für „Wo war das PDF mit …?“, „Was hatte ich gestern um 15 Uhr offen?“, „Wo habe ich … gesehen/gelesen?“, „Was habe ich heute gemacht?“, „Was hat sie gerade gesagt?“. search = Volltextsuche im Bildschirmtext, Fenstertiteln und Apps; at = was zu einer Zeit offen war; summary = Zeit pro App/Fenster in einem Zeitraum; audio = die letzten Sekunden Ton als Text (nur wenn der Ton-Rückblick an ist).",
                          ["action": str("search (Standard), at, summary oder audio"),
                           "query": str("Bei search: Suchwörter, kurz, z. B. „Rechnung Müller“"),
                           "app": str("Optional bei search: nur in dieser App"),
                           "from": str("Optional: Beginn, ISO 8601 lokal, z. B. 2026-12-10T08:00"),
                           "to": str("Optional: Ende, ISO 8601 lokal"),
                           "time": str("Bei at: Zeitpunkt, ISO 8601 lokal"),
                           "seconds": num("Bei audio: wie viele der letzten Sekunden (höchstens 60)")], required: []))
        tools.append(tool("whatsapp_react", "Reagiert in WhatsApp mit einem Emoji auf eine bestimmte Nachricht in einem Chat oder einer Gruppe. Für „reagiere mit 👍 auf …“, „gib … ein Herz“.",
                          ["chat": str("Name des Chats oder der Gruppe, z. B. „Bibrunde“ (ein Teil des Namens reicht)"),
                           "match": str("Woran die Nachricht zu erkennen ist: Wörter aus dem Text, der Absender und/oder die Uhrzeit, z. B. „Nils 16:30“"),
                           "emoji": str("Das Emoji, z. B. 👎, 👍, ❤️, 😂")], required: ["chat", "match", "emoji"]))
        tools.append(tool("send_message", "Schickt eine WhatsApp- oder iMessage-Nachricht – zuverlässig und ohne Klicken: sucht die Nummer in den Kontakten, öffnet genau diesen Chat mit dem Text im Eingabefeld, schickt ab und prüft, dass sie raus ist. IMMER dieses Werkzeug für Nachrichten an Personen benutzen, nie WhatsApp oder Nachrichten per mac_ui/mac_type/mac_key bedienen. Den Text so schreiben, wie der Nutzer ihn selbst schicken würde (du-Form, kurz, natürlich, ohne Anführungszeichen). Das Ergebnis ist verbindlich.",
                          ["app": str("whatsapp (Standard) oder imessage"),
                           "to": str("Name des Empfängers wie in den Kontakten, z. B. „Clemens“"),
                           "text": str("Die Nachricht"),
                           "send": bool("true (Standard) = abschicken; false = nur ins Eingabefeld legen, wenn der Nutzer selbst schicken will"),
                           "current_chat": bool("Nur wenn das Werkzeug es verlangt (keine Nummer in den Kontakten): in den gerade offenen WhatsApp-Chat einfügen")],
                          required: ["to", "text"]))
        tools.append(tool("run_shortcut", "Führt einen Kurzbefehl (Apple Shortcuts) des Nutzers aus und liefert sein Ergebnis. Brücke zu allem, was Kurzbefehle können: HomeKit, iPhone-Funktionen, Fokus, Apps mit App Intents. Mit action=list zuerst die vorhandenen Namen holen.",
                          ["action": str("run (Standard) oder list"),
                           "name": str("Bei run: exakter Name des Kurzbefehls"),
                           "input": str("Optional: Text, der dem Kurzbefehl als Eingabe übergeben wird")], required: []))
        if Prefs.computerControl {
            tools += [
                tool("mac_apps", "Apps auf dem Mac: 'open' startet/aktiviert eine App (auch deutsche Namen wie 'Notizen', 'Erinnerungen', 'Systemeinstellungen'), 'activate' holt eine laufende App nach vorne, 'running' listet laufende Apps, 'installed' sucht installierte Apps.",
                     ["action": str("Eins von: open, activate, running, installed"),
                      "name": str("Bei open/activate: App-Name; bei installed optional Filter")], required: ["action"]),
                tool("mac_ui", "Bedient JEDE Mac-App über die Bedienungshilfen – bevorzugter Weg für Apps ohne eigenes Werkzeug. 'inspect' liefert die Bedienelemente des vordersten Fensters als nummerierte Liste [n] mit Texten und Werten (damit liest du auch Inhalte). Danach 'press' (Taste/Zeile/Link/Tab), 'set_text' (Feld füllen, optional abschicken), 'read' (vollständiger Text eines Elements), 'context_menu' (Rechtsklick-Menü eines Elements, z. B. einer Nachricht: Antworten, Reagieren, Weiterleiten) über die Nummer. 'menu' wählt Menüpunkte, z. B. path='Ablage > Neue Notiz'; ohne path bzw. mit nur dem Menünamen werden die Einträge gelistet. Nummern gelten nur für die letzte inspect-Liste – nach Aktionen, die das Fenster ändern, erneut inspect.",
                     ["action": str("Eins von: inspect, press, set_text, read, menu"),
                      "app": str("Optional: Name der Ziel-App (Standard: vorderste App außer OSKAR)"),
                      "ref": num("Bei press/set_text/read: Element-Nummer aus inspect"),
                      "text": str("Bei set_text: einzutragender Text (ersetzt den Inhalt)"),
                      "submit": bool("Bei set_text: danach Enter drücken"),
                      "double": bool("Bei press: Doppelklick (öffnet/verbindet z. B. Hosts, Dateien, Listeneinträge)"),
                      "path": str("Bei menu: Menüpfad mit '>' getrennt")], required: ["action"]),
                tool("task_result", "Erfolgskontrolle: Melde nach einer Aufgabe am Mac, ob das Ziel laut aktuellem Fenster wirklich erreicht ist – mit Beleg (sichtbarer Text). Pflicht, bevor du Erfolg meldest.",
                     ["success": bool("true nur, wenn der Beleg das Ziel eindeutig zeigt"),
                      "evidence": str("Sichtbarer Beleg aus dem Fenster, z. B. „Terminal mit root@invoiceflow“ oder was fehlt"),
                      "app": str("App, mit der die Aufgabe erledigt wurde")], required: ["success", "evidence"]),
                tool("mac_files", "Dateien und Ordner direkt im Dateisystem – IMMER statt den Finder zu bedienen. 'find' sucht Dateien/Ordner nach Namen (rekursiv im Ordner, sonst Spotlight), 'list' zeigt den Inhalt eines Ordners (neueste zuerst), 'read' liest eine Textdatei (Passwörter erscheinen als ⟨geheim:N⟩), 'reveal' zeigt einen Treffer im Finder, 'open' öffnet ihn (optional mit app, z. B. eine .ovpn-Datei mit OpenVPN Connect). Ein Aufruf genügt meist.",
                     ["action": str("Eins von: find, list, read, reveal, open"),
                      "app": str("Bei open optional: App, mit der geöffnet/importiert werden soll"),
                      "query": str("Bei find: Name oder Namensteil, z. B. 'philipp.weiss.admin'"),
                      "folder": str("Wo suchen/auflisten: downloads, dokumente, schreibtisch, bilder, icloud, home oder ein Pfad (Standard: home)"),
                      "path": str("Bei reveal/open (und optional list): vollständiger Pfad aus dem find-Ergebnis")], required: ["action"]),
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

    /// Situations-Erinnerung anlegen, auflisten oder löschen.
    static func situationReminder(_ input: JSON) -> ToolOutput {
        let watch = SituationWatch.shared
        switch (input["action"]?.string ?? "create").lowercased() {
        case "list":
            return .text(watch.summary)
        case "delete":
            let gone = watch.remove(matching: input["text"]?.string ?? "")
            return gone.isEmpty ? .error("Keine passende Situations-Erinnerung. Vorhanden:\n" + watch.summary)
                : .text("Gelöscht: " + gone.map { "„\($0.text)“ (\($0.condition))" }.joined(separator: ", ") + ".")
        default:
            guard let text = input["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return .error("Kein Text.") }
            guard let kind = SituationReminder.Kind(rawValue: (input["when"]?.string ?? "app").lowercased()) else {
                return .error("when muss app, meeting, wifi oder back sein.")
            }
            let words = (input["words"]?.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let appName = input["app"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""; let app: String? = appName.isEmpty ? nil : appName
            if kind == .app, app == nil, words.isEmpty { return .error("Bei when=app eine App oder Wörter im Fenstertitel angeben.") }
            if kind == .wifi, words.isEmpty { return .error("Bei when=wifi den Netznamen in words angeben.") }
            var r = SituationReminder(text: text, kind: kind, app: kind == .app ? app : nil, words: words)
            // „times“ (neu) oder „repeat“ (früher: jedes Mal ja/nein)
            r.times = input["times"]?.double.map { max(0, Int($0)) } ?? ((input["repeat"]?.bool ?? false) ? 0 : 1)
            let (saved, now) = watch.add(r)
            return .text("Gespeichert: „\(saved.text)“ – \(saved.condition), \(saved.timesText)."
                         + (now ? " Das trifft gerade schon zu – ich melde mich beim nächsten Mal." : ""))
        }
    }

    /// Kurztext für die UI, während ein Tool läuft.
    static func statusText(for name: String) -> String {
        switch name {
        case "get_calendar_events": return "Schaue in deinen Kalender …"
        case "create_calendar_event": return "Trage Termin ein …"
        case "get_reminders": return "Prüfe Erinnerungen …"
        case "situation_reminder": return "Merke mir die Situation …"
        case "rewind": return "Spule zurück …"
        case "send_message": return "Schreibe die Nachricht …"
        case "whatsapp_react": return "Reagiere auf die Nachricht …"
        case "create_reminder": return "Lege Erinnerung an …"
        case "edit_reminder": return "Ändere Erinnerung …"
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
        case "mac_files": return "Suche in deinen Dateien …"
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
        // Zugangsdaten nie ans Modell, in den Verlauf oder ins Lernen geben
        if let text = out.content.string {
            if text.contains("App: "), seenText.count < 200_000 { seenText += text.lowercased() + "\n" }
            out.content = .string(Secrets.mask(text) + stateCheckNote(text))
        }
        onEvent?(.finished(id: id, output: out))
        AgentJournal.log(name, input: input, output: out)
        // Letzter handelnder Schritt gescheitert? Dann darf task_result nicht „erreicht“ melden.
        let observing = name == "task_result" || name == "mac_screenshot" || (name == "mac_ui" && input["action"]?.string == "inspect")
        if !observing, name.hasPrefix("mac_") || name == "open_app" || name == "send_message" || name == "whatsapp_react" {
            lastStepFailed = out.isError ? "\(name): \(out.content.string?.prefix(140) ?? "")" : nil
        }
        // Dreht sich das Modell im Kreis (gleicher Aufruf zum dritten Mal)? Dann deutlich darauf hinweisen.
        let signature = name + input.prettyString
        signaturesThisTurn.append(signature)
        if signaturesThisTurn.filter({ $0 == signature }).count >= 3, let text = out.content.string {
            out.content = .string(text + "\n[Hinweis: Diesen Aufruf hast du jetzt mehrfach identisch gemacht. Wähle einen anderen Weg.]")
        }
        return out
    }
    static var signaturesThisTurn: [String] = []
    /// Wortlaut der aktuellen Nutzeranfrage (für Plausibilitätsprüfungen, z. B. Passwortfelder).
    static var currentRequest = "" {
        didSet { observedApps = []; lastActedApp = nil; taskResult = nil; baseline = [:]; successCriterion = nil; failedChecks = 0; seenText = ""; lastStepFailed = nil }
    }
    /// Der zuletzt gescheiterte handelnde Schritt dieser Anfrage (nil, sobald danach einer klappt).
    static var lastStepFailed: String?
    /// Fallback aus send_message (keine Nummer) erlaubt das Öffnen des Chats per Oberfläche.
    static var currentRequestAllowsUI: Bool { seenText.contains("send_message mit current_chat") }
    /// Erster gesehener Fensterzustand je App in dieser Anfrage – für den Vorher/Nachher-Vergleich.
    static var baseline: [String: String] = [:]
    /// Beobachtbares Erfolgskriterium aus der Plan-Prüfung (z. B. „Tab InvoiceFlow ist weg, Hosts-Ansicht offen“).
    static var successCriterion: String?
    static var failedChecks = 0

    /// Was hat sich seit Beginn im Fenster der App geändert? (Nummern und Einrückung ignoriert)
    static func changeSummary(app: String?, now: String) -> String {
        guard let app, let before = baseline[app.lowercased()] else { return "" }
        func items(_ s: String) -> [String] {
            let body = s.range(of: "App: ").map { String(s[$0.lowerBound...]) } ?? s
            return body.split(separator: "\n").map { $0.replacingOccurrences(of: #"^\s*\[\d+\]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
             .filter { !$0.isEmpty && !$0.hasPrefix("[Abgleich") && !$0.hasPrefix("App: ") && $0.count < 160 }
        }
        let b = items(before), n = items(now)
        let gone = b.filter { !n.contains($0) }, new = n.filter { !b.contains($0) }
        if gone.isEmpty && new.isEmpty { return "Seit Beginn unverändert." }
        return "Seit Beginn VERSCHWUNDEN: " + (gone.isEmpty ? "–" : gone.prefix(12).joined(separator: " | "))
            + "\nSeit Beginn NEU: " + (new.isEmpty ? "–" : new.prefix(12).joined(separator: " | "))
    }

    /// Wörter der Anfrage, die etwas im Fenster benennen (z. B. „invoiceflow“) – für die Plausibilitätsprüfung.
    static func targetWords(in window: String) -> [String] {
        let skip: Set<String> = ["bitte", "verbindung", "server", "trenne", "trennen", "löse", "lösen", "schließe", "schließen", "beende",
                                 "beenden", "mit", "dem", "der", "die", "das", "von", "über", "app", "fenster", "programm", "lösche", "löschen",
                                 "baue", "aufbauen", "eine", "einen", "verbinde", "verbinden", "öffne", "öffnen", "starte", "starten", "mich", "auf"]
        let w = window.lowercased()
        return currentRequest.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "-" })
            .map(String.init).filter { $0.count >= 4 && !skip.contains($0) && w.contains($0) }
    }

    /// Belegt das Fenster eine Erfolgsmeldung beim Trennen/Schließen? Entscheidend ist, ob das vorderste Fenster bzw. die
    /// offene Sitzung noch nach dem Ziel benannt ist (Titel „Termius - InvoiceFlow“). Einträge in Listen (der gespeicherte
    /// Host „InvoiceFlow“ in der Host-Übersicht) bleiben auch nach dem Trennen stehen und zählen nicht.
    /// Liefert den Widerspruch oder nil.
    static func contradictsRemoval(app: String?, now: String) -> String? {
        guard goalIsRemoval else { return nil }
        let words = targetWords(in: now)
        guard !words.isEmpty,
              let title = now.split(separator: "\n").first(where: { $0.contains("(vorne)") && $0.contains("Fenster „") })
        else { return nil }
        let t = title.lowercased()
        return words.contains { t.contains($0) } ? String(title).trimmingCharacters(in: .whitespaces) : nil
    }

    /// Ziel-App, wenn das Modell keine nennt: zuletzt bediente App, sonst eine laufende App, die in der Anfrage
    /// oder in einer passenden gelernten Regel („Für SSH-Verbindung nutzt der Nutzer Termius“) vorkommt.
    /// Nie einfach die vorderste App – das ist oft Claude, das Terminal oder ein ganz anderes Programm.
    @MainActor static func inferredApp() -> String? {
        if let a = lastActedApp { return a }
        if let hit = hintedApp() { lastActedApp = hit; return hit }
        return nil
    }

    /// Laufende oder installierte App, die in der Anfrage oder einer passenden gelernten Regel genannt wird.
    @MainActor static func hintedApp() -> String? {
        #if os(macOS)
        let hints = (currentRequest + "\n" + Lessons.promptBlock).lowercased()
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { $0.localizedName }
        let named = running.filter { $0.count >= 3 && hints.contains($0.lowercased()) && !isProtectedApp($0) }
        if let hit = named.max(by: { $0.count < $1.count }) { return hit }
        // Nicht laufend, aber in einer Regel genannt (z. B. „… nutzt der Nutzer Termius“)
        if let m = hints.range(of: #"nutzt der nutzer ([\p{L}0-9 .-]{3,30}?)(?: –|,|\.| -|$)"#, options: .regularExpression) {
            let name = String(hints[m]).replacingOccurrences(of: "nutzt der nutzer ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " –,.-"))
            if MacApps.find(name) != nil { return name }
        }
        #endif
        return nil
    }

    /// Apps, die OSKAR nur bedient, wenn die Anfrage sie ausdrücklich nennt (Assistenten, Entwickler-Werkzeuge).
    static func isProtectedApp(_ name: String) -> Bool {
        let n = name.lowercased()
        if n == "oskar" { return true }   // sich selbst bedient OSKAR nie
        guard ["claude", "terminal", "iterm", "xcode", "visual studio code", "code", "cursor"].contains(n) else { return false }
        return !currentRequest.lowercased().contains(n)
    }

    /// Alle in dieser Anfrage gesehenen Fensterinhalte (für „wurde der Name überhaupt je gesehen?“).
    static var seenText = ""

    /// Prüft eine Erfolgsmeldung gegen das frisch gelesene Fenster. Liefert den Widerspruch oder nil.
    static func contradictsSuccess(app: String?, now: String) -> String? {
        let elements = now.components(separatedBy: "\n").filter { $0.range(of: #"^\s*\[\d+\]"#, options: .regularExpression) != nil }.count
        if elements < 3 {
            return "Das Fenster ist (noch) leer oder nicht geladen – es belegt gar nichts. Warte kurz, lies es mit inspect erneut und handle dann."
        }
        if let c = contradictsRemoval(app: app, now: now) {
            return "Das vorderste Fenster heißt noch \(c) – die Sitzung bzw. das Dokument ist also noch offen."
        }
        guard !goalIsRemoval else { return nil }
        // Aufbauen/Öffnen: Namen aus der Anfrage, die während der Aufgabe im Fenster vorkamen, müssen jetzt auch sichtbar sein.
        let appWords = (app ?? "").lowercased()
        let named = targetWords(in: seenText).filter { !appWords.contains($0) }
        if !named.isEmpty, !named.contains(where: { now.lowercased().contains($0) }) {
            return "Im Fenster ist von „\(named.joined(separator: ", "))“ gerade nichts zu sehen – der Beleg passt nicht zum aktuellen Fenster."
        }
        return nil
    }

    /// Ziel ist etwas zu beenden/entfernen (trennen, schließen, löschen …)?
    static var goalIsRemoval: Bool {
        let t = currentRequest.lowercased()
        return ["trenn", "löse", "lös ", "beend", "schließ", "schliess", "stopp", "disconnect", "abmeld", "auslogg", "entfern", "lösch"]
            .contains { t.contains($0) }
    }
    /// App, an der in dieser Anfrage zuletzt gehandelt wurde – deren Fenster wird nach Aktionen und zur Erfolgskontrolle gelesen.
    static var lastActedApp: String?
    /// Vom Modell gemeldetes Ergebnis (task_result): erreicht? mit welchem Beleg?
    static var taskResult: (success: Bool, evidence: String)?
    static var observedApps: Set<String> = []

    /// Sieht das Modell eine App in dieser Anfrage zum ersten Mal, stellt OSKAR den Ist-Zustand direkt neben die Anfrage:
    /// Ist das Ziel schon erreicht oder das Gewünschte schon vorhanden? Kleine Modelle arbeiten sonst ihren Plan stur ab
    /// (z. B. Profil erneut importieren, obwohl das VPN längst verbunden ist).
    private static func stateCheckNote(_ output: String) -> String {
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix("App: ") }) else { return "" }
        let app = line.dropFirst(5).replacingOccurrences(of: " (im Hintergrund)", with: "")
        guard !currentRequest.isEmpty, observedApps.insert(app).inserted else { return "" }
        baseline[app.lowercased()] = output
        return "\n\n[Abgleich mit der Anfrage „\(currentRequest.prefix(200))“: Zeigt \(app) schon, dass das Ziel erreicht ist "
            + "oder das Gewünschte bereits existiert (z. B. verbunden, Profil/Eintrag/Datei schon vorhanden, Nachricht schon gesendet)? "
            + "Dann nichts erneut anlegen, importieren oder abschicken – nur Vorhandenes nutzen bzw. kurz bestätigen."
            + (goalIsRemoval ? " Bei Trennen/Schließen: Ist das Betroffene hier gar nicht (mehr) offen oder aktiv – z. B. nur als Eintrag in einer Liste, aber ohne offene Sitzung/Tab? Dann ist nichts zu tun: task_result success:true und kurz sagen, dass es schon getrennt ist." : "")
            + "]"
    }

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
    private static func afterAction(_ message: String, app: String? = nil, wait: Int = 350) async -> String {
        try? await Task.sleep(for: .milliseconds(wait))
        if let app { lastActedApp = app }
        // Fenster der App zeigen, an der gerade gehandelt wurde – nicht irgendein oben liegendes Fenster.
        guard let state = (try? MacUI.inspect(app: app ?? lastActedApp)) ?? (try? MacUI.inspect(app: nil)) else { return message }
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

    /// Fehlt für eine Änderung das Wesentliche (z. B. woran erinnert werden soll)? Dann nichts anlegen,
    /// sondern das Modell nachfragen lassen. Greift für alle Gehirne, auch wenn ein Modell die Regel im Prompt übersieht.
    static func missingInfo(_ name: String, _ input: JSON) -> String? {
        switch name {
        case "create_reminder":
            if isPlaceholder(input["title"]?.string) {
                return "Nichts angelegt: „\(input["title"]?.string ?? "")“ ist kein Inhalt, nur Zeitangabe/Platzhalter. Steht in der Nachricht des Nutzers, worum es geht (z. B. „… die Vergabe sichten“), ruf create_reminder sofort erneut mit genau diesem Inhalt als title auf. Nur wenn der Inhalt wirklich fehlt: frag kurz „Woran soll ich dich erinnern?“. Nicht die Erinnerungen-App bedienen."
            }
        case "create_calendar_event":
            if isPlaceholder(input["title"]?.string) {
                return "Rückfrage nötig: Es ist nicht klar, worum es bei dem Termin geht. Nichts angelegt. Frag den Nutzer kurz nach dem Titel und lege den Termin erst dann an."
            }
        default: break
        }
        return nil
    }

    #if os(macOS)
    /// Erinnerungen und Dateien haben eigene, verlässliche Werkzeuge. Die App per Oberfläche zu bedienen (Suchfeld, Tippen, Klicken)
    /// führt bei kleinen Modellen zu Irrwegen – deshalb hart umleiten.
    static func dedicatedToolHint(_ name: String, _ input: JSON) -> String? {
        let uiTools: Set<String> = ["mac_ui", "mac_type", "mac_key", "mac_click", "mac_scroll"]
        guard uiTools.contains(name) else { return nil }
        let named = (input["app"]?.string ?? "").lowercased()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let isReminders = named.contains("erinnerung") || named.contains("reminder")
            || (named.isEmpty && front == "com.apple.reminders")
        if front == "com.apple.finder" || named.contains("finder") {
            let combo = (input["combo"]?.string ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            let finderDetour = ["cmd+shift+g", "cmd+f", "cmd+shift+l", "cmd+option+l", "cmd+alt+l"].contains(combo)
                || (name == "mac_ui" && input["action"]?.string == "set_text")
            if finderDetour {
                return "Dateien nicht über den Finder suchen oder durchklicken: nutze mac_files (find mit query und folder, list, reveal zum Zeigen, open zum Öffnen) – ein Aufruf."
            }
        }
        let messaging = MacMessages.whatsAppIDs.contains(front) || front == "com.apple.MobileSMS"
            || named.contains("whatsapp") || named == "nachrichten" || named == "messages"
        if messaging {
            let combo = (input["combo"]?.string ?? "").lowercased()
            let writing = name == "mac_type" || (name == "mac_ui" && input["action"]?.string == "set_text")
                || (name == "mac_key" && (combo == "return" || combo == "enter" || combo == "cmd+v"))
            if writing && !currentRequestAllowsUI {
                return "Nachrichten nicht per Tippen/Return in WhatsApp oder Nachrichten schreiben: nutze send_message (to, text, ggf. send=false) – ein Aufruf, es öffnet den Chat, schickt ab und prüft es."
            }
        }
        guard isReminders else { return nil }
        return "Nicht über die Erinnerungen-App: nutze create_reminder (anlegen), get_reminders (lesen/prüfen) "
            + "und edit_reminder (umbenennen, verschieben, abhaken, löschen). Deren Ergebnis ist verbindlich – nichts in der App nachsehen."
    }
    #endif

    #if os(macOS)
    /// Platzhalter ⟨geheim:N⟩ lokal durch echte Werte ersetzen – nach einmaliger Erlaubnis pro Ziel-App und Anfrage.
    /// nil = Nutzer hat abgelehnt.
    private static func withSecrets(_ raw: String, app: String) async throws -> String? {
        guard Secrets.containsPlaceholder(raw) else { return raw }
        let (text, used) = try Secrets.fill(raw)
        if !Secrets.approvedApps.contains(app) {
            let what = Set(used.map { "\($0.label) aus \($0.source)" }).sorted().joined(separator: ", ")
            guard await ConfirmGate.shared.ask("Zugangsdaten (\(what)) in „\(app)“ eintragen.") else { return nil }
            Secrets.approvedApps.insert(app)
            try? await Task.sleep(for: .milliseconds(350))
        }
        return text
    }
    #endif

    /// Leer, nur ein Gattungswort („Erinnerung“, „Termin“) oder nur Zeitangaben („morgen um 11 Uhr“).
    private static func isPlaceholder(_ title: String?) -> Bool {
        let filler: Set<String> = [
            "erinnerung", "erinnerungen", "erinnere", "erinnern", "mich", "an", "reminder", "remind", "me", "termin", "event",
            "aufgabe", "todo", "to-do", "eintrag", "neue", "neuer", "neues", "etwas", "irgendwas", "notiz", "um", "am", "uhr",
            "morgen", "heute", "übermorgen", "abend", "abends", "früh", "morgens", "mittag", "mittags", "nachmittag", "nachmittags",
            "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag", "nächste", "nächsten", "woche",
            "für", "zu", "die", "der", "das", "eine", "ein", "einen", "the", "a", "at", "on", "tomorrow", "today", "o'clock",
        ]
        let words = (title ?? "").lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" })
            .map(String.init)
            .filter { !filler.contains($0) && !$0.allSatisfy(\.isNumber) }
        return words.isEmpty
    }

    private static func perform(_ name: String, input: JSON) async -> ToolOutput {
        var input = input
        if let ask = missingInfo(name, input) { return .text(ask) }
        #if os(macOS)
        // Empfänger VOR der Freigabe in den Kontakten auflösen – die Rückfrage zeigt dann den echten Kontakt,
        // und ein vertauschter oder erfundener Empfänger („WA Hallo Welt“) führt gar nicht erst zum Popup.
        if name == "send_message", input["current_chat"]?.bool != true {
            switch await MacMessages.resolveTarget(input) {
            case .failure(let problem): return .error(problem.message)
            case .success(let target):
                if case .object(var d) = input {
                    d["to"] = .string(target.name)
                    if target.chat { d["current_chat"] = .bool(true) }
                    input = .object(d)
                }
            }
        }
        #endif
        #if os(macOS)
        if let hint = dedicatedToolHint(name, input) { return .error(hint) }
        #endif
        SpotifyService.log("Werkzeug \(name): \(input.prettyString.replacingOccurrences(of: "\n", with: " "))")
        callsThisTurn.append(name)
        // Aufgabe ist schon erledigt und bestätigt → keine weiteren handelnden Schritte (kein doppeltes Senden, kein Neu-Ausführen).
        let observing = name == "task_result" || name == "mac_screenshot" || (name == "mac_ui" && input["action"]?.string == "inspect")
        if let done = taskResult, done.success, !observing,
           name.hasPrefix("mac_") || name == "open_app" || name == "send_message" || name == "browser" || name == "run_shortcut" {
            return .text("Die Aufgabe ist bereits erledigt und bestätigt (\(done.evidence.prefix(160))). Nichts wiederholen – antworte jetzt nur kurz mit dem Ergebnis.")
        }
        #if os(macOS)
        // Dieselbe Nachricht an dieselbe Person nie zweimal – auch nicht nach erneuter Planung
        if name == "send_message", input["send"]?.bool != false, let when = MacMessages.alreadySent(input) {
            taskResult = (true, "bereits gesendet um \(when)")
            return .text("Diese Nachricht wurde bereits um \(when) an \(input["to"]?.string ?? "den Empfänger") gesendet – NICHT nochmal senden. Aufgabe erledigt, antworte jetzt nur kurz.")
        }
        #endif
        // Destruktives oder Unumkehrbares nur nach ausdrücklicher Erlaubnis im Popup – gilt für alle Gehirne.
        if let question = Safety.question(for: name, input: input) {
            guard await ConfirmGate.shared.ask(question) else {
                if ConfirmGate.shared.lastTimedOut {
                    return .error("Nicht ausgeführt: Auf die Rückfrage („\(question.prefix(120))“) kam keine Antwort. Versuche es nicht auf anderem Weg. Sag dem Nutzer in einem Satz, was noch fehlt (z. B. „Die Nachricht an Clemens steht im Feld, ich habe auf deine Bestätigung zum Senden gewartet.“).")
                }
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
                var out = r.isEmpty ? "Keine offenen Erinnerungen." : encode(r)
                if !SituationWatch.shared.reminders.isEmpty { out += "\nAußerdem an Situationen geknüpft:\n" + SituationWatch.shared.summary }
                return .text(out)
            case "situation_reminder":
                return situationReminder(input)
            #if os(macOS)
            case "rewind":
                return await RewindTool.run(input)
            case "whatsapp_react":
                return await MacMessages.react(chat: input["chat"]?.string ?? "", match: input["match"]?.string ?? "", emoji: input["emoji"]?.string ?? "👍")
            case "send_message":
                let out = await MacMessages.run(input)
                if !out.isError, input["send"]?.bool != false {
                    // Gesendet und geprüft = Aufgabe abgeschlossen
                    taskResult = (true, out.content.string ?? "gesendet")
                    return .text((out.content.string ?? "") + "\nAufgabe erledigt und geprüft. Nichts weiter tun – antworte jetzt nur kurz.")
                }
                return out
            #endif
            case "create_reminder":
                // Unlesbare Fälligkeit nicht stillschweigend weglassen – sonst entsteht eine Erinnerung ohne Hinweis.
                let due = try optionalDate(input["due"])
                return .text(try await CalendarService.shared.createReminder(title: input["title"]?.string ?? "", due: due))
            case "edit_reminder":
                let due = try optionalDate(input["due"])
                return .text(try await CalendarService.shared.editReminder(
                    match: input["match"]?.string ?? "", action: input["action"]?.string ?? "",
                    newTitle: input["new_title"]?.string, due: due))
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
                let raw = input["text"]?.string ?? ""
                guard let text = try await withSecrets(raw, app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "die aktive App") else {
                    return .error("Abgebrochen: Der Nutzer hat das Eintragen der Zugangsdaten nicht erlaubt. Nicht anders versuchen.")
                }
                try await MacControl.typeSlowly(text); return .text(await afterAction("Getippt."))
            case "mac_key":
                // Tastenkürzel gehen an die vordere App – erst die App nach vorne holen, an der gerade gearbeitet wird.
                // (Sonst landet z. B. cmd+w bei einer ganz anderen App und „wirkt nicht“.)
                // Tastenkürzel nie in Apps, die die Anfrage nicht nennt (Claude, Terminal, Xcode …) – dort richten sie Schaden an.
                let keyTarget = lastActedApp ?? inferredApp() ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
                if isProtectedApp(keyTarget) {
                    let hint = hintedApp().map { " Passend wäre „\($0)“ – erst mit mac_apps open nach vorne holen." } ?? ""
                    return .error("Tastenkürzel würden in „\(keyTarget)“ landen – das gehört nicht zur Aufgabe.\(hint)")
                }
                if let app = lastActedApp ?? inferredApp(), let target = try? MacUI.target(app),
                   NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
                    target.unhide(); target.activate()
                    try? await Task.sleep(for: .milliseconds(250))
                }
                try MacControl.key(input["combo"]?.string ?? "")
                return .text(await afterAction("Gedrückt: \(input["combo"]?.string ?? "")."))
            case "mac_scroll":
                try MacControl.scroll(dy: input["lines"]?.int ?? 3); return .text("Gescrollt.")
            case "mac_apps":
                let name = input["name"]?.string ?? ""
                switch input["action"]?.string ?? "open" {
                case "open":
                    if isProtectedApp(name) {
                        let hint = hintedApp().map { " Laut Anfrage bzw. Gelerntem ist „\($0)“ die passende App – nimm die." } ?? ""
                        return .error("„\(name)“ wird für diese Aufgabe nicht benutzt (die Anfrage nennt es nicht).\(hint)")
                    }
                    return .text(await afterAction(try await MacApps.open(name), app: name, wait: 600))
                case "activate":
                    if isProtectedApp(name) {
                        let hint = hintedApp().map { " Laut Anfrage bzw. Gelerntem ist „\($0)“ die passende App – nimm die." } ?? ""
                        return .error("„\(name)“ wird für diese Aufgabe nicht benutzt (die Anfrage nennt es nicht).\(hint)")
                    }
                    return .text(await afterAction(try MacApps.activate(name), app: name))
                case "running": return .text(MacApps.running())
                case "installed": return .text(MacApps.installed(matching: name))
                default: return .error("Unbekannte Aktion. Erlaubt: open, activate, running, installed.")
                }
            case "mac_ui":
                let app = input["app"]?.string ?? inferredApp()
                let ref = input["ref"]?.int ?? Int(input["ref"]?.string ?? "") ?? 0
                let uiAction = input["action"]?.string ?? "inspect"
                let actingOn = uiAction == "inspect" ? (app ?? (try? MacUI.target(nil))?.localizedName ?? "") : MacUI.targetAppName()
                if isProtectedApp(actingOn) {
                    return .error("„\(actingOn)“ gehört nicht zur Aufgabe (nur die vordere App). Nenne die passende App ausdrücklich mit app, z. B. die laut Hinweisen genutzte.")
                }
                switch uiAction {
                case "inspect":
                    let r = try MacUI.inspect(app: app)
                    if let app { lastActedApp = app }
                    return .text(r)
                case "press":
                    let label = MacUI.safetyInfo(ref: ref)?.label ?? ""
                    let l = label.lowercased()
                    let closes = ["close", "schließ", "disconnect", "trenn", "beend", "quit"].contains { l.contains($0) }
                    let opens = !closes && (input["double"]?.bool == true
                        || ["connect", "verbind", "open", "öffn", "start"].contains { l.contains($0) })
                    // Ziel ist Trennen/Schließen, der Schritt würde aber (wieder) öffnen/verbinden → Nutzer entscheidet.
                    if goalIsRemoval && opens {
                        let q = "„\(label.isEmpty ? "Element \(ref)" : label)“ \(input["double"]?.bool == true ? "doppelt anklicken" : "drücken") – das würde vermutlich etwas öffnen oder verbinden, obwohl du trennen/schließen wolltest."
                        guard await ConfirmGate.shared.ask(q) else {
                            return .error("Nicht ausgeführt: Der Schritt hätte das Gegenteil des Ziels bewirkt. Prüfe, ob das Ziel nicht schon erreicht ist (Betroffenes gar nicht vorhanden?), sonst einen trennenden/schließenden Weg wählen.")
                        }
                    }
                    let pressed = try await MacUI.press(ref, double: input["double"]?.bool ?? false)
                    return .text(await afterAction(pressed, app: MacUI.targetAppName()))
                case "set_text":
                    // Ohne Nummer: ins gerade fokussierte Eingabefeld schreiben.
                    let target = ref > 0 ? ref : try MacUI.focusedRef(app: app)
                    let raw = input["text"]?.string ?? ""
                    guard let text = try await withSecrets(raw, app: MacUI.targetAppName()) else {
                        return .error("Abgebrochen: Der Nutzer hat das Eintragen der Zugangsdaten nicht erlaubt. Nicht anders versuchen.")
                    }
                    // Passwortfeld ohne echten Wert (z. B. das Wort „credentials“ oder ein Dateiname)? Nicht eintragen.
                    if text == raw, MacUI.isSecureField(target), !raw.isEmpty, !currentRequest.contains(raw) {
                        return .error("Das ist ein Passwortfeld, „\(raw)“ ist aber kein Passwort. Lies die Datei mit den Zugangsdaten mit mac_files read und setze den gelieferten Platzhalter ⟨geheim:N⟩ ein – oder frag den Nutzer.")
                    }
                    return .text(await afterAction(try await MacUI.setText(target, text, submit: input["submit"]?.bool ?? false,
                                                                         secret: text != raw)))
                case "read": return .text(try MacUI.read(ref))
                case "context_menu": return .text(try await MacUI.contextMenu(ref))
                case "menu":
                    let path = input["path"]?.string ?? ""
                    let r = try await MacUI.menu(app: app, path: path)
                    // Reines Auflisten eines Menüs ändert nichts am Fenster.
                    return .text(path.contains(">") || path.contains("›") ? await afterAction(r) : r)
                default: return .error("Unbekannte Aktion. Erlaubt: inspect, press, set_text, read, menu, context_menu.")
                }
            case "task_result":
                if let a = input["app"]?.string, isProtectedApp(a) {
                    return .error("„\(a)“ gehört nicht zur Aufgabe – ein Beleg aus dieser App zählt nicht. Prüfe in der richtigen App.")
                }
                let ok = input["success"]?.bool ?? false
                taskResult = (ok, input["evidence"]?.string ?? "")
                if let a = input["app"]?.string, !a.isEmpty { lastActedApp = a }
                if ok, let failed = lastStepFailed {
                    taskResult = (false, "letzter Schritt gescheitert")
                    return .error("Nicht bestätigt: Der letzte Schritt ist gescheitert (\(failed)). Das Ziel ist also NICHT erreicht. "
                        + "Behaupte keinen Erfolg – sag dem Nutzer ehrlich in einem Satz, was fehlt.")
                }
                if ok {
                    let now = (try? MacUI.inspect(app: lastActedApp)) ?? ""
                    if failedChecks < 3, let contra = contradictsSuccess(app: lastActedApp, now: now) {
                        failedChecks += 1
                        taskResult = (false, "widerlegt: \(contra)")
                        return .text("Beleg widerspricht: \(contra) "
                            + "Prüfe, ob der letzte Schritt wirklich gewirkt hat (bloßer Fokus zählt nicht), und versuche einen anderen Weg – danach erneut task_result.")
                    }
                    return .text("Bestätigt. Antworte jetzt kurz in ganzen, natürlichen Sätzen mit dem Ergebnis – wie ein Mensch, ohne Labels wie „App:“, „Evidence:“ oder „Ergebnis:“ und ohne task_result-Text.")
                }
                failedChecks += 1
                let now = (try? MacUI.inspect(app: lastActedApp)) ?? ""
                let change = changeSummary(app: lastActedApp, now: now)
                let criterion = successCriterion.map { "Erfolgskriterium: \($0)\n" } ?? ""
                if failedChecks >= 3 {
                    return .text(criterion + change + "\nStopp: drei Heilversuche sind genug. Nichts weiter ausprobieren und nicht eskalieren – sag dem Nutzer kurz, was du siehst und frag, wie er es meint.")
                }
                return .text(criterion + change + """

                    Prüfe ZUERST die Veränderung: Zeigt sie das Ziel schon (bei Trennen/Schließen/Löschen: das Gesuchte ist VERSCHWUNDEN)? Dann task_result success:true.
                    Sonst heilen – aber: nie das Gegenteil des Ziels tun (nach Trennen nicht neu verbinden/öffnen, nach Schließen nicht wieder öffnen) \
                    und nie mehr als verlangt (keine App beenden, nichts löschen, wenn nur eine Sitzung/ein Tab gemeint ist). \
                    Nächster Versuch: ein anderer, gleich großer Weg (anderes Element, return, Menü, Kürzel). Danach erneut task_result.
                    """)
            case "mac_files":
                return .text(try await MacFiles.run(action: input["action"]?.string ?? "find", query: input["query"]?.string,
                                                    folder: input["folder"]?.string, path: input["path"]?.string,
                                                    app: input["app"]?.string))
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

    /// Leer/fehlend → nil, sonst muss es lesbar sein (Fehler statt stillschweigend ohne Datum).
    static func optionalDate(_ value: JSON?) throws -> Date? {
        guard let s = value?.string, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return try date(value)
    }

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
