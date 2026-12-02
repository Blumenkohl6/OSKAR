import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Stimmung des laufenden Songs. Der Schwarm bewegt sich passend dazu,
/// statt auf einzelne Beats zu reagieren.
enum MusicMood: String, CaseIterable, Sendable {
    case entspannt, vertraeumt, elegant, romantisch, froehlich, festlich, episch, energisch, wild, melancholisch

    var label: String {
        switch self {
        case .entspannt: "entspannt"
        case .vertraeumt: "verträumt"
        case .elegant: "elegant"
        case .romantisch: "romantisch"
        case .froehlich: "fröhlich"
        case .festlich: "festlich"
        case .episch: "episch"
        case .energisch: "energisch"
        case .wild: "wild"
        case .melancholisch: "melancholisch"
        }
    }

    /// Wie sich die Wolke bei dieser Stimmung bewegt. Alles wird weich überblendet.
    struct Motion {
        var speed: Float = 1      // Rotationstempo
        var chaos: Float = 0      // ungeordnetes Durcheinanderwirbeln (schnelle, wilde Songs)
        var chaosRate: Float = 1  // wie hektisch das Wirbeln ist
        var sway: Float = 0       // weiches Wogen der Oberfläche
        var swayRate: Float = 0.3 // Hz
        var swirl: Float = 0      // gegenläufig gleitende Bänder (elegant, fließend)
        var spread: Float = 1     // Wolke lockerer (>1) oder dichter (<1)
        var bob: Float = 0        // sanftes Schweben auf und ab
        var lift: Float = 0       // hebt (+) / lässt hängen (−)

        mutating func approach(_ t: Motion, _ k: Float) {
            speed += (t.speed - speed) * k; chaos += (t.chaos - chaos) * k
            chaosRate += (t.chaosRate - chaosRate) * k; sway += (t.sway - sway) * k
            swayRate += (t.swayRate - swayRate) * k; swirl += (t.swirl - swirl) * k
            spread += (t.spread - spread) * k; bob += (t.bob - bob) * k; lift += (t.lift - lift) * k
        }
    }

    var motion: Motion {
        var m = Motion()
        switch self {
        case .entspannt:
            m.speed = 0.5; m.sway = 0.04; m.swayRate = 0.18; m.swirl = 0.15; m.spread = 1.05; m.bob = 0.02
        case .vertraeumt:
            m.speed = 0.55; m.chaos = 0.02; m.chaosRate = 0.3; m.sway = 0.06; m.swayRate = 0.14
            m.swirl = 0.3; m.spread = 1.2; m.bob = 0.03
        case .elegant:
            m.speed = 0.85; m.sway = 0.025; m.swayRate = 0.3; m.swirl = 1.0; m.spread = 0.95
        case .romantisch:
            m.speed = 0.7; m.sway = 0.05; m.swayRate = 0.35; m.swirl = 0.4; m.bob = 0.02
        case .froehlich:
            m.speed = 1.4; m.chaos = 0.04; m.chaosRate = 1.2; m.sway = 0.05; m.swayRate = 0.9
            m.swirl = 0.4; m.spread = 1.1; m.bob = 0.045; m.lift = 0.03
        case .festlich:
            m.speed = 1.1; m.chaos = 0.03; m.chaosRate = 0.9; m.sway = 0.04; m.swayRate = 0.5
            m.swirl = 0.6; m.spread = 1.1; m.bob = 0.03; m.lift = 0.02
        case .episch:
            m.speed = 1.15; m.chaos = 0.04; m.chaosRate = 0.6; m.sway = 0.09; m.swayRate = 0.22
            m.swirl = 0.5; m.spread = 1.25
        case .energisch:
            m.speed = 1.9; m.chaos = 0.12; m.chaosRate = 1.8; m.sway = 0.05; m.swayRate = 1.1
            m.swirl = 0.6; m.spread = 1.15
        case .wild:
            m.speed = 2.6; m.chaos = 0.24; m.chaosRate = 2.6; m.sway = 0.07; m.swayRate = 1.6
            m.swirl = 0.8; m.spread = 1.3
        case .melancholisch:
            m.speed = 0.45; m.sway = 0.03; m.swayRate = 0.15; m.swirl = 0.1; m.spread = 0.95; m.lift = -0.05
        }
        return m
    }

    static func from(_ text: String) -> MusicMood? {
        let t = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
        let keys: [(String, MusicMood)] = [("entspannt", .entspannt), ("vertraeumt", .vertraeumt), ("vertraumt", .vertraeumt),
            ("elegant", .elegant), ("romantisch", .romantisch), ("froehlich", .froehlich), ("frohlich", .froehlich),
            ("festlich", .festlich), ("episch", .episch), ("energisch", .energisch), ("wild", .wild),
            ("melancholisch", .melancholisch)]
        // Das zuerst genannte Wort zählt (Antworten wie „energisch, nicht episch“)
        return keys.compactMap { k in t.range(of: k.0).map { ($0.lowerBound, k.1) } }.min { $0.0 < $1.0 }?.1
    }
}

/// Bestimmt die Stimmung eines Songs mit dem gerade verfügbaren Modell (lokal, KIT oder Claude)
/// und merkt sie sich, damit jeder Song nur einmal nachgefragt wird.
@MainActor
enum SongMoodClassifier {
    private static let cacheKey = "songMoods3"

    static func mood(uri: String, name: String, artist: String) async -> MusicMood? {
        var cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
        if let raw = cache[uri], let m = MusicMood(rawValue: raw) { return m }
        let prompt = """
        Welche Stimmung hat der Song „\(name)“ von \(artist)? \
        Antworte mit genau einem Wort aus dieser Liste: \
        \(MusicMood.allCases.map(\.rawValue).joined(separator: ", ")). \
        entspannt = ruhig und gelassen, vertraeumt = schwebend, elegant = edel und fließend (z. B. Klassik, Jazz-Balladen), \
        romantisch = Liebeslied, froehlich = gut gelaunt, festlich = feierlich (z. B. Weihnachten), \
        episch = groß und dramatisch, energisch = schnell und treibend, wild = sehr schnell und chaotisch (Metal, Drum and Bass), \
        melancholisch = traurig. \
        Am wichtigsten ist das Tempo: schnelle, laute, treibende Songs (Rock, Dance, Metal) sind energisch oder wild, \
        nicht episch; episch nur für langsam aufbauende, große Stücke (Filmmusik, Hymnen).
        """
        guard let plan = try? Assistant.plan() else { return nil }
        for backend in plan {
            let reply: String?
            switch backend {
            case .claude:
                var c = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
                c.effort = "low"
                reply = (try? await c.send(system: "Du ordnest Songs einer Stimmung zu.",
                                           messages: [["role": "user", "content": .string(prompt)]], maxTokens: 400))
                    .map { ClaudeClient.text(of: $0) }
            case .kit:
                reply = try? await KitToolboxAgent.quick(prompt)
            case .local:
                #if canImport(FoundationModels)
                if #available(iOS 26.0, macOS 26.0, *) {
                    reply = try? await LanguageModelSession().respond(to: prompt).content
                } else { reply = nil }
                #else
                reply = nil
                #endif
            }
            if let reply { SpotifyService.log("Stimmungs-Antwort (\(backend.rawValue)): \(reply.prefix(80))") }
            if let reply, let m = MusicMood.from(reply) {
                cache[uri] = m.rawValue
                if cache.count > 300 { cache = [uri: m.rawValue] }
                UserDefaults.standard.set(cache, forKey: cacheKey)
                return m
            }
        }
        return nil
    }
}
