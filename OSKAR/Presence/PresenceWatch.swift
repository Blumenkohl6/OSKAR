#if os(macOS)
import Foundation
import AppKit
import ApplicationServices
import Observation

extension Prefs {
    private static var d: UserDefaults { .standard }
    /// Anwesenheit erkennen (weg / zurück am Mac).
    static var presenceOn: Bool {
        get { d.bool(forKey: "presenceOn") }
        set { d.set(newValue, forKey: "presenceOn") }
    }
    /// Ab so vielen Minuten ohne Eingabe gilt man als weg.
    /// Ab so vielen Sekunden ohne Eingabe gilt man als weg (frei einstellbar, ab 10 s – z. B. zum Testen).
    static var presenceAwaySeconds: Int {
        get {
            if d.object(forKey: "presenceAwaySeconds") != nil { return max(10, d.integer(forKey: "presenceAwaySeconds")) }
            if d.object(forKey: "presenceAwayMinutes") != nil { return max(1, d.integer(forKey: "presenceAwayMinutes")) * 60 } // frühere Einstellung
            return 300
        }
        set { d.set(max(10, newValue), forKey: "presenceAwaySeconds") }
    }

    /// „10 Sekunden“, „5 Minuten“, „1 Minute 30 Sekunden“
    static func durationText(_ seconds: Int) -> String {
        let m = seconds / 60, s = seconds % 60
        let mt = m == 1 ? "1 Minute" : "\(m) Minuten", st = s == 1 ? "1 Sekunde" : "\(s) Sekunden"
        if m == 0 { return st }
        return s == 0 ? mt : "\(mt) \(st)"
    }
    /// Musik beim Weggehen pausieren und beim Zurückkommen fortsetzen (aus: Musik läuft einfach weiter).
    static var presencePauseMusic: Bool {
        get { (d.object(forKey: "presencePauseMusic") as? Bool) ?? false }
        set { d.set(newValue, forKey: "presencePauseMusic") }
    }
    /// „Willkommen zurück“ auch sagen (sonst nur im Chat).
    static var presenceSpeak: Bool {
        get { (d.object(forKey: "presenceSpeak") as? Bool) ?? true }
        set { d.set(newValue, forKey: "presenceSpeak") }
    }
    /// Vor dem Wegmelden kurz per Kamera schauen, ob doch jemand davor sitzt (liest, schaut Video).
    static var presenceCamera: Bool {
        get { d.bool(forKey: "presenceCamera") }
        set { d.set(newValue, forKey: "presenceCamera") }
    }
    /// Nach dem Wegmelden noch einmal per Kamera nachsehen – sitzt man doch noch da, zählt die Abwesenheit nicht.
    static var presenceRecheck: Bool {
        get { (d.object(forKey: "presenceRecheck") as? Bool) ?? true }
        set { d.set(newValue, forKey: "presenceRecheck") }
    }
    /// So viele Sekunden nach dem Wegmelden wird nachgesehen (5…300).
    static var presenceRecheckSeconds: Int {
        get { d.object(forKey: "presenceRecheckSeconds") != nil ? min(300, max(5, d.integer(forKey: "presenceRecheckSeconds"))) : 10 }
        set { d.set(min(300, max(5, newValue)), forKey: "presenceRecheckSeconds") }
    }
    /// Beim Zurückkommen prüfen, ob es eine vertraute Person ist.
    static var presenceVerify: Bool {
        get { d.bool(forKey: "presenceVerify") }
        set { d.set(newValue, forKey: "presenceVerify") }
    }
    /// Bei unbekannter Person den Bildschirm sperren.
    static var presenceLockStranger: Bool {
        get { d.bool(forKey: "presenceLockStranger") }
        set { d.set(newValue, forKey: "presenceLockStranger") }
    }
}

/// Lässt genau einen von mehreren Wegen gewinnen (Ergebnis oder Zeitablauf).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

