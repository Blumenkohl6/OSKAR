import Foundation
#if os(macOS)
import AppKit
#endif

/// Entscheidet vor jedem Werkzeugaufruf, ob er destruktiv oder unumkehrbar sein kann
/// (löschen, senden, kaufen, überschreiben, beliebige Skripte …). Dann fragt `ConfirmGate` den Nutzer.
/// Im Zweifel wird gefragt – lieber einmal zu viel als eine gelöschte Datei oder eine gesendete Nachricht.
@MainActor
enum Safety {
    /// Wörter auf Tasten, Menüpunkten und in Dialogen, die auf etwas Unumkehrbares hindeuten.
    static let riskyWords = #"(?i)(lösch|delete|entfern|remove|papierkorb|trash|leeren|empty|senden|send|abschicken|absenden|submit|antwort(en)? an alle|reply|weiterleiten|forward|veröffentlich|publish|posten|post\b|teilen|share|kauf|buy|bezahl|pay\b|bestell|order|purchase|checkout|zur kasse|abonnier|subscribe|kündig|cancel subscription|überweis|transfer|ersetzen|replace|überschreib|overwrite|verwerfen|discard|nicht sichern|don.t save|zurücksetzen|reset|wiederherstell|restore|formatier|erase|löschen|deinstall|uninstall|abmelden|sign out|log ?out|ausschalten|shut ?down|neustart|restart|beenden erzwingen|force quit|annehmen|accept|bestätig|confirm|archivier|archive|verschieb|move to)"#

