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
    static let title: LocalizedStringResource = "Morning Briefing starten"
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
                    phrases: ["Starte das Morning Briefing mit \(.applicationName)", "Guten Morgen \(.applicationName)"],
                    shortTitle: "Morning Briefing", systemImageName: "sun.horizon.fill")
    }
}

#if os(iOS) && canImport(AlarmKit)
/// Wird ausgeführt, wenn ein Wecker beendet wird – startet das Briefing nur, wenn es für den Wecker eingeschaltet ist.
/// Öffnet die App bewusst NICHT – sonst müsste das Gerät erst entsperrt werden. Briefing und Song laufen
/// im Hintergrund direkt auf dem Sperrbildschirm.
/// (Name bleibt aus Kompatibilität mit bereits gestellten Weckern „SafeWakeAlarmIntent“.)
@available(iOS 26.0, *)
struct SafeWakeAlarmIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Morning Briefing"
    static let openAppWhenRun = false

    @Parameter(title: "Alarm-ID") var alarmID: String

    init() {}
    init(alarmID: String) { self.alarmID = alarmID }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Zeit für das Erstellen des Briefings sichern; danach hält die Sprachausgabe die App wach.
        let bg = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        // SafeWake – nur wenn für diesen Wecker eingeschaltet. Frist ab dem ersten Klingeln.
        let alarm = UUID(uuidString: alarmID).flatMap { AlarmStore.shared.alarm(id: $0) }
        if let alarm {
            if alarm.safeWake { WakeCheck.shared.begin(alarmTime: alarm.lastFire()) }
            // Einmaliger Wecker ist erledigt
            if alarm.isOnce { var a = alarm; a.enabled = false; await AlarmStore.shared.upsert(a) }
        }
        // Ohne Briefing (z. B. Timer): nur ausschalten, keine Ansage, keine Musik
        guard alarm?.briefing ?? true else {
            UIApplication.shared.endBackgroundTask(bg)
            return .result()
        }
        Task { @MainActor in
            do { try await SafeWakeRunner.run() } catch { SpotifyService.log("Morning Briefing im Hintergrund: \(error.localizedDescription)") }
            UIApplication.shared.endBackgroundTask(bg)
        }
        return .result()
    }
}

@available(iOS 26.0, *)
struct SafeWakeMetadata: AlarmMetadata {}

/// Stellt einzelne Wecker als echte System-Wecker über AlarmKit (iOS 26+): klingeln auch im Stumm-/Fokusmodus
/// und starten beim Beenden OSKARs Briefing.
@available(iOS 26.0, *)
@MainActor
enum MorningAlarmScheduler {
    static func authorize() async throws {
        let manager = AlarmManager.shared
        if manager.authorizationState != .authorized {
            guard try await manager.requestAuthorization() == .authorized else {
                throw NSError(domain: "OSKAR", code: 20, userInfo: [NSLocalizedDescriptionKey: "Wecker-Berechtigung nicht erteilt – in den iOS-Einstellungen unter OSKAR erlauben."])
            }
        }
    }

    static func schedule(_ a: WakeAlarm) async throws {
        try await authorize()
        let schedule: Alarm.Schedule
        if a.isOnce {
            guard let when = a.nextFire() else {
                throw NSError(domain: "OSKAR", code: 21, userInfo: [NSLocalizedDescriptionKey: "Dieser Zeitpunkt liegt in der Vergangenheit."])
            }
            schedule = .fixed(when)
        } else {
            let all: [Locale.Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]
            schedule = .relative(.init(time: .init(hour: a.hour, minute: a.minute),
                                       repeats: .weekly(a.days.sorted().map { all[$0 - 1] })))
        }
        let stop = a.briefing ? AlarmButton(text: "Briefing", textColor: .white, systemImageName: "sun.horizon.fill")
            : AlarmButton(text: "Stopp", textColor: .white, systemImageName: "stop.fill")
        let snooze = AlarmButton(text: "Schlummern", textColor: .white, systemImageName: "zzz")
        let title = !a.label.isEmpty ? a.label : a.briefing ? "Guten Morgen – OSKAR" : "Wecker – OSKAR"
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title),
                                            stopButton: stop, secondaryButton: snooze, secondaryButtonBehavior: .countdown)
        let attributes = AlarmAttributes<SafeWakeMetadata>(presentation: AlarmPresentation(alert: alert),
                                                           tintColor: Color(red: 0.3, green: 0.6, blue: 1))
        let config = AlarmManager.AlarmConfiguration<SafeWakeMetadata>(
            countdownDuration: .init(preAlert: nil, postAlert: 9 * 60),
            schedule: schedule,
            attributes: attributes,
            stopIntent: SafeWakeAlarmIntent(alarmID: a.id.uuidString),
            sound: sound(Prefs.ringSound(1)))
        _ = try await AlarmManager.shared.schedule(id: a.id, configuration: config)
    }

    static func cancel(_ id: UUID) { try? AlarmManager.shared.cancel(id: id) }

    static func sound(_ s: AlarmSound) -> AlertConfiguration.AlertSound {
        s.file.map { .named($0) } ?? .default
    }

    /// Nach Änderung des Wecktons alle aktiven Wecker neu stellen.
    static func rescheduleAll() async {
        for a in AlarmStore.shared.alarms where a.enabled { cancel(a.id); try? await schedule(a) }
    }
}
#endif
