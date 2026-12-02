import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Spielt Musik über die Spotify-App.
///
/// Stufe 1 (jetzt): Track per Spotify-Web-API suchen (Client-Credentials, nur Suche)
/// und die Spotify-App mit der Track-URI öffnen. Ohne Zugangsdaten → Spotify-Suche öffnen.
/// Stufe 2 (später): Spotify iOS SDK (SPTAppRemote) bzw. Web-API-Player mit Nutzer-Login
/// für garantiertes Autoplay, Lautstärke-Fade und Wiedergabe-Status.
enum SpotifyService {
    struct Track: Sendable { let uri: String; let name: String; let artist: String }

    @discardableResult
    static func play(query: String) async -> String {
        if let track = try? await search(query) {
            await open("\(track.uri)")
            return "Spiele „\(track.name)“ von \(track.artist) in Spotify."
        }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? query
        await open("spotify:search:\(encoded)")
        return "Spotify-Suche nach „\(query)“ geöffnet (für Autoplay Spotify-Client-ID in den Einstellungen hinterlegen)."
    }

    static func search(_ query: String) async throws -> Track? {
        let id = Keychain.get("spotifyClientId"), secret = Keychain.get("spotifyClientSecret")
        guard !id.isEmpty, !secret.isEmpty else { return nil }

        var tokenReq = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("Basic " + Data("\(id):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = Data("grant_type=client_credentials".utf8)
        let (tokenData, _) = try await URLSession.shared.data(for: tokenReq)
        guard let token = try JSON.parse(tokenData)["access_token"]?.string else { return nil }

        var c = URLComponents(string: "https://api.spotify.com/v1/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "track"), .init(name: "limit", value: "1")]
        var req = URLRequest(url: c.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let item = try JSON.parse(data)["tracks"]?["items"]?.array?.first,
              let uri = item["uri"]?.string else { return nil }
        return Track(uri: uri, name: item["name"]?.string ?? query,
                     artist: item["artists"]?.array?.first?["name"]?.string ?? "")
    }

    @MainActor
    private static func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }
}
