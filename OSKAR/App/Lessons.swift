import Foundation

/// OSKARs Erfahrungsgedächtnis: Nach längeren oder holprigen Aufgaben wertet OSKAR den Ablauf aus
/// und merkt sich knappe Vorgehens-Regeln („Notiz-Inhalt: mac_notes read mit id, nicht über die Oberfläche“).
/// Die Regeln stehen in jedem Systemprompt – so braucht dieselbe Art Aufgabe beim nächsten Mal weniger Schritte.
/// Gespeichert wird nur lokal und nur Vorgehensweisen, keine persönlichen Inhalte.
@MainActor
enum Lessons {
    struct Lesson: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var created = Date()
    }

    private static let key = "oskarLessons"
    private static let maxCount = 30

    static var all: [Lesson] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Lesson].self, from: data)) ?? []
        }
        set {
            let trimmed = Array(newValue.suffix(maxCount))
            UserDefaults.standard.set(try? JSONEncoder().encode(trimmed), forKey: key)
        }
    }

    static func delete(_ id: UUID) { all.removeAll { $0.id == id } }
    static func clear() { all = [] }

    /// Block für den Systemprompt.
    static var promptBlock: String {
        let list = all
        guard !list.isEmpty else { return "" }
        return "Gelernt aus früheren Aufgaben (nutze das, um mit möglichst wenigen Schritten ans Ziel zu kommen):\n"
            + list.map { "- \($0.text)" }.joined(separator: "\n")
    }

    /// Lohnt sich eine Auswertung? Bei vielen Schritten, Fehlern oder abgelehnten Aktionen.
    static func worthLearning(_ steps: [ToolStep]) -> Bool {
        steps.count >= 4 || steps.contains { $0.state == .failed }
    }

    private static var learning = false

    /// Wertet einen Ablauf im Hintergrund aus und aktualisiert die Regeln.
    static func learn(task: String, steps: [ToolStep], answer: String) async {
        guard !learning, worthLearning(steps) else { return }
        learning = true
        defer { learning = false }

        let existing = all
        let transcript = steps.enumerated().map { i, s in
            let mark = switch s.state { case .done: "OK"; case .failed: "FEHLER"; case .denied: "ABGELEHNT"; case .running: "?" }
            let input = s.input.prettyString.replacingOccurrences(of: "\n", with: " ")
            return "\(i + 1). \(s.name) \(input.prefix(160)) → \(mark): \(s.result.replacingOccurrences(of: "\n", with: " ").prefix(220))"
        }.joined(separator: "\n")
        let rules = existing.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")

        let prompt = """
        Du bist das Erfahrungsgedächtnis des Assistenten OSKAR. Unten steht ein Ablauf: Aufgabe, Werkzeugaufrufe mit Ergebnis, Antwort.
        Ziel: Beim nächsten Mal soll eine ähnliche Aufgabe mit möglichst wenigen Schritten und ohne Fehler gelingen.

        Formuliere 0 bis 3 neue, allgemeingültige Vorgehens-Regeln (je höchstens 220 Zeichen, Deutsch, als Anweisung an OSKAR):
        welcher Weg bzw. welches Werkzeug direkt funktioniert, welche Umwege oder Fehler zu vermeiden sind, welche Reihenfolge effizient ist.
        Nur was sich auf künftige Aufgaben übertragen lässt. KEINE persönlichen Inhalte (keine Namen, Notiztexte, Nachrichten, Adressen).
        Keine Regel, die nur Selbstverständliches oder schon Bekanntes wiederholt. War der Ablauf effizient und fehlerfrei, gib nichts zurück.
        Präzisiert oder widerlegt der Ablauf eine bestehende Regel, ersetze sie (replace) oder entferne sie (remove) über ihre Nummer.

        Bestehende Regeln:
        \(rules.isEmpty ? "(keine)" : rules)

        Aufgabe: \(task.prefix(600))

        Ablauf:
        \(transcript.prefix(9000))

        Antwort von OSKAR: \(answer.prefix(400))

        Antworte NUR mit JSON: {"add": ["…"], "replace": [{"n": 1, "text": "…"}], "remove": [2]}
        """

        guard let raw = await complete(prompt) else { return }
        let json: JSON
        if let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"),
           let parsed = try? JSON.parse(Data(raw[open...close].utf8)) {
            json = parsed
        } else {
            // Kleine Modelle liefern oft kein JSON, sondern eine Liste – Aufzählungszeilen als neue Regeln übernehmen.
            let bullets = raw.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("-") || $0.hasPrefix("•") || $0.first?.isNumber == true }
                .map { $0.replacingOccurrences(of: #"^([-•]|\d+[.)])\s*"#, with: "", options: .regularExpression) }
            guard !bullets.isEmpty else { return }
            json = ["add": .array(bullets.map { .string($0) })]
        }

        var list = existing
        var removeIDs = Set<UUID>()
        for r in json["replace"]?.array ?? [] {
            if let n = r["n"]?.int, n >= 1, n <= existing.count, let t = clean(r["text"]?.string) {
                if let i = list.firstIndex(where: { $0.id == existing[n - 1].id }) { list[i].text = t; list[i].created = Date() }
            }
        }
        for r in json["remove"]?.array ?? [] {
            if let n = r.int, n >= 1, n <= existing.count { removeIDs.insert(existing[n - 1].id) }
        }
        list.removeAll { removeIDs.contains($0.id) }
        for a in (json["add"]?.array ?? []).prefix(3) {
            if let t = clean(a.string), !list.contains(where: { $0.text.lowercased() == t.lowercased() }) {
                list.append(Lesson(text: t))
            }
        }
        guard list != existing else { return }
        all = list
        SpotifyService.log("Gelernt: \(list.count) Regeln (\(list.count - existing.count + removeIDs.count) neu/geändert)")
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 10 else { return nil }
        return String(t.prefix(260))
    }

    /// Kleines Modell-Gespräch ohne Werkzeuge: Claude (falls Schlüssel da), sonst KIT.
    private static func complete(_ prompt: String) async -> String? {
        let claudeKey = Keychain.get("anthropicKey")
        if !claudeKey.isEmpty {
            var client = ClaudeClient(apiKey: claudeKey, model: Prefs.model)
            client.effort = "low"
            if let r = try? await client.send(system: "Du antwortest ausschließlich mit gültigem JSON.",
                                               messages: [["role": "user", "content": .string(prompt)]], maxTokens: 2000) {
                let text = ClaudeClient.text(of: r)
                if !text.isEmpty { return text }
            }
        }
        if KitToolboxAgent.isConfigured { return try? await KitToolboxAgent.quick(prompt) }
        return nil
    }
}
