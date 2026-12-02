import Foundation
import AuthenticationServices
import CryptoKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Spotify-Login per OAuth PKCE (kein Client-Secret nötig).
/// Im Spotify-Developer-Dashboard muss bei der App die Redirect-URI `oskar://spotify-callback` eingetragen sein.
@MainActor
final class SpotifyAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SpotifyAuth()
    static let redirectURI = "oskar://spotify-callback"
    private static let scopes = "user-modify-playback-state user-read-playback-state"

    private var session: ASWebAuthenticationSession?
    private var accessToken = ""
    private var expiry = Date.distantPast

    var isLoggedIn: Bool { !Keychain.get("spotifyRefreshToken").isEmpty }

    func logout() {
        Keychain.set("spotifyRefreshToken", "")
        accessToken = ""
        expiry = .distantPast
    }

    func login() async throws {
        let clientID = Keychain.get("spotifyClientId")
        guard !clientID.isEmpty else { throw err("Bitte zuerst die Spotify-Client-ID eintragen.") }

        let verifier = Self.randomVerifier()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: Self.scopes),
        ]

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: "oskar") { url, error in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? self.err("Login abgebrochen.")) }
            }
            s.presentationContextProvider = self
            session = s
            s.start()
        }
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw err("Spotify hat keinen Code zurückgegeben – ist die Redirect-URI im Dashboard eingetragen?")
        }
        try await tokenRequest([
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": Self.redirectURI, "client_id": clientID, "code_verifier": verifier,
        ])
    }

    /// Gültiges Access-Token, bei Bedarf per Refresh-Token erneuert.
    func token() async throws -> String {
        if !accessToken.isEmpty, expiry > Date().addingTimeInterval(60) { return accessToken }
        let refresh = Keychain.get("spotifyRefreshToken")
        guard !refresh.isEmpty else { throw err("Nicht bei Spotify angemeldet.") }
        try await tokenRequest(["grant_type": "refresh_token", "refresh_token": refresh,
                                "client_id": Keychain.get("spotifyClientId")])
        return accessToken
    }

    private func tokenRequest(_ form: [String: String]) async throws {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&").utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = try JSON.parse(data)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let token = json["access_token"]?.string else {
            if form["grant_type"] == "refresh_token" { logout() }
            throw err("Spotify-Anmeldung fehlgeschlagen: \(json["error_description"]?.string ?? json["error"]?.string ?? "unbekannt")")
        }
        accessToken = token
        expiry = Date().addingTimeInterval(Double(json["expires_in"]?.int ?? 3600))
        if let refresh = json["refresh_token"]?.string { Keychain.set("spotifyRefreshToken", refresh) }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(iOS)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
            #else
            return NSApp.keyWindow ?? ASPresentationAnchor()
            #endif
        }
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }

    private func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Spotify", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
