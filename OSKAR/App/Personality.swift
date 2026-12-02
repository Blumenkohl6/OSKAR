import Foundation

/// OSKARs Charakter: fünf Regler zwischen zwei Polen, Anrede und eine eigene Note.
/// Wird in jeden System-Prompt übersetzt (Apple Intelligence, KIT, Claude, Briefing).
struct Personality: Codable, Equatable {
    var warmth: Double = 0.6      // sachlich … herzlich
    var humor: Double = 0.35      // ernst … verspielt
    var verbosity: Double = 0.25  // knapp … ausführlich
    var directness: Double = 0.55 // behutsam … direkt
    var energy: Double = 0.5      // ruhig … lebhaft
    var formal = false            // „Sie“ statt „du“
    var note = ""                 // eigene Anweisung in Worten des Nutzers

    enum Trait: String, CaseIterable, Identifiable {
        case warmth, humor, verbosity, directness, energy
        var id: String { rawValue }
        var poles: (String, String) {
            switch self {
            case .warmth: ("sachlich", "herzlich")
            case .humor: ("ernst", "verspielt")
            case .verbosity: ("knapp", "ausführlich")
            case .directness: ("behutsam", "direkt")
            case .energy: ("ruhig", "lebhaft")
            }
        }
        var title: String {
            switch self {
            case .warmth: "Ton"
            case .humor: "Humor"
            case .verbosity: "Länge"
            case .directness: "Haltung"
            case .energy: "Energie"
            }
        }
    }

    subscript(_ t: Trait) -> Double {
        get {
            switch t {
            case .warmth: warmth
            case .humor: humor
            case .verbosity: verbosity
            case .directness: directness
            case .energy: energy
            }
        }
        set {
            switch t {
            case .warmth: warmth = newValue
            case .humor: humor = newValue
            case .verbosity: verbosity = newValue
            case .directness: directness = newValue
            case .energy: energy = newValue
            }
        }
    }

    // MARK: Charaktere zum Antippen

    struct Preset: Identifiable {
        let id: String
        let symbol: String
        let blurb: String
        let value: Personality
    }

    static let presets: [Preset] = [
        Preset(id: "Ausgewogen", symbol: "circle.lefthalf.filled", blurb: "freundlich, klar, kurz", value: Personality()),
        Preset(id: "Butler", symbol: "bell", blurb: "diskret und formvollendet",
               value: Personality(warmth: 0.55, humor: 0.15, verbosity: 0.3, directness: 0.3, energy: 0.2, formal: true)),
        Preset(id: "Kumpel", symbol: "hand.wave", blurb: "locker, warm, mit Witz",
               value: Personality(warmth: 0.9, humor: 0.8, verbosity: 0.35, directness: 0.6, energy: 0.7)),
        Preset(id: "Coach", symbol: "figure.run", blurb: "motiviert und ehrlich",
               value: Personality(warmth: 0.6, humor: 0.35, verbosity: 0.3, directness: 0.9, energy: 0.9)),
        Preset(id: "Stoiker", symbol: "mountain.2", blurb: "ruhig, nüchtern, präzise",
               value: Personality(warmth: 0.2, humor: 0.1, verbosity: 0.1, directness: 0.7, energy: 0.1)),
    ]

    func matches(_ p: Personality) -> Bool {
        Trait.allCases.allSatisfy { abs(self[$0] - p[$0]) < 0.04 } && formal == p.formal
    }

    var presetName: String? { Self.presets.first { matches($0.value) }?.id }

    /// Kurzbeschreibung für die Einstellungen, z. B. „herzlich · verspielt · knapp“.
    var summary: String {
        if let n = presetName { return n }
        var pairs: [(trait: Trait, dist: Double)] = Trait.allCases.map { t in (t, self[t] - 0.5) }
        pairs = pairs.filter { abs($0.dist) > 0.2 }
        pairs.sort { abs($0.dist) > abs($1.dist) }
        let strong: [String] = pairs.prefix(3).map { p in p.dist < 0 ? p.trait.poles.0 : p.trait.poles.1 }
        return strong.isEmpty ? "ausgewogen" : strong.joined(separator: " · ")
    }

    /// Welche Emotion der Schwarm beim Einstellen zeigt.
    var mood: Emotion {
        if energy > 0.7 && humor > 0.55 { return .begeistert }
        if humor > 0.65 { return .freude }
        if warmth > 0.72 { return .zuneigung }
        if energy < 0.3 { return .ruhe }
        if directness > 0.75 { return .neugierig }
        return .neutral
    }

    // MARK: Prompt

    private func pick(_ v: Double, _ low: String, _ mid: String?, _ high: String) -> String? {
        v < 0.34 ? low : v > 0.66 ? high : mid
    }

    var promptBlock: String {
        var lines: [String] = []
        if let s = pick(warmth, "Sachlich und neutral, ohne Gefühlsbetonung.", "Freundlich, aber nicht überschwänglich.", "Herzlich und warm, zeig echtes Interesse am Nutzer.") { lines.append(s) }
        if let s = pick(humor, "Ernst – keine Witze.", nil, "Verspielt: ein trockener Witz oder ein Augenzwinkern ist willkommen, wenn es passt.") { lines.append(s) }
        if let s = pick(verbosity, "Extrem knapp: meist ein Satz, höchstens zwei.", "Kurz: zwei bis drei Sätze.", "Ausführlicher: erkläre Zusammenhänge und gib Hintergründe, bleib aber gesprochen.") { lines.append(s) }
        if let s = pick(directness, "Behutsam und diplomatisch, formuliere Vorschläge als Angebote.", nil, "Direkt und ehrlich: sag klar, was Sache ist, auch wenn es unbequem ist.") { lines.append(s) }
        if let s = pick(energy, "Ruhig und gelassen im Tonfall.", nil, "Lebhaft und motivierend im Tonfall.") { lines.append(s) }
        lines.append(formal ? "Sprich den Nutzer mit „Sie“ an." : "Duze den Nutzer.")
        var block = "Persönlichkeit: " + lines.joined(separator: " ")
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { block += "\nWunsch des Nutzers an dich: \(n)" }
        return block
    }

