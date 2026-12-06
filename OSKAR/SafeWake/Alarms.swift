import Foundation
import Observation
#if canImport(AVFoundation)
import AVFoundation
#endif

// MARK: - Wecktöne

/// Wecktöne. Die Dateien liegen in OSKAR/Resources/Sounds (selbst erzeugt mit Tools/make-sounds.py).
enum AlarmSound: String, CaseIterable, Identifiable, Codable {
    case standard, sanft, morgenlicht, puls, klassisch, dringend
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: "Systemton"
        case .sanft: "Sanfter Morgen"
        case .morgenlicht: "Morgenlicht"
        case .puls: "Puls"
        case .klassisch: "Klassisch"
        case .dringend: "Dringend"
        }
    }
    var file: String? { self == .standard ? nil : "\(rawValue).caf" }
}

extension Prefs {
    /// Ton für das n-te Klingeln (1 = Wecker, 2 = erster Nachwecker, 3+ = alle weiteren).
    static func ringSound(_ ring: Int) -> AlarmSound {
        let i = min(max(ring, 1), 3)
        let fallback: AlarmSound = i == 1 ? .sanft : i == 2 ? .klassisch : .dringend
        return UserDefaults.standard.string(forKey: "ringSound\(i)").flatMap(AlarmSound.init) ?? fallback
    }
}

#if canImport(AVFoundation)
/// Hörprobe in den Einstellungen.
@MainActor
enum SoundPreview {
    private static var player: AVAudioPlayer?
    static func play(_ s: AlarmSound) {
        player?.stop()
        guard let file = s.file, let url = Bundle.main.url(forResource: file, withExtension: nil) else {
            #if os(iOS)
            AudioServicesPlaySystemSound(1005)
            #endif
            return
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        // Nur anspielen
        Task { try? await Task.sleep(for: .seconds(5)); player?.setVolume(0, fadeDuration: 0.8) }
    }
    static func stop() { player?.stop() }
}
#endif

// MARK: - Wecker

struct WakeAlarm: Codable, Identifiable, Equatable {
    var id = UUID()
    var hour = 7
    var minute = 0
    /// Wochentage 1 = Montag … 7 = Sonntag. Leer = einmalig.
    var days: [Int] = [1, 2, 3, 4, 5]
    /// Nur bei einmaligen Weckern: an welchem Tag.
    var date: Date?
    var label = ""
    var enabled = true
    var safeWake = false
    /// Beim Beenden Morning Briefing mit Musik starten. Neue Wecker standardmäßig ohne.
    var briefing = false

    var isOnce: Bool { days.isEmpty }

    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    static let dayNames = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]

    var repeatText: String {
        if isOnce {
            guard let next = nextFire() else { return "Einmalig" }
            let f = DateFormatter()
            f.locale = Locale(identifier: "de_DE")
            if Calendar.current.isDateInToday(next) { return "Einmalig, heute" }
            if Calendar.current.isDateInTomorrow(next) { return "Einmalig, morgen" }
            f.dateFormat = "EEEE, d. MMMM"
            return "Einmalig, \(f.string(from: next))"
        }
        let set = Set(days)
        if set.count == 7 { return "Täglich" }
        if set == [1, 2, 3, 4, 5] { return "Werktags" }
        if set == [6, 7] { return "Am Wochenende" }
        return days.sorted().map { Self.dayNames[$0 - 1] }.joined(separator: ", ")
    }

    /// Nächster Weckzeitpunkt (für einmalige Wecker und die Anzeige).
    func nextFire(after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        if isOnce {
            let day = date ?? now
            guard var d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return nil }
            if date == nil && d <= now { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
            return d > now ? d : nil
        }
        for offset in 0...7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: now),
                  let d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
            // Calendar: 1 = Sonntag … 7 = Samstag → in 1 = Montag … 7 = Sonntag umrechnen
            let wd = (cal.component(.weekday, from: d) + 5) % 7 + 1
            if d > now && days.contains(wd) { return d }
        }
        return nil
    }

    /// Wann dieser Wecker heute (zuletzt) geklingelt hat – Basis für die SafeWake-Frist.
    func lastFire(before now: Date = Date()) -> Date? {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now).flatMap { $0 <= now ? $0 : nil }
    }
}

extension WakeAlarm {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 7
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        days = try c.decodeIfPresent([Int].self, forKey: .days) ?? [1, 2, 3, 4, 5]
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        safeWake = try c.decodeIfPresent(Bool.self, forKey: .safeWake) ?? false
        // Wecker von vor dieser Einstellung hatten immer ein Briefing
        briefing = try c.decodeIfPresent(Bool.self, forKey: .briefing) ?? true
    }
}

/// Alle Wecker – gespeichert in UserDefaults und mit AlarmKit abgeglichen.
@Observable
@MainActor
final class AlarmStore {
    static let shared = AlarmStore()
    private(set) var alarms: [WakeAlarm] = []
    var lastError = ""

    private static let key = "wakeAlarms"

    init() { load() }

    /// Nach einem Profil-Import neu einlesen.
    func reload() { load() }

    func alarm(id: UUID) -> WakeAlarm? { alarms.first { $0.id == id } }

    private func load() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.key), let list = try? JSONDecoder().decode([WakeAlarm].self, from: data) {
            alarms = list
        } else if let old = d.string(forKey: "safeWakeAlarmID").flatMap(UUID.init) {
            // Übernahme des bisherigen Einzelweckers
            let map = ["mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7]
            let days = (d.string(forKey: "wakeDays") ?? "mon,tue,wed,thu,fri").split(separator: ",").compactMap { map[String($0)] }
            alarms = [WakeAlarm(id: old, hour: d.object(forKey: "wakeHour") as? Int ?? 7,
                                minute: d.object(forKey: "wakeMinute") as? Int ?? 0, days: days,
                                safeWake: d.bool(forKey: "safeWakeEnabled"), briefing: true)]
            d.removeObject(forKey: "safeWakeAlarmID")
            save()
        }
        // Abgelaufene einmalige Wecker ausschalten
        var changed = false
        for i in alarms.indices where alarms[i].enabled && alarms[i].isOnce && alarms[i].date != nil && alarms[i].nextFire() == nil {
            alarms[i].enabled = false; changed = true
        }
        if changed { save() }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(alarms), forKey: Self.key)
    }

    // MARK: Ändern

    func upsert(_ a: WakeAlarm) async {
        if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i] = a } else { alarms.append(a) }
        alarms.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        save()
        await sync(a)
    }

    func setEnabled(_ id: UUID, _ on: Bool) async {
        guard var a = alarm(id: id) else { return }
        a.enabled = on
        // Abgelaufenen einmaligen Wecker beim Einschalten auf den nächsten passenden Tag legen
        if on && a.isOnce && a.nextFire() == nil { a.date = nil }
        await upsert(a)
    }

    func delete(_ id: UUID) {
        cancelSystemAlarm(id)
        alarms.removeAll { $0.id == id }
        save()
    }

    // MARK: AlarmKit

    private func sync(_ a: WakeAlarm) async {
        lastError = ""
        cancelSystemAlarm(a.id)
        guard a.enabled else { return }
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            do { try await MorningAlarmScheduler.schedule(a) } catch {
                lastError = error.localizedDescription
                if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i].enabled = false; save() }
            }
        }
        #endif
    }

    private func cancelSystemAlarm(_ id: UUID) {
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) { MorningAlarmScheduler.cancel(id) }
        #endif
    }
}
