import Foundation

/// Zugangsdaten bleiben auf dem Gerät.
///
/// Liest OSKAR eine Datei mit Passwörtern oder taucht ein Passwort in einem Werkzeug-Ergebnis auf, ersetzt dieser Tresor
/// den Wert durch einen Platzhalter wie ⟨geheim:2⟩. Das Sprachmodell (KIT-Server, Claude …) sieht nur den Platzhalter
/// und setzt ihn in mac_ui set_text bzw. mac_type ein – erst unmittelbar vor dem Tippen wird lokal der echte Wert eingesetzt.
/// Im Chatverlauf, im Protokoll und beim Lernen erscheint ebenfalls nur der Platzhalter.
@MainActor
enum Secrets {
    struct Entry { let value: String; let label: String; let source: String; let added: Date }
    private static var vault: [Int: Entry] = [:]
    private static var next = 1
    /// Ziel-Apps, für die der Nutzer das Eintragen von Zugangsdaten in dieser Anfrage schon erlaubt hat.
    static var approvedApps: Set<String> = []

    static func newTurn() {
        approvedApps = []
        // Werte nach 15 Minuten vergessen
        vault = vault.filter { Date().timeIntervalSince($0.value.added) < 15 * 60 }
    }

    // MARK: Maskieren

    /// Dateiname deutet auf Zugangsdaten hin → ganzen Inhalt zeilenweise maskieren (Benutzernamen bleiben lesbar).
    static func isSensitiveFile(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["password", "passwort", "passwd", "credential", "zugangsdaten", "secret", "token", "login", "key", "kennwort"]
            .contains { n.contains($0) } || n.hasSuffix(".pem") || n.hasSuffix(".p12") || n.hasSuffix(".env")
    }

    /// Inhalt einer Datei für das Modell aufbereiten.
    static func maskFile(_ text: String, name: String) -> String {
        if text.contains("-----BEGIN") && text.contains("PRIVATE KEY") {
            return "[Privater Schlüssel – Inhalt wird nicht angezeigt. Zum Importieren die Datei per mac_files open (mit app) öffnen.]"
        }
        guard isSensitiveFile(name) else { return mask(text, source: name) }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return line }
            if let m = labeled(line) {
                let isUser = ["user", "benutzer", "login", "name", "account", "konto", "email", "e-mail", "profil", "profile", "server", "host"]
                    .contains { m.label.lowercased().contains($0) } && !m.label.lowercased().contains("pass")
                return m.prefix + (isUser ? m.value : store(m.value, label: m.label, source: name))
            }
            // Zeile ohne Beschriftung: in einer Passwort-Datei ist das der Wert selbst
            return store(trimmed, label: name.contains("key") ? "Schlüssel-Passwort" : "Wert", source: name)
        }.joined(separator: "\n")
    }

    /// Allgemeines Maskieren beliebiger Ausgaben: „Passwort: xyz“, bekannte Werte aus dem Tresor.
    static func mask(_ text: String, source: String = "Ausgabe") -> String {
        var out = text
        for (id, e) in vault where e.value.count >= 4 { out = out.replacingOccurrences(of: e.value, with: "⟨geheim:\(id)⟩") }
        let pattern = #"(?im)^(\s*[^\n:=]{0,25}?(?:passwor[dt]|passwd|kennwort|passphrase|pass|pwd|pin|secret|token|api[_ -]?key|private key password)[^\n:=]{0,15}\s*[:=]\s*)(\S[^\n]*)$"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = out as NSString
        var result = out
        for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            guard !value.hasPrefix("⟨geheim:") else { continue }
            let label = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: " :=\t"))
            result = (result as NSString).replacingCharacters(in: m.range(at: 2), with: store(value, label: label, source: source))
        }
        return result
    }

    private static func labeled(_ line: String) -> (prefix: String, label: String, value: String)? {
        guard let re = try? NSRegularExpression(pattern: #"^(\s*([^:=]{1,40}?)\s*[:=]\s*)(\S.*)$"#),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let p = Range(m.range(at: 1), in: line), let l = Range(m.range(at: 2), in: line), let v = Range(m.range(at: 3), in: line)
        else { return nil }
        return (String(line[p]), String(line[l]), String(line[v]).trimmingCharacters(in: .whitespaces))
    }

    private static func store(_ value: String, label: String, source: String) -> String {
        if let (id, _) = vault.first(where: { $0.value.value == value }) { return "⟨geheim:\(id)⟩" }
        let id = next; next += 1
        vault[id] = Entry(value: value, label: label, source: source, added: Date())
        return "⟨geheim:\(id)⟩"
    }

    // MARK: Einsetzen

    private static let placeholder = try! NSRegularExpression(pattern: #"[⟨<\[{]{1,2}\s*(?:geheim|secret)\s*[:#]\s*(\d+)\s*[⟩>\]}]{1,2}"#)

    static func containsPlaceholder(_ text: String) -> Bool {
        placeholder.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Platzhalter durch echte Werte ersetzen. Unbekannte Nummer → Fehler (nicht raten).
    static func fill(_ text: String) throws -> (text: String, used: [Entry]) {
        var used: [Entry] = []
        var result = text
        for m in placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: result), let nr = Range(m.range(at: 1), in: text), let n = Int(text[nr]) else { continue }
            guard let e = vault[n] else {
                throw NSError(domain: "OSKAR", code: 8, userInfo: [NSLocalizedDescriptionKey:
                    "⟨geheim:\(n)⟩ ist nicht (mehr) bekannt. Lies die Datei mit den Zugangsdaten erneut mit mac_files read."])
            }
            result.replaceSubrange(r, with: e.value)
            used.append(e)
        }
        return (result, used)
    }
}
