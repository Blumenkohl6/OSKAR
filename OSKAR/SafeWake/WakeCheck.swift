import Foundation

/// Einstellungen für SafeWake – die Aufstehkontrolle nach dem Morning-Briefing-Wecker.
extension Prefs {
    /// Minuten nach dem ersten Klingeln, bis feststehen muss, dass du aufgestanden bist.
    static var safeWakeMinutes: Int {
        get { max(1, UserDefaults.standard.object(forKey: "safeWakeMinutes") as? Int ?? 1) }
        set { UserDefaults.standard.set(newValue, forKey: "safeWakeMinutes") }
    }
    static func safeWakeUses(_ s: WakeSignal) -> Bool {
        UserDefaults.standard.object(forKey: "safeWake.\(s.rawValue)") as? Bool ?? true
    }
    static func setSafeWake(_ s: WakeSignal, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "safeWake.\(s.rawValue)")
    }
}

/// Signale, aus denen SafeWake schließt, ob du wirklich aufgestanden bist.
/// Gewichte: Erst zusammen ergeben sie ≥ 1 – so zählt z. B. „im Bett entsperrt und am Handy“ (0,5 + 0,4) nicht.
enum WakeSignal: String, CaseIterable, Identifiable {
    case steps, unlock, charger, posture
    var id: String { rawValue }

    var title: String {
        switch self {
        case .steps: "Schritte und Gehen"
        case .unlock: "Gerät entsperrt"
        case .charger: "Ladekabel abgezogen"
        case .posture: "Handy aufgerichtet"
        }
    }
    var detail: String {
        switch self {
        case .steps: "Bewegungssensor: Schritte oder Gehen nach dem Wecker. Allein schon ein sicheres Zeichen."
        case .unlock: "Das iPhone wurde nach dem Wecker entsperrt."
        case .charger: "Das iPhone lag am Ladekabel und wurde abgesteckt."
        case .posture: "Das Handy wurde aus dem flachen Liegen aufrecht genommen und so gehalten."
        }
    }
    var symbol: String {
        switch self {
        case .steps: "figure.walk"
        case .unlock: "lock.open"
        case .charger: "powerplug"
        case .posture: "iphone.gen3"
        }
    }
    var weight: Double {
        switch self {
        case .steps: 1.0
        case .unlock: 0.5
        case .charger: 0.5
        case .posture: 0.4
        }
    }
}

