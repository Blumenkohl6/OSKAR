import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Spielt Musik über Spotify.
///
/// Mit Spotify-Login (Premium): Track suchen und die Wiedergabe per Web-API direkt auf diesem Gerät
/// starten – echtes Autoplay. Läuft die Spotify-App noch nicht, wird sie kurz geweckt.
/// Ohne Login: Spotify mit Track-URI bzw. Suche öffnen (Spotify startet dann nicht zuverlässig selbst).
@MainActor
enum SpotifyService {
    struct Track: Sendable { let uri: String; let name: String; let artist: String; var album: String? = nil }

    /// Schritt-für-Schritt-Protokoll (Konsole), um Wiedergabeprobleme auf dem Gerät nachzuvollziehen.
    static func log(_ s: String) { print("[OSKAR.Spotify] \(s)"); fflush(stdout) }

    @discardableResult
    static func play(query: String) async -> String {
        log("play(\"\(query)\") – eingeloggt: \(SpotifyAuth.shared.isLoggedIn), Client-ID gesetzt: \(!Keychain.get("spotifyClientId").isEmpty)")
        if SpotifyAuth.shared.isLoggedIn {
            do {
                let r = try await playViaAPI(query)
            MusicVisualizer.shared.songStarted()
            return r
            } catch {
                // Fallback unten – Grund mitliefern, damit er im Chat sichtbar ist.
                log("Autoplay fehlgeschlagen: \(error.localizedDescription)")
                let fallback = await openOnly(query)
                return "\(fallback) (Autoplay fehlgeschlagen: \(error.localizedDescription))"
            }
        }
        return await openOnly(query)
    }

    // MARK: - Steuerung

