import Foundation
#if os(iOS) && canImport(AlarmKit)
import AlarmKit
#endif

/// Wecker per Sprache: stellen, ändern, an/aus, löschen, auflisten und laufende Nachwecker stoppen.
/// Genutzt vom Werkzeug `manage_alarms` (alle Modelle) und vom Direktbefehl „stopp die Nachwecker“.
@MainActor
enum AlarmControl {

    // MARK: Werkzeug

    static func run(action: String, time: String?, repeatRule: String?, date: String?, label: String?, newTime: String?) async -> String {
        #if os(iOS) && canImport(AlarmKit)
        guard #available(iOS 26.0, *) else { return "Wecker brauchen iOS 26." }
        let store = AlarmStore.shared
        switch action.lowercased() {
        case "list":
            return list()
        case "set":
            guard let (h, m) = time.flatMap(parseTime) else { return "Fehler: Uhrzeit fehlt (HH:mm)." }
            var a = WakeAlarm(hour: h, minute: m)
            // Ein konkretes Datum („morgen“) heißt immer einmalig – auch wenn ein Modell zusätzlich „täglich“ schickt
            if let d = parseDate(date) { a.days = []; a.date = d } else { a.days = parseDays(repeatRule ?? "") ?? [] }
            a.label = label ?? ""
            await store.upsert(a)
            if !store.lastError.isEmpty { return "Fehler: \(store.lastError)" }
            return "Wecker gestellt: \(a.timeText), \(a.repeatText)."
        case "enable", "disable":
            let hits = find(time)
            guard !hits.isEmpty else { return notFound(time) }
            for a in hits { await store.setEnabled(a.id, action == "enable") }
            return "Wecker \(hits.map(\.timeText).joined(separator: ", ")) \(action == "enable" ? "eingeschaltet" : "ausgeschaltet")."
        case "safewake_on", "safewake_off":
            let hits = find(time)
            guard !hits.isEmpty else { return notFound(time) }
            for var a in hits { a.safeWake = action == "safewake_on"; await store.upsert(a) }
            return "SafeWake für \(hits.map(\.timeText).joined(separator: ", ")) \(action == "safewake_on" ? "an" : "aus")."
        case "change":
            // Nur die genannten Felder ändern, alles andere bleibt wie es ist
            guard var a = find(time).first else { return notFound(time) }
            var changed: [String] = []
            if let (h, m) = newTime.flatMap(parseTime) { a.hour = h; a.minute = m; changed.append("Uhrzeit \(a.timeText)") }
            if let d = parseDate(date) {
                a.days = []; a.date = d; changed.append("einmalig")
            } else if let r = repeatRule, let days = parseDays(r) {
                a.days = days; a.date = nil; changed.append(a.repeatText)
            }
            if let l = label {
                let clean = l.trimmingCharacters(in: .whitespaces)
                a.label = ["-", "keine", "ohne", "leer"].contains(clean.lowercased()) ? "" : clean
                changed.append(a.label.isEmpty ? "ohne Bezeichnung" : "Bezeichnung „\(a.label)“")
            }
            guard !changed.isEmpty else { return "Fehler: Was soll am Wecker \(a.timeText) geändert werden?" }
            await store.upsert(a)
            if !store.lastError.isEmpty { return "Fehler: \(store.lastError)" }
            return "Wecker geändert – \(changed.joined(separator: ", "))."
        case "delete":
            let hits = find(time)
            guard !hits.isEmpty else { return notFound(time) }
            for a in hits { store.delete(a.id) }
            return "Wecker \(hits.map(\.timeText).joined(separator: ", ")) gelöscht."
        case "stop_followups":
            return stopFollowUps()
        default:
            return "Fehler: unbekannte Aktion „\(action)“."
        }
        #else
        return "Wecker gibt es nur auf iPhone und iPad."
        #endif
    }

    static func list() -> String {
        let all = AlarmStore.shared.alarms
        guard !all.isEmpty else { return "Keine Wecker gestellt." }
        return all.map { a in
            var s = "\(a.timeText), \(a.repeatText), \(a.enabled ? "an" : "aus")"
            if a.safeWake { s += ", SafeWake" }
            if !a.label.isEmpty { s += ", „\(a.label)“" }
            return s
        }.joined(separator: "; ")
    }

