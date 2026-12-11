import Foundation
import Observation
import UserNotifications
#if os(macOS)
import AppKit
import ApplicationServices
import CoreWLAN
#endif

/// Erinnerung, die nicht zu einer Uhrzeit fällig wird, sondern in einer Situation:
/// „Wenn ich das nächste Mal auf dem InvoiceFlow-Server bin …“, „Wenn das Meeting mit Anna anfängt …“,
/// „Wenn ich wieder am Mac bin …“. Alles wird lokal ausgewertet, ohne Modell-Aufrufe.
struct SituationReminder: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        /// App ist vorne, optional mit Wörtern im Fenstertitel (z. B. Termius + „InvoiceFlow“)
        case app
        /// Ein Termin beginnt, dessen Titel oder Ort die Wörter enthält
        case meeting
        /// Mac ist mit einem WLAN verbunden (z. B. „Büro“)
        case wifi
        /// Zurück am Mac nach mindestens 5 Minuten Pause
        case back
    }

    var id = UUID()
    var text: String
    var kind: Kind
    var app: String?
    var words: [String] = []
    /// Mehrmals erinnern (mit Pause dazwischen) statt nur beim nächsten Mal.
    var repeats = false
    /// Bei `repeats`: noch so viele Male, dann gelöscht. nil = jedes Mal, ohne Ende.
    var remaining: Int?
    var created = Date()
    var lastFired: Date?

    /// Wie oft: 1 = einmalig, n = die nächsten n Male, 0 = jedes Mal.
    var times: Int {
        get { repeats ? (remaining ?? 0) : 1 }
        set {
            repeats = newValue != 1
            remaining = newValue > 1 ? newValue : nil
        }
    }

    /// „einmalig“, „noch 3-mal“, „jedes Mal“
    var timesText: String {
        switch times {
        case 0: "jedes Mal"
        case 1: "einmalig"
        default: "noch \(times)-mal"
        }
    }

    /// „wenn du in Termius bist und „InvoiceFlow“ im Fenster steht“
    var condition: String {
        let w = words.map { "„\($0)“" }.joined(separator: " und ")
        switch kind {
        case .app:
            let a = app.map { "in \($0)" } ?? "in einem Fenster"
            return words.isEmpty ? "wenn du \(a) bist" : "wenn du \(a) bist und \(w) im Fenster steht"
        case .meeting: return "wenn ein Termin mit \(w.isEmpty ? "beliebigem Titel" : w) beginnt"
        case .wifi: return "wenn du im WLAN \(w) bist"
        case .back: return "wenn du wieder am Mac bist"
        }
    }
}

/// Speichert Situations-Erinnerungen und prüft alle paar Sekunden, ob eine eintritt.
/// Ausgelöst wird beim Eintreten (Übergang „trifft nicht zu“ → „trifft zu“), nicht solange sie anhält.
@MainActor
@Observable
final class SituationWatch {
    static let shared = SituationWatch()

    private(set) var reminders: [SituationReminder] = []
    /// Wird beim Auslösen aufgerufen (Chat-Zeile, Sprechen).
    @ObservationIgnored var onFire: ((SituationReminder) -> Void)?

    private static let key = "situationReminders"
    /// Mindestabstand bei wiederholten Erinnerungen.
    private static let cooldown: TimeInterval = 20 * 60
    /// Ab so langer Untätigkeit gilt man als weg.
    private static let awayAfter: TimeInterval = 5 * 60

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wasActive: [UUID: Bool] = [:]
    @ObservationIgnored private var away = false
    /// Von der Anwesenheits-Erkennung gemeldet: eine vertraute Person ist zurück.
    @ObservationIgnored private var returned = false