    /// Pause, Fortsetzen, Weiter, Zurück, Lautstärke – im Hintergrund über die Web-API.
    static func control(_ action: String, volume: Int? = nil) async -> String {
        guard SpotifyAuth.shared.isLoggedIn else { return "Für die Musiksteuerung in den Einstellungen bei Spotify anmelden." }
        do {
            let token = try await SpotifyAuth.shared.token()
            let base = "https://api.spotify.com/v1/me/player"
            var (method, path) = ("PUT", "/pause")
            var query: [URLQueryItem] = []
            switch action.lowercased() {
            case "pause", "stop": break
            case "resume", "play", "continue": path = "/play"
            case "next", "skip": (method, path) = ("POST", "/next")
            case "previous", "back": (method, path) = ("POST", "/previous")
            case "volume":
                guard let v = volume, v >= 0 else { return "Welche Lautstärke?" }
                path = "/volume"; query = [.init(name: "volume_percent", value: String(min(100, v)))]
            default: return "Unbekannte Aktion „\(action)“."
            }
            var c = URLComponents(string: base + path)!
            if !query.isEmpty { c.queryItems = query }
            var res = try await request(c.url!, method: method, token: token, body: path == "/play" ? [:] : nil)
            // Kein aktives Gerät (z. B. Spotify länger pausiert) → dieses Gerät gezielt ansprechen
            if res.status == 404, let device = try await localDevice(token: token) {
                c.queryItems = query + [.init(name: "device_id", value: device)]
                res = try await request(c.url!, method: method, token: token, body: path == "/play" ? [:] : nil)
            }
            log("Steuerung \(action) → \(res.status)")
            guard (200..<300).contains(res.status) else {
                return res.status == 404 ? "Spotify spielt gerade auf keinem Gerät." : "Spotify-Fehler \(res.status)."
            }
            switch path {
            case "/pause": MusicVisualizer.shared.songStopped()
            case "/play", "/next", "/previous": MusicVisualizer.shared.songStarted()
            default: break
            }
            return "Erledigt."
        } catch {
            return "Spotify-Steuerung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    // MARK: - Web-API-Wiedergabe

    private static func playViaAPI(_ query: String) async throws -> String {
        let token = try await SpotifyAuth.shared.token()
        guard let track = try await search(query, token: token) else { throw err("Kein Song zu „\(query)“ gefunden.") }
        log("Track: \(track.name) – \(track.artist) (\(track.uri))")

        #if os(iOS)
        // Falls OSKAR gleich in den Hintergrund geht (Spotify wird geöffnet), Zeit zum Fertigstellen sichern.
        // Läuft höchstens ~25 s (Polling unten), unter dem System-Limit von ~30 s.
        let bgTask = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(bgTask) }
        #endif

        var device = try await localDevice(token: token)
        log("Gerät vor Start: \(device ?? "keins")")
        var woke = false
        if device == nil {
            // Spotify-App läuft (noch) nicht als Connect-Gerät → im Hintergrund wecken.
            device = try await wake(track, token: token)
            woke = true
        }

        var status = try await putPlay(track, device: device, token: token, attempts: woke ? 3 : 1)
        if !(200..<300).contains(status) && status != 403 && !woke {
            // Spotify listet das Gerät oft noch, obwohl die App längst beendet ist → jetzt wecken.
            log("Gerät reagiert nicht (veraltet) – Spotify wecken")
            device = try await wake(track, token: token) ?? device
            status = try await putPlay(track, device: device, token: token, attempts: 3)
        }
        guard (200..<300).contains(status) else {
            switch status {
            case 403: throw err("Spotify Premium wird für gezielte Wiedergabe benötigt.")
            case 404: throw err("Spotify-App hat sich nicht als Wiedergabegerät gemeldet.")
            default: throw err("Spotify-Fehler \(status).")
            }
        }
        var c = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let device { c.queryItems = [.init(name: "device_id", value: device)] }
        // Gegenprobe: läuft wirklich etwas? Sonst einmal fortsetzen (z. B. wenn Spotify beim Kaltstart pausiert).
        try await Task.sleep(for: .milliseconds(1500))
        let state = try await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token)
        let playing = (try? JSON.parse(state.data))?["is_playing"]?.bool ?? false
        log("Wiedergabe läuft: \(playing)")
        if !playing {
            let resume = try await request(c.url!, method: "PUT", token: token, body: [:])
            log("Fortsetzen → \(resume.status)")
        }
        return "Spiele „\(track.name)“ von \(track.artist)."
    }

    /// Spotify-App wecken, ohne dass der Nutzer OSKAR verlassen muss, und auf das Gerät warten.
    private static func wake(_ track: Track, token: String) async throws -> String? {
        #if os(iOS)
        // Gesperrt / im Hintergrund lässt iOS keine andere App öffnen – nicht vergeblich warten.
        if UIApplication.shared.applicationState != .active {
            log("Im Hintergrund – Spotify kann erst nach dem Entsperren geweckt werden")
            return nil
        }
        #endif
        #if os(macOS)
        // Mac: Spotify unsichtbar im Hintergrund starten – OSKAR bleibt vorne.
        await launchHidden()
        #elseif canImport(SpotifyiOS)
        // iOS erlaubt keinen unsichtbaren Start fremder Apps. Über das Spotify-SDK kommt Spotify
        // nur kurz nach vorn, startet den Song selbst und springt sofort zu OSKAR zurück.
        if await SpotifyRemote.shared.wakeAndPlay(track.uri) {
            log("Spotify per App Remote geweckt")
        } else {
            openURL(track.uri)
        }
        #else
        openURL(track.uri)
        #endif
        // Warten, bis der Song läuft oder sich das Gerät meldet (Kaltstart: 2–15 s)
        var device: String?
        for i in 0..<40 {
            try await Task.sleep(for: .milliseconds(500))
            if i % 2 == 1, try await isPlaying(track, token: token, quiet: true) { break }
            device = try await localDevice(token: token)
            if device != nil, i >= 3 { break }
        }
        log("Gerät nach Wecken: \(device ?? "keins")")
        return device
    }


