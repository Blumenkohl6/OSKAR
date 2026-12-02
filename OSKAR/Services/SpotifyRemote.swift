#if os(iOS) && canImport(SpotifyiOS)
import Foundation
import SpotifyiOS

/// Weckt die Spotify-App über das offizielle Spotify-SDK (App Remote) und lässt sie den Song starten.
/// Spotify kommt dabei nur kurz nach vorn und springt über die Redirect-URI `oskar://spotify-callback`
/// automatisch zu OSKAR zurück – der Nutzer bleibt in OSKAR.
/// Beim allerersten Mal fragt Spotify einmalig nach der Erlaubnis „App Remote Control“.
@MainActor
final class SpotifyRemote: NSObject {
    static let shared = SpotifyRemote()
    private var remote: SPTAppRemote?
    private var remoteClientID = ""

    private func appRemote() -> SPTAppRemote? {
        let id = Keychain.get("spotifyClientId")
        guard !id.isEmpty, let redirect = URL(string: SpotifyAuth.redirectURI) else { return nil }
        if remote == nil || remoteClientID != id {
            let cfg = SPTConfiguration(clientID: id, redirectURL: redirect)
            remote = SPTAppRemote(configuration: cfg, logLevel: .error)
            remoteClientID = id
        }
        return remote
    }

    /// Spotify mit diesem Song starten und zurück zu OSKAR springen. `false`, wenn Spotify fehlt.
    func wakeAndPlay(_ uri: String) async -> Bool {
        guard let r = appRemote() else { return false }
        return await withCheckedContinuation { cont in
            r.authorizeAndPlayURI(uri) { ok in cont.resume(returning: ok) }
        }
    }

    /// Rücksprung von Spotify (`oskar://spotify-callback?...`). Gibt `true` zurück, wenn die URL von hier stammt.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "oskar", url.host == "spotify-callback", let r = remote else { return false }
        let params = r.authorizationParameters(from: url) ?? [:]
        if let e = params[SPTAppRemoteErrorDescriptionKey] {
            SpotifyService.log("App Remote: \(e)")
        } else {
            SpotifyService.log("Zurück von Spotify (App Remote)")
        }
        return true
    }
}
#endif