/// Merkt, wenn du den Mac verlässt und wiederkommst.
///
/// Weg: so lange keine Eingabe (optional: und die Kamera sieht kein Gesicht) oder Bildschirm gesperrt.
/// Dann: Musik pausieren und sich merken, wo du warst. Zurück: optional prüfen, ob es eine vertraute Person ist,
/// dann kurz sagen, wo du warst und was in der Zeit kam, Musik fortsetzen. Unbekannte Personen bekommen nichts
/// vorgelesen; optional wird gesperrt. Alles lokal, ohne KI-Aufrufe.
@MainActor
@Observable
final class PresenceWatch {
    static let shared = PresenceWatch()

    enum State: Equatable { case present, away(since: Date), checking }

    private(set) var state: State = .present
    /// Unbekannte Personen am Mac (Zeitpunkte), werden der vertrauten Person beim nächsten Mal genannt.
    private(set) var strangerVisits: [Date] = []
    /// Letzte Meldung (für die Einstellungen).
    private(set) var lastEvent = ""

    /// Text für Chat (und ggf. Sprache).
    @ObservationIgnored var onWelcome: ((String, _ speak: Bool) -> Void)?
    /// Zurück bei einer vertrauten Person (oder ohne Prüfung) – z. B. für Situations-Erinnerungen „wenn ich wieder da bin“.
    @ObservationIgnored var onTrustedReturn: (() -> Void)?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var leftAt: (app: String, title: String)?
    @ObservationIgnored private var pausedMusic = false
    @ObservationIgnored private var lastCameraLook = Date.distantPast
    @ObservationIgnored private var faceSeenAt = Date.distantPast
    @ObservationIgnored private var lockedByScreen = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Nach einer erfolglosen Prüfung (Fremder, kein Gesicht) erst nach dieser Zeit erneut die Kamera nutzen.
    @ObservationIgnored private var nextCheck = Date.distantPast
    @ObservationIgnored private var lookingWhileAway = false
    @ObservationIgnored private var unsureCount = 0
    /// Weg gemeldet, aber noch nicht per Kamera bestätigt – kommt man in der Zeit zurück, zählt es nicht.
    @ObservationIgnored private var provisional = false
    @ObservationIgnored private var rechecking = false
    /// Nach „doch da“ vor dem nächsten Wegmelden per Kamera schauen (bis wieder eine Eingabe kommt).
    @ObservationIgnored private var watchWithCamera = false

    private init() {}