    /// Was läuft gerade? (für den Stimmungs-Visualizer)
    static func playbackState() async -> (playing: Bool, uri: String?, name: String, artist: String)? {
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token(),
              let s = try? await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token) else { return nil }
        if s.status == 204 { return (false, nil, "", "") }
        guard let j = try? JSON.parse(s.data) else { return nil }
        let item = j["item"]
        return (j["is_playing"]?.bool ?? false, item?["uri"]?.string, item?["name"]?.string ?? "",
                (item?["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "))
    }

    /// Spielt Spotify gerade irgendetwas? `nil`, wenn das nicht feststellbar ist.
    static func isAnythingPlaying() async -> Bool? {
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token(),
              let s = try? await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token) else { return nil }
        if s.status == 204 { return false }
        return (try? JSON.parse(s.data))?["is_playing"]?.bool ?? false
    }

    /// Läuft genau dieser Song gerade?
    private static func isPlaying(_ track: Track, token: String, quiet: Bool = false) async throws -> Bool {
        let s = try await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token)
        guard let j = try? JSON.parse(s.data) else { return false }
        let ok = j["is_playing"]?.bool == true && j["item"]?["uri"]?.string == track.uri
        if ok && !quiet { log("Song läuft bereits") }
        return ok
    }

    /// Song im Kontext seines Albums starten – so gibt es danach einen „nächsten Song“ statt Stille.
    private static func playBody(_ track: Track) -> [String: JSON] {
        guard let album = track.album else { return ["uris": [.string(track.uri)]] }
        return ["context_uri": .string(album), "offset": ["uri": .string(track.uri)]]
    }

    private static func putPlay(_ track: Track, device: String?, token: String, attempts: Int) async throws -> Int {
        var c = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let device { c.queryItems = [.init(name: "device_id", value: device)] }
        var status = 0
        for attempt in 0..<attempts {
            let res = try await request(c.url!, method: "PUT", token: token, body: playBody(track))
            status = res.status
            log("PUT play (Versuch \(attempt + 1)) → \(status) \(String(data: res.data, encoding: .utf8)?.prefix(120) ?? "")")
            if (200..<300).contains(status) || status == 403 { break }
            // 404/5xx = Gerät noch nicht bereit → kurz warten und erneut versuchen
            if attempt < attempts - 1 { try await Task.sleep(for: .seconds(Double(attempt + 1))) }
        }
        return status
    }

    /// ID des Spotify-Geräts auf diesem iPhone/iPad/Mac (oder des aktiven, falls keins passt).
    private static func localDevice(token: String) async throws -> String? {
        let (data, _) = try await request(URL(string: "https://api.spotify.com/v1/me/player/devices")!, token: token)
        let devices = (try JSON.parse(data))["devices"]?.array ?? []
        log("Geräte: " + devices.map { "\($0["name"]?.string ?? "?") [\($0["type"]?.string ?? "?"), aktiv: \($0["is_active"]?.bool ?? false), eingeschränkt: \($0["is_restricted"]?.bool ?? false)]" }.joined(separator: "; "))
        #if os(iOS)
        let ownType = UIDevice.current.userInterfaceIdiom == .pad ? "Tablet" : "Smartphone"
        let ownName = UIDevice.current.name
        #else
        let ownType = "Computer"
        let ownName = Host.current().localizedName ?? ""
        #endif
        let usable = devices.filter { $0["is_restricted"]?.bool != true && $0["id"]?.string != nil }
        // iPadOS/iOS geben Apps nur „iPad“/„iPhone“ als Gerätenamen – daher mehrstufig suchen.
        if let d = usable.first(where: { $0["name"]?.string == ownName }) { return d["id"]?.string }
        let sameType = usable.filter { ($0["type"]?.string ?? "").caseInsensitiveCompare(ownType) == .orderedSame }
        if let d = sameType.first(where: { $0["is_active"]?.bool == true }) ?? sameType.first { return d["id"]?.string }
        #if os(iOS)
        // Spotify meldet iPads teils als „Smartphone“ – dann das einzige Mobilgerät nehmen.
        let mobile = usable.filter { ["smartphone", "tablet"].contains(($0["type"]?.string ?? "").lowercased()) }
        if mobile.count == 1 { return mobile[0]["id"]?.string }
        #endif
        return nil
    }

    static func search(_ query: String, token: String) async throws -> Track? {
        var c = URLComponents(string: "https://api.spotify.com/v1/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "track"),
                        .init(name: "limit", value: "10"),
                        // Land aus den Geräteeinstellungen – „from_token“ bräuchte den Scope user-read-private (→ 403)
                        .init(name: "market", value: Locale.current.region?.identifier ?? "DE")]
        let (data, status) = try await request(c.url!, token: token)
        if status != 200 { log("Suche → \(status) \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")") }
        let items = (try JSON.parse(data)["tracks"]?["items"]?.array ?? []).compactMap { item -> Track? in
            guard let uri = item["uri"]?.string else { return nil }
            return Track(uri: uri, name: item["name"]?.string ?? "",
                         artist: (item["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "),
                         album: item["album"]?["uri"]?.string)
        }
        // Spotifys Reihenfolge ist bei freien Suchbegriffen unzuverlässig → bester Wort-Treffer gewinnt,
        // bei Gleichstand bleibt Spotifys Reihenfolge (Popularität) entscheidend.
        let wanted = words(query)
        let best = items.enumerated().max { a, b in
            let sa = score(a.element, wanted), sb = score(b.element, wanted)
            return sa != sb ? sa < sb : a.offset > b.offset
        }?.element
        log("Kandidaten: " + items.prefix(10).map { "\($0.name) – \($0.artist) [\(String(format: "%.2f", score($0, wanted)))]" }.joined(separator: " | "))
        if let best { log("Suche „\(query)“ → \(best.name) – \(best.artist) (aus \(items.count) Treffern)") }
        return best
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 })
    }

    /// Anteil der Suchwörter, die in Titel + Interpret vorkommen; Titeltreffer zählen doppelt.
    private static func score(_ t: Track, _ wanted: Set<String>) -> Double {
        guard !wanted.isEmpty else { return 0 }
        let title = words(t.name), artist = words(t.artist)
        let hits = wanted.reduce(0.0) { $0 + (title.contains($1) ? 2 : artist.contains($1) ? 1 : 0) }
        // Live-, Karaoke- und Cover-Versionen leicht abwerten
        let penalty = ["karaoke", "instrumental", "cover", "tribute"].contains { title.contains($0) || artist.contains($0) } ? 1.5 : 0
        return hits - penalty
    }

    private static func request(_ url: URL, method: String = "GET", token: String,
                                body: [String: JSON]? = nil) async throws -> (data: Data, status: Int) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSON.object(body).data()
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: - Fallback ohne Login

    private static func openOnly(_ query: String) async -> String {
        if let track = try? await searchWithClientCredentials(query) {
            openURL(track.uri)
            return "„\(track.name)“ von \(track.artist) in Spotify geöffnet."
        }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? query
        openURL("spotify:search:\(encoded)")
        return "Spotify-Suche nach „\(query)“ geöffnet. Für automatisches Abspielen in den Einstellungen bei Spotify anmelden."
    }

    private static func searchWithClientCredentials(_ query: String) async throws -> Track? {
        let id = Keychain.get("spotifyClientId"), secret = Keychain.get("spotifyClientSecret")
        guard !id.isEmpty, !secret.isEmpty else { return nil }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("Basic " + Data("\(id):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=client_credentials".utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let token = try JSON.parse(data)["access_token"]?.string else { return nil }
        return try await search(query, token: token)
    }

    #if os(macOS)
    private static func launchHidden() async {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.hides = true
        cfg.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: cfg)
        log("Spotify versteckt gestartet")
    }
    #endif

    private static func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Spotify", code: 2, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
