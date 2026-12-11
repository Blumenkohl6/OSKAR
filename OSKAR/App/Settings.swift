import Foundation
import Security

/// Kleine Keychain-Hülle für Geheimnisse (API-Keys).
enum Keychain {
    private static let service = "de.oskar.assistant"

    static func get(_ key: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func set(_ key: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Nicht-geheime Einstellungen (UserDefaults).
enum Prefs {
    private static let d = UserDefaults.standard

    static var engine: AIEngine {
        get { AIEngine(rawValue: d.string(forKey: "engine") ?? "") ?? .auto }
        set { d.set(newValue.rawValue, forKey: "engine") }
    }
    static var kitBaseURL: String {
        get { d.string(forKey: "kitBaseURL") ?? KitToolboxAgent.defaultBaseURL }
        set { d.set(newValue, forKey: "kitBaseURL") }
    }
    static var kitModel: String {
        get { d.string(forKey: "kitModel") ?? "" }
        set { d.set(newValue, forKey: "kitModel") }
    }
    /// Nicht jedes Toolbox-Modell kann Function Calling – dann hier abschalten.
    static var kitToolsEnabled: Bool {
        get { d.object(forKey: "kitTools") as? Bool ?? true }
        set { d.set(newValue, forKey: "kitTools") }
    }
    static var model: String {
        get { d.string(forKey: "model") ?? "claude-opus-5-5" }
        set { d.set(newValue, forKey: "model") }
    }
    /// "de-DE" oder "en-US" – Sprache für Spracherkennung und Standardstimme.
    static var language: String {
        get { d.string(forKey: "language") ?? (Locale.current.language.languageCode?.identifier == "en" ? "en-US" : "de-DE") }
        set { d.set(newValue, forKey: "language") }
    }
    /// Optional – an diesem Tag gibt es ein Geburtstags-Briefing samt Song.
    static var birthday: Date? {
        get { d.object(forKey: "birthday") as? Date }
        set { d.set(newValue, forKey: "birthday") }
    }
    static var userName: String {
        get { d.string(forKey: "userName") ?? "" }
        set { d.set(newValue, forKey: "userName") }
    }
    /// Mac: darf OSKAR Maus/Tastatur steuern? Standard aus.
    static var computerControl: Bool {
        get { d.bool(forKey: "computerControl") }
        set { d.set(newValue, forKey: "computerControl") }
    }
    /// Schwarm bewegt sich passend zur Stimmung des laufenden Songs.
    /// Vom Nutzer gewählte Stimme (Identifier), leer = automatisch die beste.
    static var voiceID: String {
        get { d.string(forKey: "voiceID") ?? "" }
        set { d.set(newValue, forKey: "voiceID") }
    }
    /// Grund-Sprechtempo (1.0 = normal). Emotionen variieren davon ausgehend nur leicht.
    static var speechRate: Double {
        get { (d.object(forKey: "speechRate") as? Double).map { min(1.5, max(0.7, $0)) } ?? 1.0 }
        set { d.set(newValue, forKey: "speechRate") }
    }
    static var musicVisualizer: Bool {
        get { d.object(forKey: "musicVisualizer") as? Bool ?? true }
        set { d.set(newValue, forKey: "musicVisualizer") }
    }
    /// Zuletzt gespielte Songs, damit SafeWake nicht jeden Tag dasselbe wählt.
    static var recentSongs: [String] {
        get { d.stringArray(forKey: "recentSongs") ?? [] }
        set { d.set(Array(newValue.suffix(14)), forKey: "recentSongs") }
    }
}