    func start() {
        guard Prefs.presenceOn, timer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Bildschirm sperren/entsperren = sofort weg/zurück (Entsperren ist schon eine Anmeldung → keine Gesichtsprüfung)
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked() }
        })
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.comeBack(authenticated: true) }
        })
        SpotifyService.log("Anwesenheit: an (weg nach \(Prefs.durationText(Prefs.presenceAwaySeconds)))")
    }

    private func screenLocked() {
        lockedByScreen = true
        // War man schon vorläufig weg, ist es jetzt sicher
        if provisional, case .away = state { provisional = false; pauseMusic() }
        leave(reason: "Bildschirm gesperrt")
    }

    func stop() {
        provisional = false; watchWithCamera = false
        timer?.invalidate(); timer = nil
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
        state = .present
    }

    func restart() { stop(); start() }

    // MARK: Ablauf

    private static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        let idle = Self.idleSeconds
        switch state {
        case .present:
            rememberPlace()
            if idle < 5 { watchWithCamera = false }
            let limit = TimeInterval(Prefs.presenceAwaySeconds)
            let look = min(60, limit) // Kamera-Blick höchstens einmal pro Minute, bei kurzer Einstellung öfter
            guard idle >= limit else { return }
            // Mit Kamera: sitzt doch jemand davor (liest, schaut ein Video)? Dann nicht weg.
            if Prefs.presenceCamera || watchWithCamera {
                if Date().timeIntervalSince(faceSeenAt) < look { return }
                if Date().timeIntervalSince(lastCameraLook) > look {
                    lastCameraLook = Date()
                    Task {
                        let faces = await FaceCamera.faces(count: 1, timeout: 2)
                        if faces == 0 { self.leave(reason: "\(Prefs.durationText(Prefs.presenceAwaySeconds)) keine Eingabe, niemand vor der Kamera") }
                        else { self.faceSeenAt = Date() }
                    }
                }
                return
            }
            leave(reason: "\(Prefs.durationText(Prefs.presenceAwaySeconds)) keine Eingabe")
        case .away:
            if rechecking { break } // Kamera ist gerade beim Nachsehen
            if idle < 5, !lockedByScreen, Date() > nextCheck { Task { await comeBack(authenticated: false, byInput: true) } }
            // Auch ohne Eingabe einmal pro Minute schauen: Setzt sich jemand nur hin (liest), zählt das als zurück.
            // Ein Vorbeigehender zählt nicht – das Gesicht muss in zwei Bildern im Abstand von ~1 s zu sehen sein.
            else if Prefs.presenceCamera, !lockedByScreen, !lookingWhileAway, Date() > nextCheck,
                    Date().timeIntervalSince(lastCameraLook) >= 60 {
                lastCameraLook = Date()
                lookingWhileAway = true
                Task {
                    let faces = await FaceCamera.faces(count: 2, timeout: 3)
                    self.lookingWhileAway = false
                    guard faces >= 2 else { return }
                    SpotifyService.log("Anwesenheit: Gesicht vor der Kamera, ohne Eingabe")
                    await self.comeBack(authenticated: false)
                }
            }
        case .checking:
            break
        }
    }

    /// Vorderste App und Fenstertitel festhalten, solange man da ist (beim Weggehen ist es der letzte Stand).
    private func rememberPlace() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        leftAt = (front.localizedName ?? "", Self.windowTitle(front.processIdentifier) ?? "")
    }

    private func leave(reason: String) {
        guard state == .present else { return }
        let since = Date()
        state = .away(since: since)
        watchWithCamera = false
        // Gesperrt hat man selbst – da gibt es nichts nachzusehen
        provisional = Prefs.presenceRecheck && !lockedByScreen
        lastEvent = "Weg seit \(Self.time(since)) – \(reason)" + (provisional ? " (Kamera sieht in \(Prefs.durationText(Prefs.presenceRecheckSeconds)) nochmal nach)" : "")
        SpotifyService.log("Anwesenheit: weg (\(reason))\(provisional ? " – vorläufig" : "")")
        if provisional { Task { await recheck(since: since) } } else { pauseMusic() }
    }

    private func pauseMusic() {
        guard Prefs.presencePauseMusic else { return }
        Task {
            if await SpotifyService.isAnythingPlaying() == true {
                _ = await SpotifyService.control("pause")
                self.pausedMusic = true
            }
        }
    }

    /// Einige Sekunden nach dem Wegmelden nochmal hinsehen. Sitzt man doch da, zählt die Abwesenheit nicht
    /// (kein Willkommen, Musik läuft durchgehend weiter); sonst ist man jetzt wirklich weg.
    private func recheck(since: Date) async {
        try? await Task.sleep(for: .seconds(Prefs.presenceRecheckSeconds))
        guard state == .away(since: since), provisional else { return }
        if lockedByScreen { provisional = false; pauseMusic(); return }
        rechecking = true
        lastCameraLook = Date()
        let there: Bool
        if Prefs.presenceVerify, FaceGate.shared.isTrained {
            // Mit angelernten Personen: nur eine vertraute Person hebt die Abwesenheit auf
            if case .trusted = await FaceGate.shared.check() { there = true } else { there = false }
        } else {
            there = await FaceCamera.faces(count: 2, timeout: 3) >= 2
        }
        rechecking = false
        guard state == .away(since: since), provisional else { return }
        provisional = false
        if there {
            state = .present
            watchWithCamera = true
            faceSeenAt = Date()
            lastEvent = "Doch da (Kamera, \(Self.time(Date()))) – Abwesenheit nicht gezählt"
            SpotifyService.log("Anwesenheit: doch da – nicht gezählt")
        } else {
            lastEvent = "Weg seit \(Self.time(since)) – von der Kamera bestätigt"
            SpotifyService.log("Anwesenheit: weg bestätigt")
            pauseMusic()
        }
    }

    /// `byInput`: ausgelöst durch Tastatur/Maus – dann muss auch jemand Erkanntes davor sitzen.
    private func comeBack(authenticated: Bool, byInput: Bool = false) async {
        guard case .away(let since) = state else { lockedByScreen = false; return }
        lockedByScreen = false
        state = .checking
        var name: String?
        if Prefs.presenceVerify, !authenticated, FaceGate.shared.isTrained {
            let verdict = await FaceGate.shared.check()
            if verdict != .unsure { unsureCount = 0 }
            switch verdict {
            case .trusted(let n): name = n
            case .unsure:
                // Weder sicher erkannt noch sicher fremd (Licht, Winkel) → nichts verraten, gleich nochmal.
                // Nach drei Versuchen zurück, aber ohne Zusammenfassung (keine privaten Infos).
                unsureCount += 1
                if unsureCount < 3 {
                    nextCheck = Date().addingTimeInterval(15)
                    lastEvent = "Nicht sicher erkannt – prüfe gleich nochmal"
                    state = .away(since: since)
                    return
                }
                unsureCount = 0
                if byInput, Prefs.presenceLockStranger {
                    lockAway(since: since, "Eingabe, aber dreimal nicht sicher erkannt")
                    return
                }
                state = .present
                lastEvent = "Zurück um \(Self.time(Date())) – nicht sicher erkannt, ohne Zusammenfassung"
                SpotifyService.log("Anwesenheit: nicht sicher erkannt – ohne Zusammenfassung")
                return
            case .stranger:
                // dieselbe Sitzung nicht mehrfach zählen
                if (strangerVisits.last.map { Date().timeIntervalSince($0) > 300 } ?? true) { strangerVisits.append(Date()) }
                nextCheck = Date().addingTimeInterval(60)
                lastEvent = "Unbekannte Person am Mac um \(Self.time(Date()))"
                SpotifyService.log("Anwesenheit: unbekannte Person – keine Zusammenfassung")
                if Prefs.presenceLockStranger { Self.lockScreen() }
                state = .away(since: since) // für OSKAR ist der Nutzer weiter weg
                return
            case .noFace:
                // Jemand tippt oder bewegt die Maus, aber kein Gesicht vor der Kamera → nicht erkannt → sperren
                if byInput, Prefs.presenceLockStranger {
                    lockAway(since: since, "Eingabe ohne erkennbares Gesicht")
                    return
                }
                // Niemand im Bild (z. B. nur die Maus bewegt) → noch nichts verraten, beim nächsten Tick erneut
                nextCheck = Date().addingTimeInterval(20)
                state = .away(since: since)
                return
            }
        }
        state = .present
        if provisional {
            // Zurück, bevor die Kamera nachsehen konnte → zählt nicht als Abwesenheit
            provisional = false
            lastEvent = "Zurück nach \(Prefs.durationText(Int(Date().timeIntervalSince(since)))) – nicht gezählt"
            SpotifyService.log("Anwesenheit: gleich wieder da – nicht gezählt")
            if pausedMusic { pausedMusic = false; _ = await SpotifyService.control("resume") }
            return
        }
        lastEvent = "Zurück um \(Self.time(Date()))\(name.map { " – \($0) erkannt" } ?? "")"
        SpotifyService.log("Anwesenheit: zurück nach \(Int(Date().timeIntervalSince(since) / 60)) min")
        if pausedMusic {
            pausedMusic = false
            _ = await SpotifyService.control("resume")
        }
        onTrustedReturn?()
        let text = await welcome(since: since, name: name)
        SpotifyService.log("Anwesenheit: \(text)")
        onWelcome?(text, Prefs.presenceSpeak)
    }

    /// Niemand Vertrautes erkannt, aber der Mac wird benutzt → sperren, für OSKAR bleibt man weg.
    private func lockAway(since: Date, _ reason: String) {
        if (strangerVisits.last.map { Date().timeIntervalSince($0) > 300 } ?? true) { strangerVisits.append(Date()) }
        nextCheck = Date().addingTimeInterval(60)
        lastEvent = "\(reason) um \(Self.time(Date())) – gesperrt"
        SpotifyService.log("Anwesenheit: \(reason) – sperre")
        Self.lockScreen()
        state = .away(since: since)
    }

    #if DEBUG
    /// Test: weg und (entsperrt) zurück, ohne Minuten zu warten.
    func debugCycle(awayFor seconds: Double) async {
        rememberPlace()
        leave(reason: "Test")
        if case .away(let since) = state { state = .away(since: since.addingTimeInterval(-seconds)) }
        try? await Task.sleep(for: .seconds(2))
        await comeBack(authenticated: true)
    }
    #endif

    // MARK: Willkommen

    private func welcome(since: Date, name: String?) async -> String {
        let seconds = Int(Date().timeIntervalSince(since))
        let minutes = seconds / 60
        let owner = Prefs.userName.trimmingCharacters(in: .whitespaces)
        // Name nur, wenn es nicht ohnehin der Nutzer selbst ist
        let who = name.flatMap { $0.caseInsensitiveCompare(owner) == .orderedSame ? nil : $0 } ?? (owner.isEmpty ? nil : owner)
        var parts = ["Willkommen zurück\(who.map { ", \($0)" } ?? "")."]
        parts.append(minutes < 1 ? "Du warst \(seconds) Sekunden weg."
                     : minutes < 60 ? "Du warst \(minutes == 1 ? "eine Minute" : "\(minutes) Minuten") weg."
                     : "Du warst gut \(minutes / 60 == 1 ? "eine Stunde" : "\(minutes / 60) Stunden") weg.")
        if let l = leftAt, !l.app.isEmpty {
            let title = l.title.trimmingCharacters(in: .whitespaces)
            parts.append(title.isEmpty || title == l.app ? "Zuletzt warst du in \(l.app)." : "Zuletzt warst du in \(l.app) bei „\(title.prefix(60))“.")
        }
        if let mail = await Self.newMail(since: since) { parts.append(mail) }
        if let next = await Self.nextEvent() { parts.append(next) }
        let others = strangerVisits.filter { $0 > since }
        if !others.isEmpty {
            parts.append("Übrigens: Um \(others.map(Self.time).joined(separator: " und ")) saß jemand Unbekanntes am Mac.")
        }
        strangerVisits = []
        return parts.joined(separator: " ")
    }

    /// Neue Mails seit `since` – nur wenn Mail schon läuft (startet die App nicht).
    private static func newMail(since: Date) async -> String? {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first != nil else { return nil }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "presenceSkipMail") { return nil }
        #endif
        let secs = Int(Date().timeIntervalSince(since))
        let script = """
        tell application "Mail"
            set d to (current date) - \(secs)
            set ms to (messages of inbox whose date received > d)
            set out to (count of ms) as text
            repeat with m in items 1 thru (minimum of {2, count of ms}) of ms
                set out to out & linefeed & (extract name from sender of m)
            end repeat
            return out
        end tell
        """
        // Höchstens 5 s – hängt Mail, kommt das Willkommen trotzdem (das Skript läuft dann einfach ins Leere)
        let result: String? = await withCheckedContinuation { cont in
            let once = Once()
            DispatchQueue.global(qos: .userInitiated).async {
                var err: NSDictionary?
                let r = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue
                if once.claim() { cont.resume(returning: r) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if once.claim() { cont.resume(returning: nil) } }
        }
        guard let lines = result?.split(separator: "\n").map(String.init), let n = Int(lines.first ?? ""), n > 0 else { return nil }
        let from = lines.dropFirst().filter { !$0.isEmpty }
        let who = from.isEmpty ? "" : " – \(n == 1 ? "von" : "unter anderem von") \(from.joined(separator: " und "))"
        return n == 1 ? "In der Zeit kam eine Mail\(who)." : "In der Zeit kamen \(n) Mails\(who)."
    }

    /// Nächster Termin in den kommenden zwei Stunden.
    private static func nextEvent() async -> String? {
        let now = Date()
        guard let e = try? await CalendarService.shared.events(from: now, to: now.addingTimeInterval(2 * 3600))
            .filter({ !$0.allDay && $0.start > now }).min(by: { $0.start < $1.start }) else { return nil }
        let m = Int(e.start.timeIntervalSince(now) / 60)
        return m <= 1 ? "Gleich beginnt „\(e.title)“." : "In \(m) Minuten: „\(e.title)“."
    }

    // MARK: Hilfen

    private static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    private static func windowTitle(_ pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let window = w, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    /// Sperrt den Bildschirm sofort (wie Ctrl-Cmd-Q).
    static func lockScreen() {
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            _ = unsafeBitCast(sym, to: Fn.self)()
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}
#endif