/// Protokoll der letzten SafeWake-Abläufe (in den Einstellungen einsehbar) – zum Nachvollziehen am Morgen danach.
@MainActor
enum SafeWakeLog {
    private static let key = "safeWakeLog"
    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ s: String) {
        SpotifyService.log("SafeWake: \(s)")
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM. HH:mm:ss"
        var l = lines
        l.append("\(f.string(from: Date()))  \(s)")
        UserDefaults.standard.set(Array(l.suffix(80)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

#if os(iOS) && canImport(AlarmKit)
import UIKit
import CoreMotion
import AVFoundation
import AlarmKit
import AppIntents
import UserNotifications
import SwiftUI

/// SafeWake: Nach dem Wecker beobachtet OSKAR einige Signale. Steht bis zur Frist fest, dass du auf bist,
/// wird der Nachwecker abgesagt. Sonst klingelt er – zuverlässig über AlarmKit, selbst wenn iOS OSKAR beendet.
@available(iOS 26.0, *)
@MainActor
final class WakeCheck {
    static let shared = WakeCheck()

    private(set) var active = false
    private var round = 0
    private var start = Date()       // Wecker beendet
    private var deadline = Date()
    private var fallbackID: UUID?
    private var poll: Task<Void, Never>?

    private let motion = CMMotionManager()
    private let pedometer = CMPedometer()
    private let activity = CMMotionActivityManager()
    private var startedLocked = false
    private var startedCharging = false
    private var uprightSince: Date?
    private var wasFlat = false
    private var seen: Set<WakeSignal> = []

    private var keepAliveEngine: AVAudioEngine?
    private var keepAlivePlayer: AVAudioPlayerNode?

    /// Vibration und Griff zum Wecker erzeugen selbst Bewegung – die ersten Sekunden ignorieren.
    private let settle: TimeInterval = 8
    private let maxRounds = 5
    private static let fallbackKey = "safeWakeFallbackID"

    private var enabledSignals: [WakeSignal] { WakeSignal.allCases.filter(Prefs.safeWakeUses) }

    /// Startet die Kontrolle. `alarmTime` = wann der Wecker zuerst geklingelt hat (für die Frist).
    func begin(round: Int = 0, alarmTime: Date? = nil, dryRun: Bool = false) {
        guard !enabledSignals.isEmpty else { return }
        finish(confirmed: false, cancelFallback: true)
        self.round = round
        active = true
        start = Date()
        let minutes = TimeInterval(Prefs.safeWakeMinutes * 60)
        let base = min(alarmTime ?? start, start)
        deadline = max(base.addingTimeInterval(minutes), start.addingTimeInterval(30))
        seen = []
        uprightSince = nil
        wasFlat = false
        startedLocked = !UIApplication.shared.isProtectedDataAvailable
        UIDevice.current.isBatteryMonitoringEnabled = true
        startedCharging = [.charging, .full].contains(UIDevice.current.batteryState)
        log("Start Runde \(round + 1), Frist \(Int(deadline.timeIntervalSince(start))) s, gesperrt: \(startedLocked), lädt: \(startedCharging), Signale: \(enabledSignals.map(\.rawValue))")

        if !dryRun { Task { await scheduleFallback() } }
        if Prefs.safeWakeUses(.posture) { startPosture() }
        poll = Task { [weak self] in
            while let self, !Task.isCancelled, self.active {
                await self.evaluate()
                if !self.active { return }
                if Date() >= self.deadline {
                    self.log("Frist abgelaufen – Nachwecker klingelt")
                    self.finish(confirmed: false, cancelFallback: false)
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Nach dem Briefing: OSKAR im Hintergrund wach halten, bis die Frist vorbei ist (stille Wiedergabe,
    /// mischt sich mit Spotify). Wird OSKAR trotzdem beendet, klingelt der Nachwecker sicherheitshalber.
    func keepAliveUntilDeadline() {
        guard active, keepAliveEngine == nil else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: fmt)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 22050) else { return }
        buf.frameLength = 22050 // eine Sekunde Stille, endlos wiederholt
        do { try engine.start() } catch { log("Wachhalten fehlgeschlagen: \(error.localizedDescription)"); return }
        player.scheduleBuffer(buf, at: nil, options: .loops)
        player.play()
        keepAliveEngine = engine
        keepAlivePlayer = player
    }

    // MARK: Auswerten

    private func evaluate() async {
        let now = Date()
        let from = start.addingTimeInterval(settle)
        if Prefs.safeWakeUses(.unlock), startedLocked, UIApplication.shared.isProtectedDataAvailable { note(.unlock) }
        if Prefs.safeWakeUses(.charger), startedCharging, UIDevice.current.batteryState == .unplugged { note(.charger) }
        if Prefs.safeWakeUses(.posture), let since = uprightSince, now.timeIntervalSince(since) >= 4 { note(.posture) }
        if Prefs.safeWakeUses(.steps), now > from {
            if let steps = await stepsSince(from), steps >= 12 { log("\(steps) Schritte"); note(.steps) }
            else if let walk = await walkedSince(from) { log("Gehen erkannt ab \(Int(walk.timeIntervalSince(start))) s"); note(.steps) }
        }
        let score = seen.reduce(0) { $0 + $1.weight }
        #if DEBUG
        let t = Int(now.timeIntervalSince(start))
        if t % 10 < 2 { log("\(t) s: Punkte \(score), App \(UIApplication.shared.applicationState == .active ? "vorne" : "im Hintergrund")") }
        #endif
        if score >= 1 {
            log("Aufgestanden erkannt: \(seen.map(\.rawValue).sorted()) (Punkte \(score))")
            finish(confirmed: true, cancelFallback: true)
        }
    }

    private func note(_ s: WakeSignal) {
        if seen.insert(s).inserted { log("Signal: \(s.title)") }
    }

    private func stepsSince(_ from: Date) async -> Int? {
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        return await withCheckedContinuation { cont in
            pedometer.queryPedometerData(from: from, to: Date()) { data, _ in
                cont.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    /// Beginn einer Geh-/Laufphase nach `from` (die laufende Aktivität vom Zeitraumbeginn zählt nicht).
    private func walkedSince(_ from: Date) async -> Date? {
        guard CMMotionActivityManager.isActivityAvailable() else { return nil }
        return await withCheckedContinuation { cont in
            activity.queryActivityStarting(from: from, to: Date(), to: .main) { list, _ in
                let walk = (list ?? []).first {
                    ($0.walking || $0.running) && $0.confidence == .high && $0.startDate >= from
                }
                cont.resume(returning: walk?.startDate)
            }
        }
    }

    /// Flach liegend → aufrecht: Schwerkraft wandert von der z-Achse in die y-Achse.
    private func startPosture() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.25
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            let now = Date()
            guard now.timeIntervalSince(self.start) > self.settle else {
                if abs(g.z) > 0.85 { self.wasFlat = true }
                return
            }
            if abs(g.z) > 0.85 { self.wasFlat = true; self.uprightSince = nil; return }
            // Aufrecht: steil gehalten (Hochformat oder Querformat), nicht nur angekippt
            let upright = abs(g.z) < 0.55 && max(abs(g.y), abs(g.x)) > 0.75
            if upright, self.wasFlat {
                if self.uprightSince == nil { self.uprightSince = now }
            } else if !upright {
                self.uprightSince = nil
            }
        }
    }

    // MARK: Nachwecker

    private func scheduleFallback() async {
        guard round < maxRounds else { log("Höchstzahl Nachwecker erreicht"); return }
        let manager = AlarmManager.shared
        guard manager.authorizationState == .authorized else { return }
        let id = UUID()
        let stop = AlarmButton(text: "Ich bin wach", textColor: .white, systemImageName: "figure.walk")
        let alert = AlarmPresentation.Alert(title: "Noch im Bett? Zeit aufzustehen!", stopButton: stop)
        let attributes = AlarmAttributes<SafeWakeMetadata>(presentation: AlarmPresentation(alert: alert),
                                                           tintColor: Color(red: 0.3, green: 0.6, blue: 1))
        let config = AlarmManager.AlarmConfiguration<SafeWakeMetadata>(
            schedule: .fixed(deadline),
            attributes: attributes,
            stopIntent: SafeWakeRecheckIntent(round: round + 1),
            sound: MorningAlarmScheduler.sound(Prefs.ringSound(round + 2)))
        do {
            _ = try await manager.schedule(id: id, configuration: config)
            // Falls die Kontrolle inzwischen bestätigt wurde, sofort wieder absagen
            if !active { try? manager.cancel(id: id); return }
            fallbackID = id
            UserDefaults.standard.set(id.uuidString, forKey: Self.fallbackKey)
            log("Nachwecker gestellt")
        } catch {
            log("Nachwecker fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Manuell: Kontrolle beenden und Nachwecker absagen. `true`, wenn etwas lief.
    @discardableResult
    func stopAll() -> Bool {
        let wasRunning = active || UserDefaults.standard.string(forKey: Self.fallbackKey) != nil
        if let id = fallbackID { try? AlarmManager.shared.stop(id: id) }
        finish(confirmed: false, cancelFallback: true)
        if wasRunning { log("Nachwecker manuell gestoppt") }
        return wasRunning
    }

    private func cancelFallback() {
        let stored = UserDefaults.standard.string(forKey: Self.fallbackKey).flatMap(UUID.init)
        for id in [fallbackID, stored].compactMap({ $0 }) { try? AlarmManager.shared.cancel(id: id) }
        fallbackID = nil
        UserDefaults.standard.removeObject(forKey: Self.fallbackKey)
    }

    private func finish(confirmed: Bool, cancelFallback shouldCancel: Bool) {
        poll?.cancel(); poll = nil
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        if shouldCancel { cancelFallback() }
        if let e = keepAliveEngine {
            keepAlivePlayer?.stop(); e.stop()
            keepAliveEngine = nil; keepAlivePlayer = nil
            if !SpeechOutput.shared.isSpeaking { try? AVAudioSession.sharedInstance().setActive(false) }
        }
        if active && confirmed {
            SwarmSignal.shared.feel(.freude, hold: 6)
            notifyAwake()
        }
        active = false
    }

    /// Mitteilung: SafeWake erfüllt.
    private func notifyAwake() { Self.postAwake(round: round, walked: seen.contains(.steps)) }

    static func postAwake(round: Int, walked: Bool) {
        let c = UNMutableNotificationContent()
        c.title = "Guten Morgen – du bist wach"
        let why = walked ? "Ich habe gemerkt, dass du unterwegs bist." : "Ich habe gemerkt, dass du aufgestanden bist."
        c.body = round == 0 ? "\(why) Kein Nachwecker nötig." : "\(why) Weitere Nachwecker sind abgesagt."
        c.sound = nil
        c.interruptionLevel = .active
        UNUserNotificationCenter.current().delegate = ForegroundBanner.shared
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let state: String
            switch settings.authorizationStatus {
            case .authorized: state = "erlaubt"
            case .denied: state = "abgelehnt"
            case .notDetermined: state = "nie gefragt"
            case .provisional: state = "vorläufig"
            case .ephemeral: state = "kurzzeitig"
            @unknown default: state = "unbekannt"
            }
            let lock = settings.lockScreenSetting == .enabled ? "an" : "aus"
            Task { @MainActor in SafeWakeLog.add("Mitteilungen: \(state), Sperrbildschirm: \(lock)") }
        }
        center.add(UNNotificationRequest(identifier: "safewake-awake-\(Date().timeIntervalSince1970)", content: c, trigger: nil)) { error in
            Task { @MainActor in SafeWakeLog.add(error.map { "Mitteilung fehlgeschlagen: \($0.localizedDescription)" } ?? "Mitteilung gesendet") }
        }
    }

    /// Für die Mitteilung „SafeWake erfüllt“ einmal um Erlaubnis bitten.
    static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in SafeWakeLog.add("Mitteilungs-Erlaubnis: \(ok ? "erteilt" : "nicht erteilt")") }
        }
    }

    /// Beim Aktivieren in den Einstellungen einmal nach dem Bewegungssensor fragen.
    static func requestMotionPermission() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        CMMotionActivityManager().queryActivityStarting(from: Date().addingTimeInterval(-60), to: Date(), to: .main) { _, _ in }
    }

    private func log(_ s: String) { SafeWakeLog.add(s) }
}

/// Mitteilung auch zeigen, wenn OSKAR gerade vorne ist.
final class ForegroundBanner: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ForegroundBanner()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

/// „Ich bin wach“ am Nachwecker → erneut prüfen; bleibst du liegen, klingelt der nächste.
@available(iOS 26.0, *)
struct SafeWakeRecheckIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "SafeWake-Kontrolle"
    static let openAppWhenRun = false

    @Parameter(title: "Runde") var round: Int

    init() {}
    init(round: Int) { self.round = round }

    @MainActor
    func perform() async throws -> some IntentResult {
        WakeCheck.shared.begin(round: round)
        // Kurz wach bleiben; die stille Wiedergabe hält OSKAR danach bis zur Frist am Leben.
        WakeCheck.shared.keepAliveUntilDeadline()
        return .result()
    }
}
#endif
