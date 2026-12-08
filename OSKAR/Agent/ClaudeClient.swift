import Foundation

/// Minimaler Claude-Messages-API-Client per URLSession.
/// Swift hat kein offizielles Anthropic-SDK, daher roher HTTP-Zugriff.
struct ClaudeClient: Sendable {
    enum ClientError: LocalizedError {
        case missingKey
        case http(Int, String)
        case refusal(String)

        var errorDescription: String? {
            switch self {
            case .missingKey: return "Kein Anthropic-API-Key hinterlegt. Bitte in den Einstellungen eintragen."
            case .http(let code, let msg): return "Claude-API-Fehler \(code): \(msg)"
            case .refusal(let msg): return msg
            }
        }
    }

    var apiKey: String
    var model: String = "claude-opus-5-5"
    var effort: String = "medium"

    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    /// Sendet eine Anfrage und gibt die rohe JSON-Antwort zurück.
    func send(system: String, messages: [JSON], tools: [JSON] = [], outputSchema: JSON? = nil,
              maxTokens: Int = 16000, toolChoiceNone: Bool = false) async throws -> JSON {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }

        var outputConfig: [String: JSON] = ["effort": .string(effort)]
        if let schema = outputSchema {
            outputConfig["format"] = ["type": "json_schema", "schema": schema]
        }
        var body: [String: JSON] = [
            "model": .string(model),
            "max_tokens": .int(maxTokens),
            "system": .string(system),
            "messages": .array(messages),
            "thinking": ["type": "adaptive"],
            "output_config": .object(outputConfig),
            // Bei einer Ablehnung durch Sicherheitsklassifikatoren automatisch
            // serverseitig auf ein passendes Fallback-Modell umleiten.
            "fallbacks": "default",
        ]
        if !tools.isEmpty { body["tools"] = .array(tools) }
        if toolChoiceNone, !tools.isEmpty { body["tool_choice"] = ["type": "none"] }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSON.object(body).data()

        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return try JSON.parse(data) }

            let message = (try? JSON.parse(data))?["error"]?["message"]?.string
                ?? String(data: data, encoding: .utf8) ?? "Unbekannter Fehler"
            let retryable = status == 429 || status == 529 || status >= 500
            if retryable && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(Double(attempt) * 2))
                continue
            }
            throw ClientError.http(status, message)
        }
    }

    /// Fügt alle Text-Blöcke einer Antwort zusammen.
    static func text(of response: JSON) -> String {
        (response["content"]?.array ?? [])
            .filter { $0["type"]?.string == "text" }
            .compactMap { $0["text"]?.string }
            .joined(separator: "\n")
    }
}
