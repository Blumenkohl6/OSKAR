import Foundation
import AppIntents
import SwiftUI
#if os(iOS) && canImport(AlarmKit)
import UIKit
import AlarmKit
import ActivityKit
#endif

extension Notification.Name {
    static let startSafeWake = Notification.Name("OSKAR.startSafeWake")
}

/// Signalisiert der App, dass das Briefing starten soll (vom Wecker, Kurzbefehl oder Button).
enum SafeWakeTrigger {
    private static let key = "pendingSafeWake"
    static func fire() {
        UserDefaults.standard.set(Date(), forKey: key)
        NotificationCenter.default.post(name: .startSafeWake, object: nil)
    }
    /// Liefert true, wenn in den letzten 10 Minuten ein Weckauslöser kam (z. B. App wurde dafür gestartet).
    static func consumePending() -> Bool {
        guard let d = UserDefaults.standard.object(forKey: key) as? Date else { return false }
        UserDefaults.standard.removeObject(forKey: key)
        return d.timeIntervalSinceNow > -600
    }
}

/// Kurzbefehl „SafeWake starten“ – nutzbar in Kurzbefehle-Automationen (alle Plattformen).
struct StartSafeWakeIntent: AppIntent {
    static let title: LocalizedStringResource = "SafeWake starten"
    static let description = IntentDescription("Startet OSKARs Morgenbriefing mit Musik.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        SafeWakeTrigger.fire()
        return .result()
    }
}

struct OskarShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartSafeWakeIntent(),
                    phrases: ["Starte SafeWake mit \(.applicationName)", "Guten Morgen \(.applicationName)"],
                    shortTitle: "SafeWake", systemImageName: "sun.horizon.fill")
    }
}

#if os(iOS) && canImport(AlarmKit)
/// Wird ausgeführt, wenn der Wecker mit „Briefing“ beendet wird.
/// Öffnet die App bewusst NICHT – sonst müsste das Gerät erst entsperrt werden. Briefing und Song laufen
/// im Hintergrund direkt auf dem Sperrbildschirm.
@available(iOS 26.0, *)
struct SafeWakeAlarmIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "SafeWake-Briefing"
    static let openAppWhenRun = false

    @Parameter(title: "Alarm-ID") var alarmID: String

    init() {}
    init(alarmID: String) { self.alarmID = alarmID }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Zeit für das Erstellen des Briefings sichern; danach hält die Sprachausgabe die App wach.
        let bg = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        Task { @MainActor in
            do { try await SafeWakeRunner.run() } catch { SpotifyService.log("SafeWake im Hintergrund: \(error.localizedDescription)") }
            UIApplication.shared.endBackgroundTask(bg)
        }
        return .result()
    }
}

@available(iOS 26.0, *)
struct SafeWakeMetadata: AlarmMetadata {}

/// Echter System-Wecker über AlarmKit (iOS 26+): klingelt auch im Stumm-/Fokusmodus
/// und startet beim Beenden OSKARs Briefing.
@available(iOS 26.0, *)
@MainActor
enum SafeWakeScheduler {
    private static let idKey = "safeWakeAlarmID"

    static func schedule(hour: Int, minute: Int, weekdays: Set<Locale.Weekday>) async throws {
        let manager = AlarmManager.shared
        if manager.authorizationState != .authorized {
            guard try await manager.requestAuthorization() == .authorized else {
                throw NSError(domain: "OSKAR", code: 20, userInfo: [NSLocalizedDescriptionKey: "Wecker-Berechtigung nicht erteilt."])
            }
        }
        cancel()

        let id = UUID()
        let stop = AlarmButton(text: "Briefing", textColor: .white, systemImageName: "sun.horizon.fill")
        let snooze = AlarmButton(text: "Schlummern", textColor: .white, systemImageName: "zzz")
        let alert = AlarmPresentation.Alert(title: "Guten Morgen – OSKAR SafeWake",
                                            stopButton: stop, secondaryButton: snooze, secondaryButtonBehavior: .countdown)
        let attributes = AlarmAttributes<SafeWakeMetadata>(presentation: AlarmPresentation(alert: alert),
                                                           tintColor: Color(red: 0.3, green: 0.6, blue: 1))
        let recurrence: Alarm.Schedule.Relative.Recurrence = weekdays.isEmpty ? .never : .weekly(Array(weekdays))
        let schedule = Alarm.Schedule.relative(.init(time: .init(hour: hour, minute: minute), repeats: recurrence))
        let config = AlarmManager.AlarmConfiguration<SafeWakeMetadata>(
            countdownDuration: .init(preAlert: nil, postAlert: 9 * 60),
            schedule: schedule,
            attributes: attributes,
            stopIntent: SafeWakeAlarmIntent(alarmID: id.uuidString))
        _ = try await manager.schedule(id: id, configuration: config)
        UserDefaults.standard.set(id.uuidString, forKey: idKey)
    }

    static func cancel() {
        if let s = UserDefaults.standard.string(forKey: idKey), let id = UUID(uuidString: s) {
            try? AlarmManager.shared.cancel(id: id)
        }
        UserDefaults.standard.removeObject(forKey: idKey)
    }

    static var isScheduled: Bool { UserDefaults.standard.string(forKey: idKey) != nil }
}
#endif
