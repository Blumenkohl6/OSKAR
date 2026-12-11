import Foundation
#if os(iOS)
import UIKit
#endif

/// Der eigentliche SafeWake-Ablauf: Briefing erstellen → vorlesen → Song starten.
/// Unabhängig von der Oberfläche, damit er auch im Hintergrund läuft – direkt nach dem Wecker,
/// ohne das Gerät entsperren zu müssen.
@MainActor
enum SafeWakeRunner {
    private static var running = false
    /// Wird aufgerufen, wenn das Briefing fertig ist (die App zeigt es dann im Chat).
    static var onBriefing: ((Briefing, String) -> Void)?

    private static let lastKey = "lastSafeWake"
    private static let pendingSongKey = "pendingSafeWakeSong"

    /// Kompletter Ablauf. Gibt Briefing und Spotify-Ergebnis zurück.
    @discardableResult
    static func run() async throws -> (Briefing, String)? {
        guard !running else { return nil }
        running = true
        defer { running = false }
        #if os(iOS)
        // Im Hintergrund Zeit sichern; während OSKAR spricht, hält die Audio-Wiedergabe die App wach.
        let bg = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(bg) }
        #endif
        SwarmSignal.shared.mode = .thinking
        let b: Briefing
        do {
            b = try await BriefingService.generate()
        } catch {
            SwarmSignal.shared.mode = .idle
            throw error
        }
        UserDefaults.standard.set(["text": b.briefing, "date": Date().timeIntervalSince1970], forKey: lastKey)
        if Prefs.briefingFormat == .radio {
            return await runRadio(b)
        }
        await SpeechOutput.shared.speak(b.briefing)

        // Musik danach: passend zum Tag (Modell wählt), fester Song/Playlist oder gar keine
        var result = ""
        let music = Prefs.briefingMusic
        let fixed = Prefs.briefingMusicQuery
        let query = music == .auto ? b.song_query : music == .fixed ? fixed : ""
        let kind: SpotifyService.PlayKind = music == .fixed ? Prefs.briefingMusicKind : .track
        if !query.isEmpty {
            result = await SpotifyService.play(query: query, kind: kind)
            if music == .auto { Prefs.recentSongs = Prefs.recentSongs + [query] }
            if !result.hasPrefix("Spiele „") && !isActive {
                // Gesperrt und Spotify lief nicht → Spotify lässt sich erst nach dem Entsperren wecken.
                UserDefaults.standard.set(query, forKey: pendingSongKey)
                UserDefaults.standard.set(kind.rawValue, forKey: pendingSongKey + "Kind")
                result = "Musik startet, sobald du das Gerät entsperrst: \(query)"
            }
        } else if music == .fixed {
            result = "Kein fester Song eingestellt."
        }
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) { WakeCheck.shared.keepAliveUntilDeadline() }
        #endif
        onBriefing?(b, result)
        return (b, result)
    }

    /// Wie im Radio: erst startet der zum Tag passende Song, nach etwa 3 Sekunden spricht OSKAR das Briefing
    /// über die leicht gedämpfte Musik, danach läuft der Song normal weiter.
    private static func runRadio(_ b: Briefing) async -> (Briefing, String)? {
        let music = Prefs.briefingMusic
        let query = music == .fixed ? Prefs.briefingMusicQuery : b.song_query
        let kind: SpotifyService.PlayKind = music == .fixed ? Prefs.briefingMusicKind : .track
        var result = ""
        if music != .none, !query.isEmpty {
            result = await SpotifyService.play(query: query, kind: kind)
            if music == .auto { Prefs.recentSongs = Prefs.recentSongs + [query] }
        }
        let playing = result.hasPrefix("Spiele „")
        if playing { try? await Task.sleep(for: .seconds(3)) }
        #if os(macOS)
        MusicDucker.shared.levelOverride = max(Prefs.duckLevel, 55) // etwas leiser, Musik bleibt präsent
        defer { MusicDucker.shared.levelOverride = nil }
        #endif
        await SpeechOutput.shared.speak(b.briefing)
        if !playing, !query.isEmpty, !isActive {
            // Gesperrt und Spotify lief nicht → nach dem Entsperren nachholen
            UserDefaults.standard.set(query, forKey: pendingSongKey)
            UserDefaults.standard.set(kind.rawValue, forKey: pendingSongKey + "Kind")
            result = "Musik startet, sobald du das Gerät entsperrst: \(query)"
        }
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) { WakeCheck.shared.keepAliveUntilDeadline() }
        #endif
        onBriefing?(b, result)
        return (b, result)
    }

    /// Nach dem Entsperren / Öffnen: Song nachholen, falls er im gesperrten Zustand nicht starten konnte.
    static func playPendingSong() {
        guard let q = UserDefaults.standard.string(forKey: pendingSongKey) else { return }
        let kind = UserDefaults.standard.string(forKey: pendingSongKey + "Kind").flatMap(SpotifyService.PlayKind.init) ?? .track
        UserDefaults.standard.removeObject(forKey: pendingSongKey)
        Task { await SpotifyService.play(query: q, kind: kind) }
    }

    /// Briefing-Text der letzten Stunde (zum Anzeigen, wenn die App danach geöffnet wird).
    static func recentBriefingText() -> String? {
        guard let d = UserDefaults.standard.dictionary(forKey: lastKey),
              let text = d["text"] as? String, let ts = d["date"] as? Double,
              Date().timeIntervalSince1970 - ts < 3600 else { return nil }
        return text
    }

    static var isActive: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #else
        return true
        #endif
    }
}
