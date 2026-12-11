#if os(macOS)
import AppKit

extension Prefs {
    /// Musik (Spotify, Apple Music) leiser, während OSKAR spricht.
    static var duckMusic: Bool {
        get { (UserDefaults.standard.object(forKey: "duckMusic") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "duckMusic") }
    }
    /// Beim Sprechen auf so viel Prozent der eigenen Lautstärke (20…90).
    static var duckLevel: Int {
        get { UserDefaults.standard.object(forKey: "duckLevel") != nil ? min(90, max(20, UserDefaults.standard.integer(forKey: "duckLevel"))) : 50 }
        set { UserDefaults.standard.set(min(90, max(20, newValue)), forKey: "duckLevel") }
    }
}

/// Macht laufende Musik leiser, solange OSKAR spricht oder zuhört, und danach sanft wieder lauter.
///
/// Auf dem Mac gibt es kein systemweites „Ducking“ für andere Apps (anders als `duckOthers` auf iOS) –
/// daher wird die Lautstärke direkt im Player gesenkt (Spotify, Apple Music). Kurze Pausen zwischen zwei
/// Antworten lassen die Musik leise; verstellt man die Lautstärke in der Zeit selbst, bleibt die eigene Einstellung.
@MainActor
final class MusicDucker {
    static let shared = MusicDucker()
    /// Vorübergehend anderer Pegel in Prozent (z. B. nur leicht dämpfen, wenn das Briefing über den Song gesprochen wird).
    var levelOverride: Int?

    private struct Players {
        static let all = [("com.spotify.client", "Spotify"), ("com.apple.Music", "Musik")]
    }
    private struct Ducked: Codable { let bundle: String; let original: Int; let target: Int }

    /// Wie viele Sprachausgaben gerade laufen.
    private var holders = 0
    private var ducked: Ducked? {
        didSet {
            // Für den Fall, dass OSKAR beendet wird oder abstürzt, während die Musik leise ist
            if let ducked, let data = try? JSONEncoder().encode(ducked) { UserDefaults.standard.set(data, forKey: "duckedMusic") }
            else { UserDefaults.standard.removeObject(forKey: "duckedMusic") }
        }
    }
    private var restore: Task<Void, Never>?
    /// Absenken und Anheben laufen streng nacheinander.
    private var chain: Task<Void, Never>?
    private var warned = false

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MusicDucker.shared.restoreNow() }
        }
    }

    /// OSKAR beginnt zu sprechen.
    func duck() {
        holders += 1
        restore?.cancel(); restore = nil
        enqueue()
    }

    /// OSKAR ist fertig – kurz warten (es könnte gleich weitergehen), dann wieder lauter.
    func release() {
        holders = max(0, holders - 1)
        guard holders == 0 else { return }
        restore?.cancel()
        restore = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, self.holders == 0 else { return }
            self.enqueue()
        }
    }

    /// Nach einem Absturz noch leise? Beim Start wiederherstellen.
    func recover() {
        guard let data = UserDefaults.standard.data(forKey: "duckedMusic"),
              let d = try? JSONDecoder().decode(Ducked.self, from: data) else { return }
        ducked = d
        enqueue()
    }

    private func enqueue() {
        let previous = chain
        chain = Task {
            await previous?.value
            await self.apply()
        }
    }

    private func apply() async {
        if holders > 0, ducked == nil, Prefs.duckMusic {
            await lower()
        } else if holders == 0, let d = ducked {
            ducked = nil
            guard let now = await volume(d.bundle) else { return }
            // Selbst verstellt, während OSKAR sprach? Dann bleibt deine Einstellung.
            guard abs(now - d.target) <= 3 else { SpotifyService.log("Musik: Lautstärke selbst geändert – bleibt"); return }
            await fade(d.bundle, from: now, to: d.original, steps: 6)
            SpotifyService.log("Musik wieder lauter: \(d.bundle) → \(d.original)")
        }
    }

    private func lower() async {
        for (bundle, _) in Players.all where isRunning(bundle) {
            guard let v = await playingVolume(bundle), v > 3 else { continue }
            let target = max(1, Int((Double(v) * Double(levelOverride ?? Prefs.duckLevel) / 100).rounded()))
            ducked = Ducked(bundle: bundle, original: v, target: target)
            SpotifyService.log("Musik leiser: \(bundle) \(v) → \(target)")
            await fade(bundle, from: v, to: target, steps: 4)
            return
        }
    }

    /// Beim Beenden sofort (ohne Überblenden) zurück auf die eigene Lautstärke.
    private func restoreNow() {
        guard let d = ducked, isRunning(d.bundle) else { return }
        ducked = nil
        var err: NSDictionary?
        _ = NSAppleScript(source: Self.script(d.bundle, "set sound volume to \(d.original)"))?.executeAndReturnError(&err)
    }

    #if DEBUG
    /// Test: Lautstärke jetzt (ohne Sprechen) kurz absenken und wieder anheben.
    func debugVolume() async -> Int? {
        for (bundle, _) in Players.all where isRunning(bundle) { if let v = await volume(bundle) { return v } }
        return nil
    }
    #endif

    // MARK: Player

    private func isRunning(_ bundle: String) -> Bool {
        // Nur laufende Player ansprechen – sonst würde AppleScript sie starten
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundle }
    }

    private static func script(_ bundle: String, _ body: String) -> String {
        "with timeout of 2 seconds\ntell application id \"\(bundle)\"\n\(body)\nend tell\nend timeout"
    }

    /// Lautstärke, falls der Player gerade spielt.
    private func playingVolume(_ bundle: String) async -> Int? {
        let r = await run(Self.script(bundle, "if player state is playing then return sound volume\nreturn -1"))
        return r.flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
    }

    private func volume(_ bundle: String) async -> Int? {
        guard isRunning(bundle) else { return nil }
        return await run(Self.script(bundle, "return sound volume")).flatMap(Int.init)
    }

    private func fade(_ bundle: String, from: Int, to: Int, steps: Int) async {
        for i in 1...steps {
            let v = from + (to - from) * i / steps
            _ = await run(Self.script(bundle, "set sound volume to \(v)"))
            if i < steps { try? await Task.sleep(for: .milliseconds(20)) }
        }
    }

    /// AppleScript außerhalb des Hauptthreads (Schwarm und Stimme bleiben flüssig).
    private func run(_ source: String) async -> String? {
        do {
            return try await MacScript.appleScript(source, timeout: 3)
        } catch {
            if !warned { warned = true; SpotifyService.log("Musik leiser: \(error.localizedDescription)") }
            return nil
        }
    }
}
#endif
