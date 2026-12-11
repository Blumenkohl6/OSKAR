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
        /// Wann die Regel gilt (Art der Aufgabe, z. B. „VPN verbinden“). Nur bei passender Anfrage wird sie gezeigt.
        var when: String? = nil
    }

    private static let key = "oskarLessons"
    private static let maxCount = 30

    static var all: [Lesson] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return ((try? JSONDecoder().decode([Lesson].self, from: data)) ?? []).filter { !bypassesTool($0.text) }
        }
        set {
            let trimmed = Array(newValue.suffix(maxCount))
            UserDefaults.standard.set(try? JSONEncoder().encode(trimmed), forKey: key)
        }
    }

    /// Regeln, die ein vorhandenes Werkzeug durch Oberflächen-Bedienung ersetzen, schaden mehr als sie nützen
    /// (z. B. „Erinnerungen-App per cmd+f durchsuchen“ statt create_reminder/edit_reminder) – sie werden verworfen.
    static func bypassesTool(_ text: String) -> Bool {
        let t = text.lowercased()
        let finderDetour = t.contains("finder") && !t.contains("mac_files")
            && (t.contains("cmd+shift+g") || t.contains("download") || t.contains("ordner") || t.contains("suche"))
        if finderDetour { return true }
        let remindersApp = t.contains("erinnerungen-app") || t.contains("reminders") || (t.contains("erinnerungen") && (t.contains("suchfeld") || t.contains("cmd+")))
        return remindersApp && !t.contains("create_reminder") && !t.contains("edit_reminder") && !t.contains("get_reminders")
    }

    static func delete(_ id: UUID) { all.removeAll { $0.id == id } }
    static func clear() { all = [] }

    /// Block für den Systemprompt – nur Regeln, die zur aktuellen Anfrage passen, und ausdrücklich als Erfahrung,
    /// nicht als Ablaufplan. Sonst übernimmt das Modell z. B. beim „VPN trennen“ den gelernten „VPN verbinden“-Ablauf
    /// samt Zugangsdaten, die zum Trennen gar nicht nötig sind.
    static var promptBlock: String {
        let request = ToolBox.currentRequest
        let list = all.filter { relevant($0, to: request) }.suffix(8)
        guard !list.isEmpty else { return "" }
        return "Erfahrungen aus früheren, ähnlichen Aufgaben – Hinweise, KEIN Ablaufplan. Übernimm nur, was für das Ziel der "
            + "aktuellen Anfrage wirklich nötig ist; eine ähnlich klingende Aufgabe (z. B. trennen statt verbinden) braucht oft ganz andere Schritte:\n"
            + list.map { "- \($0.when.map { "[\($0)] " } ?? "")\($0.text)" }.joined(separator: "\n")
    }

    /// Grobe Themen-Übereinstimmung über Wortstämme (erste 5 Buchstaben).
    static func relevant(_ lesson: Lesson, to request: String) -> Bool {
        guard !request.isEmpty else { return true }
        let r = stems(request)
        return !stems((lesson.when ?? "") + " " + lesson.text).isDisjoint(with: r)
    }

    private static let stopwords: Set<String> = ["immer", "nicht", "danach", "zuerst", "direkt", "statt", "einen", "einer", "eines",
        "diese", "dieser", "wenn", "dann", "schon", "bitte", "werkz", "nutze", "aufga", "schri", "mache", "machen", "offne", "suche",
        "datei", "inhal", "anfra", "kurze", "sofor", "bevor", "nachd", "prufe", "ergeb", "fenst", "verwe"]

    private static func stems(_ s: String) -> Set<String> {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 }
        return Set(words.map { String($0.prefix(5)) }).subtracting(stopwords)
    }

    /// Lohnt sich eine Auswertung? Bei vielen Schritten, Fehlern oder abgelehnten Aktionen.
    /// Nur aus Abläufen lernen, die wirklich holprig waren – sonst entstehen aus kurzen, gelungenen Abläufen
    /// überflüssige oder schräge Regeln.
    static func worthLearning(_ steps: [ToolStep]) -> Bool {
        steps.count >= 6 || steps.contains { $0.state == .failed || $0.state == .denied }
    }

    private static var learning = false

    /// Wertet einen Ablauf im Hintergrund aus und aktualisiert die Regeln.
    static func learn(task: String, steps: [ToolStep], answer: String) async {
        guard !learning, worthLearning(steps) else { return }
        learning = true
        defer { learning = false }

        let existing = all
        let transcript = steps.enumerated().map { i, s in
            let mark = switch s.state { case .done: "OK"; case .failed: "FEHLER"; case .denied: "ABGELEHNT"; case .needsInfo: "RÜCKFRAGE"; case .running: "?" }
            let input = s.input.prettyString.replacingOccurrences(of: "\n", with: " ")
            return "\(i + 1). \(s.name) \(input.prefix(160)) → \(mark): \(s.result.replacingOccurrences(of: "\n", with: " ").prefix(500))"
        }.joined(separator: "\n")
        let rules = existing.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")

        let prompt = """
        Du bist das Erfahrungsgedächtnis des Assistenten OSKAR. Unten steht ein Ablauf: Aufgabe, Werkzeugaufrufe mit Ergebnis, Antwort.
        Ziel: Beim nächsten Mal soll eine ähnliche Aufgabe mit möglichst wenigen Schritten und ohne Fehler gelingen.

        Formuliere 0 bis 3 neue, allgemeingültige Vorgehens-Regeln (je höchstens 220 Zeichen, Deutsch, als Anweisung an OSKAR):
        welcher Weg bzw. welches Werkzeug direkt funktioniert, welche Umwege oder Fehler zu vermeiden sind, welche Reihenfolge effizient ist.
        Jede Regel ist BEDINGT („Wenn …, dann …“) und bekommt ein kurzes „when“: die Art Aufgabe, für die sie gilt (z. B. „VPN verbinden“,
        „Notiz lesen“). Keine Rezepte, die ganze Abläufe vorschreiben – nur die eine Erkenntnis. Keine Dateipfade, Ordnernamen oder Personen.
        Regeln über Vorbereitung (z. B. Zugangsdaten lesen) gelten nur für die Aufgabe, die sie wirklich braucht (anmelden/verbinden), nie fürs Gegenteil.
        Widerspricht eine bestehende Regel dem Ablauf oder ist sie unsinnig bzw. zu speziell, entferne sie.
        Nur was sich auf künftige Aufgaben übertragen lässt. KEINE persönlichen Inhalte (keine Namen, Notiztexte, Nachrichten, Adressen).
        Achte besonders auf überflüssige Schritte: Wurde etwas angelegt, importiert, geöffnet oder geschickt, obwohl ein früheres Ergebnis
        schon zeigte, dass es vorhanden oder erledigt war? Dann lautet die Regel allgemein: erst den Zustand prüfen, nichts doppelt machen.
        Keine Regel, die ein vorhandenes Werkzeug (z. B. create_reminder, edit_reminder, mac_notes, Kalender) durch Bedienen der App-Oberfläche ersetzt –
        lief so etwas schief, lautet die Regel: das passende Werkzeug nutzen.
        Keine Regel, die nur Selbstverständliches oder schon Bekanntes wiederholt. War der Ablauf effizient und fehlerfrei, gib nichts zurück.
        Präzisiert oder widerlegt der Ablauf eine bestehende Regel, ersetze sie (replace) oder entferne sie (remove) über ihre Nummer.

        Bestehende Regeln:
        \(rules.isEmpty ? "(keine)" : rules)

        Aufgabe: \(task.prefix(600))

        Ablauf:
        \(transcript.prefix(9000))

        Antwort von OSKAR: \(answer.prefix(400))

        Antworte NUR mit JSON: {"add": [{"when": "…", "rule": "Wenn …, dann …"}], "replace": [{"n": 1, "text": "…"}], "remove": [2]}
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
            let text = a.string ?? a["rule"]?.string ?? a["text"]?.string
            if let t = clean(text), !tooSpecific(t), !list.contains(where: { $0.text.lowercased() == t.lowercased() }) {
                let when = a["when"]?.string?.trimmingCharacters(in: .whitespaces)
                list.append(Lesson(text: t, when: (when?.isEmpty ?? true) ? nil : String(when!.prefix(60))))
            }
        }
        guard list != existing else { return }
        all = list
        SpotifyService.log("Gelernt: \(list.count) Regeln (\(list.count - existing.count + removeIDs.count) neu/geändert)")
    }

    /// Nach bestätigtem Erfolg merken, mit welcher App diese Art Aufgabe erledigt wird („SSH-Verbindung → Termius“).
    /// Beim nächsten Mal nimmt OSKAR direkt diese App, statt zu suchen oder zu raten.
    static func rememberApp(_ app: String, for task: String) async {
        let appName = app.trimmingCharacters(in: .whitespaces)
        guard !appName.isEmpty, !appName.lowercased().contains("oskar"), appName != "die aktive App" else { return }
        let prompt = """
        Aufgabe des Nutzers: „\(task.prefix(300))“ – erfolgreich erledigt mit der App „\(appName)“.
        Nenne die ART der Aufgabe in 2 bis 4 Wörtern, ohne Namen von Servern, Personen, Dateien oder Projekten.
        Behalte Fachbegriffe aus der Aufgabe unbedingt bei (SSH, VPN, PDF, Git …) und verallgemeinere sie nicht
        (also „SSH-Verbindung“, nicht „Remote-Zugriff“; „VPN“, nicht „Netzwerk“). Antworte nur mit diesen Wörtern.
        """
        guard let raw = await complete(prompt) else { return }
        let category = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\"„“'.{}[]"))
        guard (3...40).contains(category.count), !category.contains("\n") else { return }
        var list = all
        let text = "Für \(category) nutzt der Nutzer \(appName) – direkt damit arbeiten, nicht suchen oder nachfragen."
        if let i = list.firstIndex(where: { $0.text.contains(appName) && relevant($0, to: category) }) {
            list[i].created = Date()      // schon bekannt – nur auffrischen
        } else {
            list.append(Lesson(text: text, when: category))
            SpotifyService.log("Gemerkt: \(category) → \(appName)")
        }
        all = list
    }

    /// Regeln mit konkreten Pfaden, Dateinamen oder Zitaten sind Rezepte für genau einen Fall, keine Erfahrung.
    private static func tooSpecific(_ t: String) -> Bool {
        t.contains("~/") || t.contains("/Users/") || t.range(of: #"\w+\.(txt|pem|ovpn|pdf|docx|zip)\b"#, options: .regularExpression) != nil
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