    /// Apps, in denen Enter/Return eine Nachricht abschickt.
    static let messagingApps: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
        "com.hnc.Discord", "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams",
        "org.whispersystems.signal-desktop", "com.apple.mail", "com.microsoft.Outlook", "com.facebook.archon",
        "com.apple.FaceTime", "com.readdle.smartemail-Mac", "it.bloop.airmail2", "com.google.Chrome", "com.apple.Safari",
    ]

    // MARK: - Was der Nutzer in dieser Anfrage ausdrücklich will

    /// Arten unumkehrbarer Aktionen, die ein ausdrücklicher Auftrag bereits erlaubt.
    /// Geld (kaufen, bezahlen, bestellen, überweisen, abonnieren) gehört NICHT dazu – das wird immer gefragt.
    enum Intent { case send, delete, quit }

    static let moneyWords = #"(?i)(kauf|buy|bezahl|pay\b|bestell|order|purchase|checkout|zur kasse|abonnier|subscribe|kündig|cancel subscription|überweis|transfer)"#

    /// Hat der Nutzer genau diese Art Aktion in seiner aktuellen Anfrage verlangt?
    static func requested(_ intent: Intent, in request: String? = nil) -> Bool {
        let r = (request ?? ToolBox.currentRequest).lowercased()
        switch intent {
        case .send:
            // „nur vorbereiten“, „noch nicht abschicken“, „Entwurf“, „ich schicke selbst“ → nicht abschicken
            if r.range(of: #"(nicht|nie|kein\w*) (sofort |gleich |direkt )?(ab)?(schick|send|versend)|noch nicht|nur (als )?(entwurf|vorbereit|eintipp|reinschreib|schreiben)|\bnur (ein|rein)\b|entwurf|draft|ohne (es |sie |ihn )?(zu )?(ab)?(senden|schicken)|selbst (ab)?(schick|send)|ich (ab)?schick\w* (es |sie |ihn |das |die )?(selbst|selber)"#,
                       options: .regularExpression) != nil { return false }
            // Mitteilen an jemanden: „frag Max, ob …“, „sag Anna, dass …“, „antworte Paul“, „richte … aus“
            if r.range(of: #"\b(antworte\w*|beantworte\w*|gratulier\w*|bedank\w*|reply)\b|frag\w* (?!mich\b)\w+\b.*\b(ob|wann|wie|wo|was|wer|warum|wieso|nach)\b|sag\w* (?!mir\b|uns\b)\w+\b.*\b(dass|bescheid)\b|richte\b.*\baus\b|teil\w* (?!mir\b|uns\b)\w+\b.*\bmit\b|melde dich|tell \w+|\b(mail|e-mail|nachricht|whatsapp|whats app|sms|imessage) an (?!mich\b)\w+"#,
                       options: .regularExpression) != nil { return true }
            // „schreib/schick/send …“ zählt nur, wenn es um eine Nachricht an jemanden geht –
            // nicht „schreib mir einen Text“, „schreib das in meine Notizen“. Bloß „WhatsApp“ erwähnen (öffnen, vorlesen) reicht nie.
            guard r.range(of: #"\b(schreib|schrieb|schick|send|versend|text|message)\w*\b"#, options: .regularExpression) != nil else { return false }
            let toSomeone = r.range(of: #"\b(schreib|schrieb|schick|send|versend|text|message)\w* (?!mir\b|uns\b|das\b|dies\w*\b|es\b|in\b|ins\b|einen text\b|ein gedicht\b)\w+"#,
                                    options: .regularExpression) != nil
            let channel = r.range(of: #"nachricht|whatsapp|imessage|\bsms\b|e-?mail|\bmail\b|telegram|signal|slack|teams|discord|\bchat\b|\ban (\w+)\b|foto|bild|datei|link|standort|dokument|pdf"#,
                                  options: .regularExpression) != nil
            return toSomeone && channel || r.range(of: #"\b(schreib|schick|send)\w* (\w+ )?(eine |ne )?(nachricht|whatsapp|sms|mail|e-mail|imessage)"#, options: .regularExpression) != nil
        case .delete:
            if r.range(of: #"(nicht|nie) (lösch|entfern)"#, options: .regularExpression) != nil { return false }
            return r.range(of: #"(lösch|entfern|wegmach|weg mach|wegwerf|papierkorb|leer|nicht mehr (an|daran|wegen)?.*erinner|brauch\w* .*nicht mehr|vergiss|delete|remove|trash|clear)"#,
                           options: .regularExpression) != nil
        case .quit:
            return r.range(of: #"(beend|schließ|schliess|mach\w* .*\bzu\b|quit|close)"#, options: .regularExpression) != nil
        }
    }

    /// Riskantes Wort auf einer Taste → so muss es im Auftrag vorkommen (auch umschrieben).
    private static let synonyms: [String: String] = [
        "^(weiterleiten|forward)$": #"weiterleit|leit\w*\b.*\bweiter|forward"#,
        "^(archivier|archive)$": #"archivier|archive"#,
        "^(verschieb|move to)$": #"verschieb|move|\bleg\w* .*\b(in|nach)\b"#,
        "^(ersetzen|replace|überschreib|overwrite)$": #"ersetz|überschreib|replace|overwrite"#,
        "^(teilen|share|posten|post|veröffentlich|publish)$": #"\bteil|share|post|veröffentlich|publish"#,
        "^(abmelden|sign out|log ?out)$": #"abmeld|log ?out|sign out"#,
        "^(verwerfen|discard|nicht sichern|don.t save)$": #"verwerf|nicht (speicher|sicher)|ohne (zu )?speicher|discard|don.?t save"#,
        "^(ausschalten|shut ?down)$": #"ausschalt|herunterfahr|shut ?down"#,
        "^(neustart|restart)$": #"neustart|neu start|restart"#,
        "^(zurücksetzen|reset|wiederherstell|restore)$": #"zurücksetz|reset|wiederherstell|restore"#,
    ]

    /// Ist jedes riskante Wort in diesem Tasten-/Menü-/Dialogtext vom Auftrag gedeckt?
    static func coveredByRequest(_ text: String) -> Bool {
        if text.range(of: moneyWords, options: .regularExpression) != nil { return false }
        guard let re = try? NSRegularExpression(pattern: riskyWords) else { return false }
        let ns = text as NSString
        let request = ToolBox.currentRequest.lowercased()
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range).lowercased()
            if word.range(of: #"^(send|senden|abschicken|absenden|submit|antwort|antworten|reply|weiterleiten|forward|teilen|share|posten|post|veröffentlich|publish)$"#, options: .regularExpression) != nil {
                return false // nach außen: immer Freigabe
            } else if word.range(of: #"^(lösch|löschen|delete|entfern|remove|papierkorb|trash|leeren|empty)$"#, options: .regularExpression) != nil {
                if !requested(.delete) { return false }
            } else if word.range(of: #"^(bestätig|confirm|annehmen|accept)$"#, options: .regularExpression) != nil {
                // „Bestätigen“ ist gedeckt, wenn der Dialog zur beauftragten Aktion gehört (dann steht deren Wort mit im Text)
                if !requested(.delete) && !request.contains(word) { return false }
            } else if let syn = synonyms.first(where: { word.range(of: $0.key, options: .regularExpression) != nil })?.value {
                if request.range(of: syn, options: .regularExpression) == nil { return false }
            } else if !request.contains(word) {
                return false // alles Übrige nur, wenn genau so verlangt
            }
        }
        return true
    }

    /// Frage an den Nutzer oder nil, wenn der Aufruf unbedenklich ist – oder genau so beauftragt wurde.
    static func question(for name: String, input: JSON) -> String? {
        guard let q = rawQuestion(for: name, input: input) else { return nil }
        // Kurzbefehl, den der Nutzer beim Namen genannt hat → genau dieser ist beauftragt
        if name == "run_shortcut", let n = input["name"]?.string?.lowercased(), n.count >= 3,
           ToolBox.currentRequest.lowercased().contains(n) {
            SpotifyService.log("Ohne Rückfrage, weil ausdrücklich beauftragt: Kurzbefehl „\(n)“")
            return nil
        }
        // Nach außen (Nachrichten, Mails, Posts) geht nie etwas ohne Freigabe – auch wenn ausdrücklich verlangt.
        if let intent = coveredIntent(name, input), intent != .send, requested(intent) {
            SpotifyService.log("Ohne Rückfrage, weil ausdrücklich beauftragt: \(q.replacingOccurrences(of: "\n", with: " "))")
            return nil
        }
        return q
    }

    /// Welche Art Aktion ein Werkzeugaufruf ist (nil = nur per Rückfrage).
    private static func coveredIntent(_ name: String, _ input: JSON) -> Intent? {
        switch name {
        case "manage_alarms", "edit_reminder", "forget_fact": return .delete
        case "send_message": return .send
        #if os(macOS)
        case "mac_ui":
            if input["action"]?.string == "set_text" { return .send }
            return nil // press/menu: werden beim Erkennen schon gegen den Auftrag geprüft
        case "mac_key":
            let combo = (input["combo"]?.string ?? "").lowercased()
            if combo.hasSuffix("q") { return .quit }
            if combo.hasSuffix("delete") || combo.hasSuffix("backspace") { return .delete }
            return .send
        case "mac_type": return .send
        #endif
        default: return nil
        }
    }

    private static func rawQuestion(for name: String, input: JSON) -> String? {
        switch name {
        case "manage_alarms":
            if input["action"]?.string == "delete" {
                return "Wecker \(input["time"]?.string ?? "") löschen."
            }
        case "edit_reminder":
            if input["action"]?.string == "delete" {
                return "Erinnerung „\(input["match"]?.string ?? "")“ löschen."
            }
        case "forget_fact":
            return "Gemerkte Notiz über dich vergessen: „\(input["text"]?.string ?? "")“."
        case "whatsapp_react":
            return "Empfänger: Chat „\(input["chat"]?.string ?? "")“ (WhatsApp)\nReaktion \(input["emoji"]?.string ?? "") auf die Nachricht „\(clip(input["match"]?.string ?? "", 120))“"
        case "send_message":
            if input["send"]?.bool != false {
                let app = (input["app"]?.string ?? "whatsapp").lowercased().contains("imessage") ? "iMessage" : "WhatsApp"
                return "Empfänger: \(input["to"]?.string ?? "der offene Chat") (\(app))\nNachricht: „\(clip(input["text"]?.string ?? "", 300))“"
            }
        #if os(macOS)
        case "run_shortcut":
            if input["action"]?.string != "list" {
                let arg = input["input"]?.string.map { " mit Eingabe „\(clip($0, 120))“" } ?? ""
                return "Kurzbefehl „\(input["name"]?.string ?? "")“ ausführen\(arg). Was er tut, kann OSKAR nicht prüfen."
            }
        case "mac_applescript":
            let script = input["script"]?.string ?? ""
            if appleScriptChangesThings(script) {
                return "AppleScript ausführen, das Daten oder Apps verändern kann:\n\n\(clip(script, 700))"
            }
        case "mac_ui":
            switch input["action"]?.string ?? "" {
            case "press":
                let ref = input["ref"]?.int ?? Int(input["ref"]?.string ?? "") ?? 0
                if let info = MacUI.safetyInfo(ref: ref), isRisky(info.label + " " + info.dialog),
                   !coveredByRequest(info.label + " " + info.dialog) {
                    return "In \(info.app) auf „\(info.label)“ klicken." + (info.dialog.isEmpty ? "" : "\nDialog: „\(info.dialog)“")
                }
            case "menu":
                let path = input["path"]?.string ?? ""
                if path.contains(">") || path.contains("›"), isRisky(path), !coveredByRequest(path) {
                    return "In \(appName(input["app"]?.string)) den Menüpunkt „\(path)“ wählen."
                }
            case "set_text":
                if input["submit"]?.bool == true, let app = frontTarget(input["app"]?.string), isMessaging(app) {
                    return "In \(app.localizedName ?? "der App") Text eingeben und abschicken:\n„\(clip(input["text"]?.string ?? "", 300))“"
                }
            default: break
            }
        case "mac_click":
            let p = MacControl.screenPoint(x: input["x"]?.double ?? 0, y: input["y"]?.double ?? 0)
            if let info = MacUI.safetyInfo(at: p), isRisky(info.label + " " + info.dialog),
               !coveredByRequest(info.label + " " + info.dialog) {
                return "In \(info.app) auf „\(info.label)“ klicken." + (info.dialog.isEmpty ? "" : "\nDialog: „\(info.dialog)“")
            }
        case "mac_key":
            let combo = (input["combo"]?.string ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            let mods = Set(combo.split(separator: "+").dropLast().map(String.init))
            let key = combo.split(separator: "+").last.map(String.init) ?? ""
            let cmd = mods.contains("cmd") || mods.contains("command")
            let front = frontTarget(nil)
            let appText = front?.localizedName ?? "der vordersten App"
            if cmd, ["delete", "backspace"].contains(key) {
                return "In \(appText) „\(combo)“ drücken – das löscht bzw. verschiebt in den Papierkorb."
            }
            if cmd, key == "q" { return "\(appText) mit cmd+q beenden (ungesicherte Änderungen können verloren gehen)." }
            if cmd, mods.contains("shift"), key == "d" { return "In \(appText) „\(combo)“ drücken – das sendet in Mail die Nachricht." }
            if ["return", "enter"].contains(key), mods.isEmpty || mods == ["cmd"], let front, isMessaging(front),
               !MacUI.focusIsSearch(pid: front.processIdentifier) {
                return "In \(appText) „\(combo)“ drücken – das schickt dort vermutlich eine Nachricht ab."
            }
        case "mac_type":
            let text = input["text"]?.string ?? ""
            if text.contains("\n") || text.contains("\r"), let front = frontTarget(nil), isMessaging(front),
               !MacUI.focusIsSearch(pid: front.processIdentifier) {
                return "In \(front.localizedName ?? "der App") Text mit Zeilenumbruch tippen – das schickt ihn vermutlich ab:\n„\(clip(text, 300))“"
            }
        #endif
        default: break
        }
        return nil
    }

    static func isRisky(_ text: String) -> Bool {
        text.range(of: riskyWords, options: .regularExpression) != nil
    }

    #if os(macOS)
    /// AppleScript, das nur liest (get/count/return, lokale Variablen), läuft ohne Rückfrage.
    /// Alles, was Eigenschaften setzt, Objekte anlegt/löscht/verschiebt, sendet, Tasten simuliert oder Shell-Befehle startet, wird gefragt.
    static func appleScriptChangesThings(_ script: String) -> Bool {
        let s = script.lowercased()
        let patterns = [
            #"\bdelete\b"#, #"\bremove\b"#, #"\bmove\b"#, #"\bduplicate\b"#, #"\bmake\b"#, #"\bsave\b"#, #"\bclose\b"#,
            #"\bquit\b"#, #"\bsend\b"#, #"\breply\b"#, #"\bforward\b"#, #"\bredirect\b"#, #"\bempty\b"#, #"\berase\b"#,
            #"\beject\b"#, #"\brestart\b"#, #"\bshut down\b"#, #"\blog out\b"#, #"\bsleep\b"#, #"do shell script"#,
            #"\bkeystroke\b"#, #"\bkey code\b"#, #"\bclick\b"#, #"\bperform\b"#, #"\bimport\b"#, #"\bexport\b"#,
            #"\bwrite\b"#, #"\bset eof\b"#, #"\bopen for access\b"#, #"\bdo javascript\b"#, #"\bdo script\b"#,
            #"\brun script\b"#, #"\bload script\b"#, #"\bstore script\b"#, #"\bsystem events\b"#,
            // Eigenschaften setzen („set name of …“, „set the body of …“) – lokale Variablen („set x to …“) sind harmlos.
            #"\bset\s+(?:the\s+)?(?:(?!to\b)\w+\s+){1,3}of\b"#, #"\bset\s+(the\s+)?(selection|volume|clipboard)\b"#,
        ]
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }

    private static func frontTarget(_ name: String?) -> NSRunningApplication? { try? MacUI.target(name) }

    private static func isMessaging(_ app: NSRunningApplication) -> Bool {
        messagingApps.contains(app.bundleIdentifier ?? "")
    }

    private static func appName(_ name: String?) -> String { frontTarget(name)?.localizedName ?? name ?? "der App" }
    #endif

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + " …" : s }
}
