import Foundation

/// Notizen per Sprache: „Merk dir, dass …“ / „Vergiss, dass …“.
/// Eindeutige Sätze werden direkt erkannt (schnell, ohne Modell); die Modelle haben zusätzlich
/// die Werkzeuge `remember_fact` und `forget_fact` für frei formulierte Wünsche.
enum Memory {
    enum Command: Equatable {
        case remember(String)
        case forget(String)
    }

    static func match(_ raw: String) -> Command? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        for p in ["oskar,", "oskar", "hey oskar,", "hey oskar", "bitte"] {
            if t.lowercased().hasPrefix(p + " ") { t = String(t.dropFirst(p.count + 1)) }
        }
        let lower = t.lowercased()
        let remember = #"^(?:merk(?:e)?|notier(?:e)?|speicher(?:e)?)(?: dir| es dir)?(?: bitte| mal)?[,:]?\s+(.+)$"#
        let rememberEN = #"^(?:remember|note)(?: that)?[,:]?\s+(.+)$"#
        let forget = #"^(?:vergiss|lösch(?:e)?)(?: bitte| mal)?[,:]?\s+(.+)$"#
        if let body = capture(remember, lower, t) ?? capture(rememberEN, lower, t) {
            // Einmalige Dinge mit Zeitbezug sind Erinnerungen, keine Notizen → dem Modell überlassen
            if isOneOff(body) { return nil }
            let s = statement(from: body)
            return s.count >= 3 ? .remember(s) : nil
        }
        if let body = capture(forget, lower, t) {
            let s = body.replacingOccurrences(of: #"^(?:dass|das mit|die notiz|wieder)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            return s.count >= 3 ? .forget(s) : nil
        }
        return nil
    }

    static func isOneOff(_ s: String) -> Bool {
        let p = #"\b(heute|morgen|übermorgen|nachher|später|gleich|tomorrow|today|tonight|um \d|\d{1,2}(:\d{2})? ?uhr|am (montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag)|nächste[nrs]? (woche|monat)|termine?|erinner[a-zäöüß]*)(?![a-zäöüß])"#
        return s.lowercased().range(of: p, options: .regularExpression) != nil
    }

    private static func capture(_ pattern: String, _ lower: String, _ original: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let r = Range(m.range(at: 1), in: original) else { return nil }
        return String(original[r]).trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
    }

    /// „dass ich Vegetarier bin“ → „Ich bin Vegetarier“, „dass meine Freundin Lisa heißt“ → „Meine Freundin heißt Lisa“.
    static func statement(from body: String) -> String {
        var s = body.trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        guard s.lowercased().hasPrefix("dass ") || s.lowercased().hasPrefix("that ") else { return capitalized(s) }
        s = String(s.dropFirst(5))
        var words = s.split(separator: " ").map(String.init)
        guard words.count >= 3, let first = words.first?.lowercased() else { return capitalized(s) }
        // Länge des Subjekts: „ich“ = 1 Wort, „meine Freundin“ = 2 Wörter
        let subject: Int
        if ["ich", "wir", "du", "er", "sie", "es", "man"].contains(first) { subject = 1 }
        else if first.hasPrefix("mein") || first.hasPrefix("unser") || ["der", "die", "das"].contains(first) { subject = 2 }
        else { return capitalized(s) }
        guard words.count > subject + 1 else { return capitalized(s) }
        // Verb steht im Nebensatz am Ende → an Position 2 holen (auch zweiteilig: „gehen kann“ → „kann … gehen“ reicht hier nicht, daher nur das letzte Wort)
        let verb = words.removeLast()
        words.insert(verb, at: subject)
        return capitalized(words.joined(separator: " "))
    }

    private static func capitalized(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }

    // MARK: Speichern / Vergessen

    @discardableResult
    static func remember(_ text: String, topic: Fact.Topic? = nil) -> Fact {
        let f = Fact(text: text, topic: topic ?? Fact.Topic.guess(text))
        var all = Prefs.facts
        // Doppelte vermeiden
        if let i = all.firstIndex(where: { similarity($0.text, text) > 0.85 }) { all[i] = f } else { all.append(f) }
        Prefs.facts = all
        return f
    }

    /// Entfernt die am besten passende Notiz. Liefert sie zurück, falls etwas gefunden wurde.
    static func forget(_ query: String) -> Fact? {
        var all = Prefs.facts
        guard let best = all.indices.max(by: { similarity(all[$0].text, query) < similarity(all[$1].text, query) }),
              similarity(all[best].text, query) >= 0.4 else { return nil }
        let f = all.remove(at: best)
        Prefs.facts = all
        return f
    }

    /// Anteil gemeinsamer Wörter (ohne Füllwörter), 0…1.
    static func similarity(_ a: String, _ b: String) -> Double {
        let stop: Set<String> = ["ich", "du", "bin", "ist", "der", "die", "das", "ein", "eine", "und", "dass", "mein", "meine", "habe", "hab", "am", "im", "zu", "mit"]
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stop.contains($0) })
        }
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        return Double(wa.intersection(wb).count) / Double(min(wa.count, wb.count))
    }

    /// Ausführen und kurze, gesprochene Bestätigung liefern.
    static func run(_ c: Command) -> String {
        let sie = Prefs.personality.formal
        switch c {
        case .remember(let text):
            remember(text)
            return sie ? "[zuneigung] Notiert." : "[zuneigung] Okay, hab ich mir gemerkt."
        case .forget(let text):
            if let f = forget(text) {
                return sie ? "Erledigt, „\(f.text)“ ist vergessen." : "Alles klar, „\(f.text)“ hab ich vergessen."
            }
            return sie ? "Dazu habe ich keine Notiz gefunden." : "Dazu hab ich keine Notiz gefunden."
        }
    }
}
