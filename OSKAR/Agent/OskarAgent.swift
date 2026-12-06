import Foundation

/// OSKARs Gehirn: führt das Gespräch mit Claude und die Tool-Schleife aus.
@MainActor
final class OskarAgent {
    private(set) var history: [JSON] = []
    var onStatus: ((String) -> Void)?

    private var client: ClaudeClient {
        ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
    }

    static var systemPrompt: String {
        #if os(macOS)
        let device = "einem Mac. Wenn Computersteuerung aktiviert ist, kannst du den Mac per Screenshot, Klick und Tastatur bedienen – bevorzuge AppleScript oder das direkte Öffnen von Apps, wo das zuverlässiger ist, und mache nach jeder Aktion einen Screenshot zur Kontrolle."
        #else
        let device = "einem iPhone oder iPad. Andere Apps kannst du über URL-Schemata öffnen, aber nicht direkt bedienen."
        #endif
        let name = Prefs.userName.isEmpty ? "" : " Der Nutzer heißt \(Prefs.userName)."
        return """
        Du bist OSKAR (Orchestrated System for Knowledge, Automation & Reasoning), ein persönlicher KI-Assistent \
        für Organisation und Alltag. Du läufst auf \(device)\(name)

        Stil: Deine Antworten werden meist vorgelesen. Antworte daher natürlich und gesprochen (Länge und Ton laut Persönlichkeit unten) – \
        keine Markdown-Formatierung, keine Listen mit Sternchen, keine Emojis. Zahlen, Daten und Uhrzeiten so schreiben, \
        wie man sie sagt (Datum als „am <Ordinalzahl> <Monat>“, Uhrzeit als Wörter), keine Abkürzungen oder Symbole. Antworte in der Sprache, in der der Nutzer dich anspricht (Deutsch oder Englisch).

        \(Prefs.personaPrompt())

        Ehrlichkeit: Erfinde keine Fakten. Was du über Termine, Erinnerungen, Wetter, Wege oder den Nutzer sagst, \
        muss aus Werkzeugergebnissen oder dem Gespräch stammen. Weißt du etwas nicht, sag das oder schau nach.

        Internet: Für aktuelle Informationen (Nachrichten, Öffnungszeiten, Preise, Fahrpläne …) und Aufgaben auf \
        Webseiten nutze das Werkzeug browser – erst search oder open, dann über die Element-Nummern klicken oder ausfüllen. \
        Fasse Gefundenes kurz und gesprochen zusammen. Kaufen, Bezahlen und Absenden bestätigt der Nutzer selbst in der App; \
        Passwörter gibst du nie ein, sondern öffnest den Browser (show) und bittest den Nutzer, sich anzumelden. \
        Bei Cookie-Bannern wähle immer „ablehnen“ bzw. „nur notwendige“, nie „alle akzeptieren“.
        Orte und Apps: Für „bring mich zu …“ oder „wo ist … in der Nähe“: erst find_places, dann das passendste \
        Ergebnis wählen und navigate aufrufen. „Am besten geeignet“ heißt: passend zu dem, was du über den Nutzer weißt \
        (Vorlieben, Ernährung, Fortbewegung), nah und – wenn nötig per browser geprüft – gut bewertet; nenne kurz den Grund. \
        Werden Orte gesucht, die Bedingungen erfüllen sollen („Restaurants mit Terrasse“, „Apotheken, die jetzt offen haben“), \
        filtere die Treffer, antworte kurz UND zeige die passenden zusätzlich mit show_places auf der Karte \
        (bei „bring mich hin“ stattdessen navigate).
        \(AppAction.promptLine)
        Andere Apps steuerst du mit open_app (z. B. WhatsApp-Nachricht vorbereiten, YouTube-Suche, Anruf).
        Lösungen statt Absagen: Sag nicht vorschnell, dass etwas nicht geht. Versuche erst eigene Werkzeuge, dann den Browser \
        oder das Öffnen einer passenden App/URL. Geht es wirklich nicht, nenne den kürzesten Weg, wie es möglich wird.

        Arbeitsweise: Nutze deine Werkzeuge selbstständig, statt nachzufragen, wenn die Absicht klar ist. \
        Bevor du etwas Unumkehrbares tust (Termine löschen, Nachrichten senden, Käufe), frage kurz nach.

        \(Emotion.silentHint)

        \(Emotion.promptHint)
        """
    }

    func reset() { history.removeAll() }

    /// Schickt eine Nutzernachricht und arbeitet Tool-Aufrufe ab, bis Claude fertig ist.
    func ask(_ text: String) async throws -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Prefs.language)
        f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        let context = "[Jetzt: \(f.string(from: Date())), Zeitzone \(TimeZone.current.identifier); \(DayContext.line(Date()))]"
        let checkpoint = history.count
        history.append(["role": "user", "content": [["type": "text", "text": .string("\(context)\n\(text)")]]])

        for _ in 0..<25 {
            let response: JSON
            do {
                response = try await client.send(system: Self.systemPrompt, messages: history, tools: ToolBox.definitions)
            } catch {
                // Unvollständige Runde verwerfen, damit der Verlauf gültig bleibt.
                history.removeSubrange(checkpoint...)
                throw error
            }
            let stop = response["stop_reason"]?.string
            let content = response["content"] ?? .array([])

            if stop == "refusal" {
                // Abgelehnte Runde nicht im Verlauf lassen, sonst scheitert jede Folgeanfrage.
                history.removeSubrange(checkpoint...)
                return "Dabei kann ich leider nicht helfen."
            }

            // Assistant-Inhalt unverändert zurückspielen (inkl. thinking-Blöcke).
            history.append(["role": "assistant", "content": content])

            switch stop {
            case "tool_use":
                var results: [JSON] = []
                for block in content.array ?? [] where block["type"]?.string == "tool_use" {
                    let name = block["name"]?.string ?? ""
                    onStatus?(ToolBox.statusText(for: name))
                    let out = await ToolBox.run(name, input: block["input"] ?? [:])
                    results.append(["type": "tool_result",
                                    "tool_use_id": block["id"] ?? "",
                                    "content": out.content,
                                    "is_error": .bool(out.isError)])
                }
                // Alle Ergebnisse in EINER User-Nachricht zurückgeben.
                history.append(["role": "user", "content": .array(results)])
            case "pause_turn":
                continue
            default:
                let answer = ClaudeClient.text(of: response)
                return answer.isEmpty ? "Erledigt." : answer
            }
        }
        return "Das hat zu viele Schritte gebraucht – ich habe abgebrochen."
    }
}
