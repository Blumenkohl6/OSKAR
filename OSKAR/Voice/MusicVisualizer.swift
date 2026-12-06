import Foundation

/// Lässt den Schwarm zur Stimmung des laufenden Spotify-Songs passend bewegen:
/// entspannter Song → entspannte Wolke, schneller Song → wild wirbelnde Wolke, edler Song → elegant gleitend.
///
/// Die Stimmung bestimmt das gerade verfügbare Modell anhand von Titel und Interpret (einmal pro Song,
/// danach gemerkt). Kein Mikrofon nötig – funktioniert auch mit Kopfhörern.
/// Beobachtet alle paar Sekunden, ob und welcher Song läuft (auch nach „nächster Song“ oder Pause in Spotify).
@MainActor
final class MusicVisualizer {
    static let shared = MusicVisualizer()

    private var watchTask: Task<Void, Never>?
    private var currentURI: String?

    private init() {}

    /// Nach Start/Fortsetzen/Wechsel eines Songs aufrufen.
    func songStarted() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self else { return }
                if let st = await SpotifyService.playbackState(), st.playing, let uri = st.uri {
                    misses = 0
                    // Takt-Uhr nachführen: Songposition + Zeitpunkt der Messung
                    if let pos = st.progress { SwarmSignal.shared.songPosition = (pos, Date()) }
                    if uri != self.currentURI {
                        self.currentURI = uri
                        let mood = Prefs.musicVisualizer
                            ? await SongMoodClassifier.mood(uri: uri, name: st.name, artist: st.artist) : nil
                        // Song kann inzwischen gewechselt haben
                        if self.currentURI == uri {
                            SwarmSignal.shared.musicMood = mood
                            SpotifyService.log("Song-Stimmung „\(st.name)“: \(mood?.label ?? "unbekannt")")
                        }
                    }
                } else {
                    misses += 1
                    SwarmSignal.shared.musicMood = nil
                    SwarmSignal.shared.songPosition = nil
                    self.currentURI = nil
                    // länger nichts → Beobachten beenden (startet beim nächsten Song wieder)
                    if misses >= 6 { self.watchTask = nil; return }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Musik wurde pausiert.
    func songStopped() {
        SwarmSignal.shared.musicMood = nil
        SwarmSignal.shared.songPosition = nil
        currentURI = nil
    }
}