    /// Anwesenheit hat eine Rückkehr bestätigt (ggf. mit Gesichtsprüfung).
    func markReturned() {
        returned = true
        tick()
    }
    @ObservationIgnored private var meetings: [EventInfo] = []
    @ObservationIgnored private var meetingsLoaded = Date.distantPast
    @ObservationIgnored private var wifi: String?
    @ObservationIgnored private var wifiLoaded = Date.distantPast
    /// Letzte App außer OSKAR (spricht man mit OSKAR, bleibt die Situation die vorige).
    @ObservationIgnored private var lastApp: (name: String, bundle: String, title: String)?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([SituationReminder].self, from: data) {
            reminders = list
        }
    }

    // MARK: Verwalten

    /// Legt eine Erinnerung an. Trifft die Situation gerade schon zu, meldet sie sich erst beim nächsten Eintreten.
    func add(_ r: SituationReminder) -> (reminder: SituationReminder, activeNow: Bool) {
        reminders.append(r)
        save()
        let now = isActive(r, snapshot())
        wasActive[r.id] = now
        requestNotificationPermission()
        start()
        return (r, now)
    }

    @discardableResult
    /// Löscht alle Erinnerungen, deren Text passt (sonst die, deren Bedingung passt). Liefert die gelöschten.
    func remove(matching text: String) -> [SituationReminder] {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        var hit = reminders.filter { $0.text.lowercased().contains(t) || t.contains($0.text.lowercased()) }
        if hit.isEmpty { hit = reminders.filter { $0.condition.lowercased().contains(t) } }
        let ids = Set(hit.map(\.id))
        reminders.removeAll { ids.contains($0.id) }
        if !hit.isEmpty { save() }
        return hit
    }

    func remove(_ id: UUID) {
        reminders.removeAll { $0.id == id }
        save()
    }

    /// 1 = einmalig, n = die nächsten n Male, 0 = jedes Mal.
    func setTimes(_ id: UUID, _ n: Int) {
        guard let i = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[i].times = max(0, n)
        save()
    }

    /// Kurze Liste für das Modell und den Chat.
    var summary: String {
        reminders.isEmpty ? "Keine Situations-Erinnerungen."
            : reminders.map { "• „\($0.text)“ – \($0.condition) (\($0.timesText))" }.joined(separator: "\n")
    }

    private func save() {
        if let data = try? JSONEncoder().encode(reminders) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    // MARK: Beobachten

    /// Startet die Prüfung (alle 3 s; nur solange es Erinnerungen gibt).
    func start() {
        #if os(macOS)
        guard timer == nil, !reminders.isEmpty else { return }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        #endif
    }

    private func tick() {
        guard !reminders.isEmpty else { timer?.invalidate(); timer = nil; return }
        refreshSlowSources()
        let snap = snapshot()
        for r in reminders {
            let active = isActive(r, snap)
            let before = wasActive[r.id] ?? false
            wasActive[r.id] = active
            guard active, !before else { continue }
            if let last = r.lastFired, Date().timeIntervalSince(last) < Self.cooldown { continue }
            fire(r)
        }
    }

    private func fire(_ r: SituationReminder) {
        SpotifyService.log("Situations-Erinnerung: „\(r.text)“ (\(r.condition))")
        if r.times != 1, let i = reminders.firstIndex(where: { $0.id == r.id }) {
            reminders[i].lastFired = Date()
            if let n = reminders[i].remaining { reminders[i].times = n - 1 } // 2 → 1 heißt: nur noch einmal
        } else {
            reminders.removeAll { $0.id == r.id }
            wasActive[r.id] = nil
        }
        save()
        notify(r)
        onFire?(r)
    }

    // MARK: Situation erfassen

    struct Snapshot {
        var app = ""
        var bundle = ""
        var title = ""
        var wifi: String?
        var meetings: [EventInfo] = []
        var cameBack = false
    }

    private func snapshot() -> Snapshot {
        var s = Snapshot()
        #if os(macOS)
        if let front = NSWorkspace.shared.frontmostApplication {
            if front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                let title = Self.windowTitle(of: front.processIdentifier) ?? ""
                lastApp = (front.localizedName ?? "", front.bundleIdentifier ?? "", title)
            }
        }
        if let a = lastApp { s.app = a.name; s.bundle = a.bundle; s.title = a.title }
        // Zurück am Mac: mit Anwesenheits-Erkennung nur nach deren Prüfung (ein Fremder löst nichts aus),
        // sonst selbst: lange untätig, jetzt wieder Eingaben
        if Prefs.presenceOn {
            s.cameBack = returned
            returned = false
        } else {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if idle > Self.awayAfter { away = true } else if away, idle < 10 { away = false; s.cameBack = true }
        }
        #endif
        s.wifi = wifi
        s.meetings = meetings
        return s
    }

    private func refreshSlowSources() {
        #if os(macOS)
        if reminders.contains(where: { $0.kind == .wifi }), Date().timeIntervalSince(wifiLoaded) > 30 {
            wifiLoaded = Date()
            wifi = CWWiFiClient.shared().interface()?.ssid() // braucht Ortungsdienste-Erlaubnis (hat OSKAR fürs Wetter)
        }
        #endif
        if reminders.contains(where: { $0.kind == .meeting }), Date().timeIntervalSince(meetingsLoaded) > 60 {
            meetingsLoaded = Date()
            Task {
                let now = Date()
                if let e = try? await CalendarService.shared.events(from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(3600)) {
                    self.meetings = e.filter { !$0.allDay }
                }
            }
        }
    }

    func isActive(_ r: SituationReminder, _ s: Snapshot) -> Bool {
        let words = r.words.map { $0.lowercased() }
        switch r.kind {
        case .app:
            if let app = r.app?.lowercased(), !app.isEmpty {
                let name = s.app.lowercased(), bundle = s.bundle.lowercased()
                guard !name.isEmpty, name.contains(app) || app.contains(name) || bundle.contains(app.replacingOccurrences(of: " ", with: "")) else { return false }
            } else if words.isEmpty { return false }
            let title = s.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        case .meeting:
            // beginnt gerade: Start zwischen vor 1 Minute und in 2 Minuten
            let now = Date()
            return s.meetings.contains { e in
                e.start > now.addingTimeInterval(-60) && e.start < now.addingTimeInterval(120)
                    && words.allSatisfy { w in e.title.lowercased().contains(w) || (e.location ?? "").lowercased().contains(w) }
            }
        case .wifi:
            guard let ssid = s.wifi?.lowercased() else { return false }
            return words.allSatisfy { ssid.contains($0) }
        case .back:
            return s.cameBack
        }
    }

    #if os(macOS)
    /// Titel des vordersten Fensters (braucht die Bedienungshilfen-Erlaubnis, sonst nil).
    private static func windowTitle(of pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let window = w, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }
    #endif

    // MARK: Mitteilung

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ r: SituationReminder) {
        let c = UNMutableNotificationContent()
        c.title = "Erinnerung"
        c.body = r.text
        c.subtitle = r.condition.prefix(1).uppercased() + r.condition.dropFirst()
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        let center = UNUserNotificationCenter.current()
        #if os(macOS)
        if center.delegate == nil { center.delegate = SituationBanner.shared }
        #endif
        center.add(UNNotificationRequest(identifier: "situation-\(r.id.uuidString)-\(Date().timeIntervalSince1970)", content: c, trigger: nil))
    }
}

#if os(macOS)
/// Mitteilung auch zeigen, wenn OSKAR gerade vorne ist.
final class SituationBanner: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SituationBanner()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
#endif

private extension SituationReminder {
    func also(_ f: (Self) -> Void) -> Self { f(self); return self }
}