    // MARK: Direktbefehle für einzelne Änderungen

    /// Alle Uhrzeiten in einem Satz, in Reihenfolge („von 7 auf halb acht“ → 07:00, 07:30).
    static func times(in t: String) -> [String] {
        let words = ["eins": 1, "ein": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
                     "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12]
        let p = #"halb (\p{L}+|\d{1,2})|viertel (nach|vor) (\p{L}+|\d{1,2})|\b\d{1,2}(?:[:.]\d{2}|\s*uhr\s*\d{1,2}\b)?|\b(?:um|auf|von|für) (eins|zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn|elf|zwölf)\b"#
        guard let re = try? NSRegularExpression(pattern: p) else { return [] }
        let ns = t as NSString
        return re.matches(in: t, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let s = ns.substring(with: m.range)
            let toks = s.split(separator: " ").map(String.init)
            func n(_ x: String) -> Int? { Int(x) ?? words[x] }
            var h: Int?, mm = 0
            if s.hasPrefix("halb"), let v = n(toks[1]) { h = (v + 23) % 24; mm = 30 }
            else if s.hasPrefix("viertel nach"), let v = n(toks[2]) { h = v; mm = 15 }
            else if s.hasPrefix("viertel vor"), let v = n(toks[2]) { h = (v + 23) % 24; mm = 45 }
            else if let w = toks.last, words[w] != nil, toks.count == 2 { h = words[w] }
            else {
                let d = s.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
                h = Int(d[0]); mm = d.count > 1 ? Int(d[1]) ?? 0 : 0
            }
            guard let hh = h, (0..<24).contains(hh), (0..<60).contains(mm) else { return nil }
            return String(format: "%02d:%02d", hh, mm)
        }
    }

    /// Erkennt eindeutige Änderungen an bestehenden Weckern: SafeWake an/aus, Bezeichnung, an/aus, löschen,
    /// verschieben, Wiederholung, auflisten. Liefert die Werkzeug-Aktion oder nil (→ Modell).
    static func matchEdit(_ raw: String) -> (action: String, time: String?, repeatRule: String?, date: String?, label: String?, newTime: String?)? {
        let t = raw.lowercased()
            .replacingOccurrences(of: "[,!?]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard t.contains("wecker") else { return nil }
        if mentionsFollowUp(t) { return nil }
        if t.range(of: #"\b(welche|zeig|liste|was für) .*wecker|wecker .*(hab|gestellt) ich"#, options: .regularExpression) != nil {
            return ("list", nil, nil, nil, nil, nil)
        }
        let ts = times(in: t)
        let first = ts.first
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }

        if t.contains("safewake") || t.contains("safe wake") || t.contains("aufstehkontrolle") {
            if has(#"\b(aus|ab|deaktivier\w*|ausschalt\w*|weg|ohne|entfern\w*)\b"#) { return ("safewake_off", first, nil, nil, nil, nil) }
            if has(#"\b(an|ein|aktivier\w*|einschalt\w*|mit|hinzu)\b"#) { return ("safewake_on", first, nil, nil, nil, nil) }
            return nil
        }
        // Bezeichnung: „Nenn den Wecker um 7 Frühschicht“, „Beschreibung vom Wecker um 7: Uni“
        if has(#"\b(nenn\w*|benenn\w*|bezeichnung|beschreibung|titel|namen?)\b"#) {
            var label: String?
            if let q = raw.range(of: #"[„“"'‚‘»«]([^„“"'‚‘»«]+)[„“"'‚‘»«]"#, options: .regularExpression) {
                label = String(raw[q]).trimmingCharacters(in: CharacterSet(charactersIn: "„“\"'‚‘»« "))
            } else if let r = raw.range(of: #"(?i)\b(?:namen|titel)\s+(.+)$"#, options: .regularExpression) {
                label = String(raw[r]).replacingOccurrences(of: #"(?i)^(namen|titel)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
            } else if let r = raw.range(of: #"(?i)(?:\bin|\bals|:|\bzu)\s+(.+)$"#, options: .regularExpression) {
                label = String(raw[r]).replacingOccurrences(of: #"(?i)^(in|als|:|zu)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
            } else if has(#"\b(entfern\w*|lösch\w*|ohne)\b"#) { label = "-" }
            guard let l = label, !l.isEmpty, times(in: l.lowercased()).isEmpty || l == "-" else { return nil }
            return ("change", first, nil, nil, l, nil)
        }
        if has(#"\b(lösch\w*|entfern\w*)\b"#) { return ("delete", first, nil, nil, nil, nil) }
        if has(#"\b(verschieb\w*|verleg\w*)\b|\bvon .* auf\b"#), ts.count >= 2 { return ("change", ts[0], nil, nil, nil, ts[1]) }
        if has(#"\b(deaktivier\w*|ausschalt\w*|aus$|aus machen|abstell\w*)\b|\baus\b$"#) { return ("disable", first, nil, nil, nil, nil) }
        if has(#"\b(aktivier\w*|einschalt\w*|an$|wieder an|ein$)\b"#) { return ("enable", first, nil, nil, nil, nil) }
        if has(#"\b(änder\w*|mach|stell|setz)\b"#), !has(#"\b(neu\w*|einen|nen)\b"#) {
            if let rep = ["täglich", "werktags", "wochenende", "einmalig"].first(where: { t.contains($0) }) {
                return ("change", first, rep, nil, nil, nil)
            }
            if ts.count >= 2 { return ("change", ts[0], nil, nil, nil, ts[1]) }
        }
        return nil
    }

    static func confirm(_ result: String) -> String {
        result.hasPrefix("Fehler") ? result.replacingOccurrences(of: "Fehler: ", with: "Das hat nicht geklappt: ") : result
    }

    // MARK: Direktbefehl „Stell mir einen Wecker …“

    struct SetRequest: Equatable { var time: String; var repeatRule: String; var date: String?; var safeWake: Bool }

    /// Erkennt eindeutige Weckwünsche ohne Modell: „Stell mir einen Wecker für morgen um 9“, „Weck mich um halb sieben“,
    /// „Wecker um 6:30 werktags mit SafeWake“. Alles andere (ändern, löschen, unklar) geht ans Modell.
    static func matchSet(_ raw: String) -> SetRequest? {
        let t = raw.lowercased()
            .replacingOccurrences(of: "[,!?„“\"]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let wantsAlarm = t.range(of: #"^(oskar |bitte |kannst du |könntest du )*(stell|setz|mach|erstell|leg|weck)\w*\b.*\b(wecker|mich)\b|^(neuer |einen )?wecker (für|um|auf)\b"#, options: .regularExpression) != nil
        let other = t.range(of: #"\b(lösch|entfern|aus\b|ausschalt|deaktivier|verschieb|änder|statt|nachwecker|welche|liste)"#, options: .regularExpression) != nil
        // Konkrete Kalenderdaten („am 3. Dezember“) dem Modell überlassen
        let calendarDate = t.range(of: #"\b\d{1,2}\.\s?(\d|jan|feb|mär|apr|mai|jun|jul|aug|sep|okt|nov|dez)|\b(januar|februar|märz|april|juni|juli|august|september|oktober|november|dezember)\b"#, options: .regularExpression) != nil
        guard wantsAlarm, !other, !calendarDate else { return nil }

        var hour: Int?, minute = 0
        let words = ["eins": 1, "ein": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
                     "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12]
        func num(_ s: String) -> Int? { Int(s) ?? words[s] }
        if let r = t.range(of: #"halb (\w+)"#, options: .regularExpression),
           let n = num(String(t[r].dropFirst(5))) { hour = (n + 11) % 12 + (n > 12 ? 12 : 0); minute = 30; if hour == 0 { hour = 12 } }
        else if let r = t.range(of: #"viertel nach (\w+)"#, options: .regularExpression),
                let n = num(String(t[r].split(separator: " ").last!)) { hour = n; minute = 15 }
        else if let r = t.range(of: #"viertel vor (\w+)"#, options: .regularExpression),
                let n = num(String(t[r].split(separator: " ").last!)) { hour = (n + 23) % 24; minute = 45 }
        else if let r = t.range(of: #"\b(\d{1,2})(?:[:.](\d{2})|\s*uhr\s*(\d{1,2})\b)?"#, options: .regularExpression) {
            let parts = t[r].components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
            hour = Int(parts[0]); minute = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        } else if let r = t.range(of: #"um (\w+)( uhr)?\b"#, options: .regularExpression),
                  let n = num(String(t[r].split(separator: " ")[1])) { hour = n }
        guard let h = hour, (0..<24).contains(h), (0..<60).contains(minute) else { return nil }
        // „abends“/„nachmittags“ bei kleinen Zahlen → +12
        let pm = t.range(of: #"\b(abends|nachmittags|am abend|am nachmittag)\b"#, options: .regularExpression) != nil
        let hh = pm && h < 12 ? h + 12 : h

        var rule = ""
        if t.range(of: #"\b(täglich|jeden tag|immer)\b"#, options: .regularExpression) != nil { rule = "täglich" }
        else if t.range(of: #"\b(werktags|wochentags|unter der woche|montags? bis freitags?)\b"#, options: .regularExpression) != nil { rule = "werktags" }
        else if t.range(of: #"\b(am wochenende|wochenends|samstags? und sonntags?)\b"#, options: .regularExpression) != nil { rule = "wochenende" }
        else {
            let names = [("montag", "mo"), ("dienstag", "di"), ("mittwoch", "mi"), ("donnerstag", "do"), ("freitag", "fr"), ("samstag", "sa"), ("sonntag", "so")]
            let weekly = names.filter { t.contains("\($0.0)s") || t.contains("jeden \($0.0)") }.map(\.1)
            if !weekly.isEmpty { rule = weekly.joined(separator: ",") }
        }
        var date: String?
        if rule.isEmpty {
            if t.contains("übermorgen") { date = "übermorgen" } else if t.contains("morgen") && !t.contains("morgens") { date = "morgen" }
            else if t.contains("heute") { date = "heute" }
        }
        let safe = t.contains("safewake") || t.contains("safe wake")
        return SetRequest(time: String(format: "%02d:%02d", hh, minute), repeatRule: rule, date: date, safeWake: safe)
    }

    /// Führt einen erkannten Weckwunsch aus und liefert eine kurze Bestätigung.
    static func runSet(_ r: SetRequest) async -> String {
        let result = await run(action: "set", time: r.time, repeatRule: r.repeatRule, date: r.date, label: nil, newTime: nil)
        if r.safeWake, !result.hasPrefix("Fehler") { _ = await run(action: "safewake_on", time: r.time, repeatRule: nil, date: nil, label: nil, newTime: nil) }
        return result.hasPrefix("Fehler") ? result.replacingOccurrences(of: "Fehler: ", with: "Das hat nicht geklappt: ")
            : result.replacingOccurrences(of: "Wecker gestellt: ", with: "Okay, Wecker gestellt: ") + (r.safeWake ? " Mit SafeWake." : "")
    }

    // MARK: Nachwecker

    /// Gibt es gerade eine laufende SafeWake-Kontrolle oder einen gestellten Nachwecker?
    static var hasFollowUps: Bool {
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            if WakeCheck.shared.active || UserDefaults.standard.string(forKey: "safeWakeFallbackID") != nil { return true }
            let known = Set(AlarmStore.shared.alarms.map(\.id))
            return ((try? AlarmManager.shared.alarms) ?? []).contains { !known.contains($0.id) }
        }
        #endif
        return false
    }

    /// Stoppt alle Nachwecker – auch einen, der gerade klingelt – und beendet die laufende Kontrolle.
    @discardableResult
    static func stopFollowUps() -> String {
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            var count = WakeCheck.shared.stopAll() ? 1 : 0
            let known = Set(AlarmStore.shared.alarms.map(\.id))
            for a in (try? AlarmManager.shared.alarms) ?? [] where !known.contains(a.id) {
                try? AlarmManager.shared.stop(id: a.id)
                try? AlarmManager.shared.cancel(id: a.id)
                count += 1
            }
            return count == 0 ? "Es sind gerade keine Nachwecker aktiv." : "Alle Nachwecker sind gestoppt."
        }
        #endif
        return "Nachwecker gibt es nur auf iPhone und iPad."
    }

    /// Direktbefehl ohne Modell: „Stopp die Nachwecker“, „Nachwecker aus“, „keine Nachwecker mehr“.
    /// Die Spracherkennung macht aus „Nachwecker“ gern „Nachtwecker“, „nach Wecker“, „Nacht-Wecker“ …
    static let followUpWord = #"nach\s*-?\s*t?\s*-?\s*wecker|nachweck|folge\s*-?\s*wecker|(zweit|weiter|erneut|nächst)\w*\s+wecker"#

    static func mentionsFollowUp(_ t: String) -> Bool {
        t.lowercased().range(of: followUpWord, options: .regularExpression) != nil
    }

    static func matchesStop(_ raw: String) -> Bool {
        let t = raw.lowercased()
        let stopVerb = t.range(of: #"(stopp|stop|beend|halt|\baus\b|abschalt|ausschalt|deaktivier|lösch|absag|keine|abbrech|cancel|ruhe|still|weg)"#, options: .regularExpression) != nil
        let turnOn = t.range(of: #"\b(einschalt\w*|aktivier\w*|an)\b"#, options: .regularExpression) != nil
        guard stopVerb, !turnOn else { return false }
        if mentionsFollowUp(t) { return true }
        // „Stopp SafeWake“ (ohne bestimmten Wecker) beendet die laufende Kontrolle
        if (t.contains("safewake") || t.contains("safe wake")), AlarmControl.times(in: t).isEmpty, !t.contains("beim wecker") { return true }
        // Laufen gerade Nachwecker, reicht „Stopp den Wecker“ / „Wecker aus“ ohne Uhrzeit
        if hasFollowUps, t.contains("wecker"), AlarmControl.times(in: t).isEmpty { return true }
        return false
    }

    // MARK: Parsen

    static func parseTime(_ s: String) -> (Int, Int)? {
        let parts = s.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "uhr", with: "")
            .replacingOccurrences(of: ".", with: ":")
            .split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let h = Int(parts.first ?? ""), (0..<24).contains(h) else { return nil }
        let m = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        return (0..<60).contains(m) ? (h, m) : nil
    }

    /// „täglich“, „werktags“, „wochenende“, „einmalig“ oder Tage wie „mo,mi,fr“. Leer/einmalig → [].
    static func parseDays(_ s: String) -> [Int]? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("einmal") || t == "once" { return [] }
        if t.hasPrefix("tägl") || t.hasPrefix("jeden tag") || t == "daily" { return Array(1...7) }
        if t.hasPrefix("werktag") || t.hasPrefix("wochentag") || t == "weekdays" { return [1, 2, 3, 4, 5] }
        if t.hasPrefix("wochenend") || t == "weekend" { return [6, 7] }
        let names = ["mo": 1, "di": 2, "mi": 3, "do": 4, "fr": 5, "sa": 6, "so": 7]
        let days = t.split(whereSeparator: { ", ;/".contains($0) || $0 == "u" })
            .compactMap { names[String($0.prefix(2))] }
        return days.isEmpty ? nil : Array(Set(days)).sorted()
    }

    static func parseDate(_ s: String?) -> Date? {
        guard let s = s?.lowercased().trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let cal = Calendar.current
        if s == "heute" || s == "today" { return cal.startOfDay(for: Date()) }
        if s == "morgen" || s == "tomorrow" { return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) }
        if s == "übermorgen" { return cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: Date())) }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    private static func find(_ time: String?) -> [WakeAlarm] {
        let all = AlarmStore.shared.alarms
        guard let (h, m) = time.flatMap(parseTime) else { return all.count == 1 ? all : [] }
        return all.filter { $0.hour == h && $0.minute == m }
    }

    private static func notFound(_ time: String?) -> String {
        "Fehler: Keinen passenden Wecker gefunden\(time.map { " für \($0)" } ?? ""). Gestellt sind: \(list())"
    }
}
