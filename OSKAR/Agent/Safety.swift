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

    /// Frage an den Nutzer oder nil, wenn der Aufruf unbedenklich ist.
    static func question(for name: String, input: JSON) -> String? {
        switch name {
        case "manage_alarms":
            if input["action"]?.string == "delete" {
                return "Wecker \(input["time"]?.string ?? "") löschen."
            }
        case "forget_fact":
            return "Gemerkte Notiz über dich vergessen: „\(input["text"]?.string ?? "")“."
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
                if let info = MacUI.safetyInfo(ref: ref), isRisky(info.label + " " + info.dialog) {
                    return "In \(info.app) auf „\(info.label)“ klicken." + (info.dialog.isEmpty ? "" : "\nDialog: „\(info.dialog)“")
                }
            case "menu":
                let path = input["path"]?.string ?? ""
                if path.contains(">") || path.contains("›"), isRisky(path) {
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
            if let info = MacUI.safetyInfo(at: p), isRisky(info.label + " " + info.dialog) {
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
            if ["return", "enter"].contains(key), let front, isMessaging(front) {
                return "In \(appText) „\(combo)“ drücken – das schickt dort vermutlich eine Nachricht ab."
            }
        case "mac_type":
            let text = input["text"]?.string ?? ""
            if text.contains("\n") || text.contains("\r"), let front = frontTarget(nil), isMessaging(front) {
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
