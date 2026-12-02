import Foundation

/// Erkennt eindeutige Musikbefehle direkt („spiele …“, „pausiere“, „setze fort“, „nächster Song“) und führt sie
/// ohne Umweg über ein Sprachmodell aus – schneller und zuverlässiger. Unklare Wünsche („spiel was Fröhliches“)
/// gehen weiter an das Modell.
enum MusicCommand: Equatable {
    case play(String)
    case control(String) // pause, resume, next, previous

    static func match(_ raw: String) -> MusicCommand? {
        var t = raw.lowercased()
            .replacingOccurrences(of: "[.!?,;:„“\"]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // Höflichkeiten und Anrede vorne/hinten entfernen
        for p in ["oskar ", "hey oskar ", "bitte ", "kannst du ", "könntest du ", "würdest du ", "mal ", "jetzt ", "please ", "can you "] where t.hasPrefix(p) {
            t.removeFirst(p.count)
        }
        for s in [" bitte", " mal", " please", " oskar", " jetzt"] where t.hasSuffix(s) { t.removeLast(s.count) }
        t = t.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }

        func full(_ pattern: String) -> Bool { t.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        let obj = "(?: (?:die|den|das) (?:musik|song|lied|titel|wiedergabe|spotify))?"

        if full("(?:pausier(?:e|en)?|pause|stopp?(?:e|en)?|halt(?:e)?\(obj) an|anhalten|stop the music|pause the music|pause music)\(obj)( mal)?")
            || full("(?:mach|schalte?)\(obj) (?:aus|pause)|(?:musik|song|lied|spotify) (?:pausieren|anhalten|stoppen|aus|stopp|pause)") {
            return .control("pause")
        }
        if full("(?:setz(?:e)?\(obj) fort|fortsetzen|weiter ?spielen|spiel(?:e)?\(obj) weiter|mach\(obj) weiter|(?:musik|song|lied|spotify) (?:fortsetzen|weiter|an)|weiter|resume|continue|resume the music|continue the music|play again)") {
            return .control("resume")
        }
        if full("(?:(?:nächste[rns]?|naechste[rns]?) (?:song|lied|titel|track)|überspring(?:e|en)?(?: (?:den|das|diesen|dieses) (?:song|lied|titel))?|skip(?: (?:this|the) (?:song|track))?|next(?: song| track)?)") {
            return .control("next")
        }
        if full("(?:(?:vorherige[rns]?|letzte[rns]?) (?:song|lied|titel|track)|previous(?: song| track)?)") {
            return .control("previous")
        }
        // „spiele <Song>“ / „play <song>“
        if let r = t.range(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? (.+)$", options: .regularExpression) {
            var q = String(t[r]).replacingOccurrences(of: "^(?:spiel(?:e)?|play|starte?)(?: mir| me)?(?: (?:den song|das lied|den titel|the song))? ", with: "", options: .regularExpression)
            for p in ["bitte ", "mal ", "please "] where q.hasPrefix(p) { q.removeFirst(p.count) }
            for s in [" auf spotify", " on spotify", " in spotify", " ab", " an"] where q.hasSuffix(s) { q.removeLast(s.count) }
            q = q.replacingOccurrences(of: " (?:von|by) ", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            // Unklare Wünsche dem Modell überlassen („spiel was Fröhliches“, „spiel Musik zum Aufwachen“)
            let vague = ["was", "etwas", "irgendwas", "irgendein", "irgendeinen", "musik", "einen", "ein", "eine", "mal",
                         "passende", "passendes", "passenden", "something", "some", "music", "a", "weiter"]
            guard let first = q.split(separator: " ").first, !vague.contains(String(first)), q.count >= 2 else { return nil }
            return .play(q)
        }
        return nil
    }

    /// Ausführen; liefert `nil` bei Erfolg (dann kein Kommentar) oder eine Meldung bei Problemen.
    @MainActor
    func run() async -> String? {
        switch self {
        case .play(let q):
            let r = await SpotifyService.play(query: q)
            return r.hasPrefix("Spiele „") ? nil : r
        case .control(let a):
            let r = await SpotifyService.control(a)
            return r == "Erledigt." ? nil : r
        }
    }
}