    // MARK: Hörprobe

    /// Beispielantwort auf „Wie wird das Wetter morgen?“ – zeigt sofort, wie die Regler klingen.
    var sample: String {
        let du = !formal
        var parts: [String] = []
        if warmth > 0.66 { parts.append(energy > 0.6 ? "Gute Nachricht!" : "Schöne Aussichten.") }
        parts.append(energy > 0.66 ? "Morgen wird's sonnig, 18 Grad!" : "Morgen wird es sonnig bei 18 Grad.")
        if verbosity > 0.6 { parts.append("Am Nachmittag frischt der Wind etwas auf, abends kühlt es auf zwölf Grad ab.") }
        if directness > 0.66 {
            parts.append(du ? "Eine Jacke brauchst du nicht." : "Eine Jacke brauchen Sie nicht.")
        } else if directness < 0.34 {
            parts.append(du ? "Vielleicht reicht dir eine leichte Jacke." : "Vielleicht genügt Ihnen eine leichte Jacke.")
        }
        if humor > 0.66 { parts.append(du ? "Sonnenbrille schlägt Regenschirm – zumindest morgen." : "Die Sonnenbrille gewinnt morgen klar gegen den Schirm.") }
        if warmth > 0.66 && verbosity > 0.34 { parts.append(du ? "Genieß den Tag!" : "Genießen Sie den Tag.") }
        if verbosity < 0.2 && parts.count > 2 { parts = Array(parts.prefix(2)) }
        return parts.joined(separator: " ")
    }
}

/// Etwas, das OSKAR über den Nutzer wissen soll.
struct Fact: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var topic: Topic

    enum Topic: String, Codable, CaseIterable, Identifiable {
        case alltag, arbeit, menschen, zuhause, vorlieben, gesundheit
        var id: String { rawValue }
        var label: String {
            switch self {
            case .alltag: "Alltag"
            case .arbeit: "Arbeit & Studium"
            case .menschen: "Menschen"
            case .zuhause: "Zuhause & Orte"
            case .vorlieben: "Vorlieben"
            case .gesundheit: "Gesundheit"
            }
        }
        var symbol: String {
            switch self {
            case .alltag: "sun.max"
            case .arbeit: "briefcase"
            case .menschen: "person.2"
            case .zuhause: "house"
            case .vorlieben: "heart"
            case .gesundheit: "leaf"
            }
        }

        /// Thema aus dem Text erraten (kann der Nutzer ändern).
        static func guess(_ text: String) -> Topic {
            let t = text.lowercased()
            func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
            if has(["arbeit", "job", "büro", "chef", "kolleg", "studi", "uni", "kit", "projekt", "firma", "schicht", "meeting"]) { return .arbeit }
            if has(["freundin", "freund ", "frau", "mann", "mutter", "mama", "vater", "papa", "bruder", "schwester", "kind", "sohn", "tochter", "oma", "opa", "partner", "heißt"]) { return .menschen }
            if has(["wohne", "wohnung", "zuhause", "adresse", "straße", "stadt", "fahre mit", "auto", "bahn", "fahrrad"]) { return .zuhause }
            if has(["allerg", "vegetar", "vegan", "sport", "training", "medikament", "schlaf", "gesund", "laufe", "trinke"]) { return .gesundheit }
            if has(["mag ", "liebe", "lieblings", "hasse", "höre gern", "musik", "esse gern", "lese", "serie", "film"]) { return .vorlieben }
            return .alltag
        }
    }
}

extension Prefs {
    static var personality: Personality {
        get {
            guard let d = UserDefaults.standard.data(forKey: "personality"),
                  let p = try? JSONDecoder().decode(Personality.self, from: d) else { return Personality() }
            return p
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "personality")
            personaVersion += 1
        }
    }

    static var facts: [Fact] {
        get {
            guard let d = UserDefaults.standard.data(forKey: "facts"),
                  let f = try? JSONDecoder().decode([Fact].self, from: d) else { return [] }
            return f
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "facts")
            personaVersion += 1
        }
    }

    /// Zählt Änderungen an Persönlichkeit/Kontext, damit laufende Sitzungen neu aufgesetzt werden.
    static var personaVersion: Int {
        get { UserDefaults.standard.integer(forKey: "personaVersion") }
        set { UserDefaults.standard.set(newValue, forKey: "personaVersion") }
    }

    /// Persönlichkeit und Kontext als Prompt-Abschnitt. `limit` begrenzt die Länge (kleines lokales Modell).
    static func personaPrompt(limit: Int = 4000) -> String {
        var s = personality.promptBlock
        let f = facts
        if !f.isEmpty {
            var block = "\nWas du über den Nutzer weißt (nutze es natürlich, zähl es nicht auf):"
            for fact in f {
                let line = "\n- \(fact.topic.label): \(fact.text)"
                if s.count + block.count + line.count > limit { break }
                block += line
            }
            s += block
        }
        return s
    }
}
