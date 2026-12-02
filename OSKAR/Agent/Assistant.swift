import Foundation

/// Welches Gehirn OSKAR benutzt.
enum AIEngine: String, CaseIterable, Identifiable {
    /// Lokal zuerst (offline, kostenlos), Claude als Rückfallebene – und umgekehrt, falls lokal nicht geht.
    case auto
    /// Nur Apple Intelligence auf dem Gerät.
    case local
    /// Nur Claude in der Cloud.
    case claude
    /// Nur die KI-Toolbox des KIT (OpenAI-kompatibel).
    case kit

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatisch"
        case .local: return "Nur lokal (Apple Intelligence)"
        case .claude: return "Nur Claude"
        case .kit: return "Nur KIT KI-Toolbox"
        }
    }
}

enum Backend: String { case local = "lokal", kit = "KIT KI-Toolbox", claude = "Claude" }

/// Leitet Anfragen an das lokale Modell oder Claude – mit gegenseitigem Fallback,
/// damit OSKAR antwortet, solange mindestens eins von beiden verfügbar ist.
@MainActor
final class Assistant {
    private let claude = OskarAgent()
    private let kit = KitToolboxAgent()
    private var local: AnyObject?
    private(set) var lastBackend: Backend?
    var onStatus: ((String) -> Void)? {
        didSet {
            claude.onStatus = onStatus
            kit.onStatus = onStatus
            if #available(iOS 26.0, macOS 26.0, *) { LocalAgent.onStatus = onStatus }
        }
    }

    /// Bildschirmsteuerung auf dem Mac braucht Bildverständnis → das kann nur Claude.
    private static var needsVision: Bool {
        #if os(macOS)
        return Prefs.computerControl
        #else
        return false
        #endif
    }

    /// Reihenfolge der Backends für die aktuelle Situation.
    static func plan() throws -> [Backend] {
        let localStatus = LocalModel.status
        let hasKey = !Keychain.get("anthropicKey").isEmpty
        let preferClaude = needsVision

        let order: [Backend]
        switch Prefs.engine {
        case .local: order = [.local]
        case .claude: order = [.claude]
        case .kit: order = [.kit]
        // Lokal (offline, kostenlos) → KIT (kostenlos im KIT-Netz) → Claude (stärkstes Modell)
        case .auto: order = preferClaude ? [.claude, .local, .kit] : [.local, .kit, .claude]
        }
        let usable = order.filter {
            switch $0 {
            case .local: return localStatus.available
            case .kit: return KitToolboxAgent.isConfigured
            case .claude: return hasKey
            }
        }
        guard !usable.isEmpty else {
            var why: [String] = []
            if order.contains(.local) { why.append(localStatus.reason) }
            if order.contains(.kit) { why.append("KI-Toolbox nicht eingerichtet (API-Key und Modell).") }
            if order.contains(.claude) { why.append("Kein Claude-API-Key hinterlegt.") }
            throw NSError(domain: "OSKAR", code: 30, userInfo: [NSLocalizedDescriptionKey: why.joined(separator: " ")])
        }
        return usable
    }

    func ask(_ text: String) async throws -> String {
        var lastError: Error?
        for backend in try Self.plan() {
            do {
                let answer: String
                switch backend {
                case .claude:
                    answer = try await claude.ask(text)
                case .kit:
                    answer = try await kit.ask(text)
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    answer = try await localAgent().ask(text)
                }
                lastBackend = backend
                return answer
            } catch {
                lastError = error
                onStatus?("\(backend.rawValue) nicht erreichbar – versuche Alternative …")
            }
        }
        throw lastError ?? NSError(domain: "OSKAR", code: 31, userInfo: [NSLocalizedDescriptionKey: "Kein Modell verfügbar."])
    }

    func prewarm() {
        if #available(iOS 26.0, macOS 26.0, *), LocalModel.status.available { localAgent().prewarm() }
    }

    func reset() {
        claude.reset()
        kit.reset()
        if #available(iOS 26.0, macOS 26.0, *) { (local as? LocalAgent)?.reset() }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private func localAgent() -> LocalAgent {
        if let a = local as? LocalAgent { return a }
        let a = LocalAgent()
        local = a
        return a
    }
}
