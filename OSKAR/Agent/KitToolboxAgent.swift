import Foundation

/// OSKAR über die KI-Toolbox des KIT (OpenAI-kompatible Chat-Completions-API).
/// Erreichbar nur im KIT-Netz oder per VPN. API-Key: Web-Interface → Einstellungen → Konto → „Create API Key“.
/// Funktioniert mit jedem anderen OpenAI-kompatiblen Server ebenso (Basis-URL in den Einstellungen ändern).
@MainActor
final class KitToolboxAgent {
    nonisolated static let defaultBaseURL = "https://ki-toolbox.scc.kit.edu/api/v1"
    var onStatus: ((String) -> Void)?
    private var history: [JSON] = []

    private var baseURL: String { Prefs.kitBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
    private var key: String { Keychain.get("kitToolboxKey") }

    static var isConfigured: Bool { !Keychain.get("kitToolboxKey").isEmpty && !Prefs.kitModel.isEmpty }

    func reset() { history.removeAll() }

    /// Wandelt die Claude-Werkzeugdefinitionen ins OpenAI-Format um – dieselben Tools für alle Backends.
    private var tools: [JSON] {
        ToolBox.definitions
            .filter { $0["name"]?.string != "mac_screenshot" } // Bildergebnisse unterstützt die API hier nicht
            .map { t in
                ["type": "function",
                 "function": ["name": t["name"] ?? "", "description": t["description"] ?? "",
                              "parameters": t["input_schema"] ?? ["type": "object", "properties": [:]]]]
            }
    }

    func ask(_ text: String) async throws -> String {
        let checkpoint = history.count
        let f = DateFormatter(); f.locale = Locale(identifier: Prefs.language); f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        history.append(["role": "user", "content": .string("[Jetzt: \(f.string(from: Date())); \(DayContext.line())]\n\(text)")])
        do {
            for round in 0...OskarAgent.stepBudget {
                let wrapUp = round == OskarAgent.stepBudget
                if wrapUp { history.append(["role": "user", "content": .string(OskarAgent.wrapUpNote)]) }
                let message = try await complete(withTools: wrapUp ? false : Prefs.kitToolsEnabled)
                history.append(message)
                guard let calls = message["tool_calls"]?.array, !calls.isEmpty else {
                    let answer = message["content"]?.string ?? ""
                    return answer.isEmpty ? "Erledigt." : answer
                }
                for call in calls {
                    let name = call["function"]?["name"]?.string ?? ""
                    let argText = call["function"]?["arguments"]?.string ?? "{}"
                    let args = (try? JSON.parse(Data(argText.utf8))) ?? [:]
                    onStatus?(ToolBox.statusText(for: name))
                    let out = await ToolBox.run(name, input: args)
                    let text = out.content.string ?? out.content.prettyString
                    history.append(["role": "tool", "tool_call_id": call["id"] ?? "",
                                    "content": .string(out.isError ? "Fehler: \(text)" : text)])
                }
            }
            return "Ich bin noch nicht ganz fertig geworden. Sag „mach weiter“, dann setze ich genau dort fort."
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    private func complete(withTools: Bool = Prefs.kitToolsEnabled) async throws -> JSON {
        guard !key.isEmpty else { throw err("Kein KI-Toolbox-API-Key hinterlegt.") }
        guard let url = URL(string: baseURL + "/chat/completions") else { throw err("Ungültige KI-Toolbox-URL.") }
        var body: [String: JSON] = [
            "model": .string(Prefs.kitModel),
            "messages": .array([["role": "system", "content": .string(OskarAgent.systemPrompt)]] + history),
        ]
        if withTools { body["tools"] = .array(tools) }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSON.object(body).data()

        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw err("KI-Toolbox nicht erreichbar – bist du im KIT-Netz oder per VPN verbunden?")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSON.parse(data)
        guard status == 200, let message = json?["choices"]?.array?.first?["message"] else {
            let msg = json?["detail"]?.string ?? json?["error"]?["message"]?.string ?? String(data: data, encoding: .utf8) ?? ""
            throw err("KI-Toolbox-Fehler \(status): \(msg.prefix(300))")
        }
        // Nur die Felder behalten, die wir zurückschicken dürfen.
        var clean: [String: JSON] = ["role": "assistant", "content": message["content"] ?? ""]
        if let calls = message["tool_calls"], calls.array?.isEmpty == false { clean["tool_calls"] = calls }
        return .object(clean)
    }

    /// Briefing ohne Werkzeuge: JSON per Prompt anfordern und tolerant auslesen.
    static func briefing(system: String, facts: String) async throws -> Briefing {
        let agent = KitToolboxAgent()
        let prompt = system + """

        Antworte ausschließlich mit einem JSON-Objekt ohne weiteren Text:
        {"briefing": "...", "language": "de|en", "song_query": "Titel Künstler", "song_reason": "..."}

        Fakten:
        \(facts)
        """
        agent.history = [["role": "user", "content": .string(prompt)]]
        let text = try await agent.complete(withTools: false)["content"]?.string ?? ""
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}") else {
            throw agent.err("KI-Toolbox lieferte kein gültiges Briefing.")
        }
        return try JSONDecoder().decode(Briefing.self, from: Data(text[open...close].utf8))
    }

    /// Einfache Ein-Satz-Anfrage ohne Werkzeuge und Verlauf.
    static func quick(_ prompt: String) async throws -> String {
        let agent = KitToolboxAgent()
        agent.history = [["role": "user", "content": .string(prompt)]]
        return try await agent.complete(withTools: false)["content"]?.string ?? ""
    }

    /// Lädt die verfügbaren Modell-IDs (für die Auswahl in den Einstellungen).
    static func availableModels(baseURL: String, key: String) async throws -> [String] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = try JSON.parse(data)
        return (json["data"]?.array ?? []).compactMap { $0["id"]?.string }.sorted()
    }

    private func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.KIT", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
