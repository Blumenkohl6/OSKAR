import Foundation
import EventKit

struct EventInfo: Codable, Sendable {
    let title: String
    let start: Date
    let end: Date
    let location: String?
    let allDay: Bool
    let calendar: String
}

struct ReminderInfo: Codable, Sendable {
    let title: String
    let due: Date?
    let notes: String?
}

/// Zugriff auf Kalender und Erinnerungen (EventKit) – funktioniert auf iOS, iPadOS und macOS.
actor CalendarService {
    static let shared = CalendarService()
    private let store = EKEventStore()

    private func ensureEventAccess() async throws {
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { return }
        guard try await store.requestFullAccessToEvents() else {
            throw NSError(domain: "OSKAR", code: 1, userInfo: [NSLocalizedDescriptionKey: "Kein Kalenderzugriff erteilt."])
        }
    }

    private func ensureReminderAccess() async throws {
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess { return }
        guard try await store.requestFullAccessToReminders() else {
            throw NSError(domain: "OSKAR", code: 2, userInfo: [NSLocalizedDescriptionKey: "Kein Zugriff auf Erinnerungen erteilt."])
        }
    }

    func events(from start: Date, to end: Date) async throws -> [EventInfo] {
        try await ensureEventAccess()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map { EventInfo(title: $0.title ?? "(ohne Titel)", start: $0.startDate, end: $0.endDate,
                             location: $0.location, allDay: $0.isAllDay, calendar: $0.calendar.title) }
    }

    func createEvent(title: String, start: Date, end: Date, location: String?, notes: String?) async throws -> String {
        try await ensureEventAccess()
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.location = location
        event.notes = notes
        event.calendar = store.defaultCalendarForNewEvents
        try store.save(event, span: .thisEvent)
        return event.eventIdentifier ?? ""
    }

    func openReminders(dueBefore: Date?, dueFrom: Date? = nil) async throws -> [ReminderInfo] {
        try await ensureReminderAccess()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: dueFrom, ending: dueBefore, calendars: nil)
        let reminders: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
        return reminders.map {
            ReminderInfo(title: $0.title ?? "", due: $0.dueDateComponents.flatMap { Calendar.current.date(from: $0) }, notes: $0.notes)
        }
    }

    /// Legt eine Erinnerung an und meldet genau zurück, was gespeichert wurde – dann muss niemand in der App nachsehen.
    /// Gleicher Titel innerhalb der letzten 30 Minuten schon angelegt (typisch bei Wiederholversuchen)? Dann nur aktualisieren.
    func createReminder(title: String, due: Date?) async throws -> String {
        try await ensureReminderAccess()
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let recentCut = Date().addingTimeInterval(-30 * 60)
        if let twin = try await openReminderObjects().first(where: {
            Self.norm($0.title) == Self.norm(title) && ($0.creationDate ?? .distantPast) > recentCut
        }) {
            setDue(twin, due)
            try store.save(twin, commit: true)
            return "Gab es gerade schon – aktualisiert statt doppelt angelegt: " + Self.describe(twin)
        }
        let r = EKReminder(eventStore: store)
        r.title = title
        r.calendar = store.defaultCalendarForNewReminders()
        setDue(r, due)
        try store.save(r, commit: true)
        return "Angelegt: " + Self.describe(r)
    }

    /// Bestehende offene Erinnerung ändern: umbenennen, verschieben, abhaken oder löschen.
    func editReminder(match: String, action: String, newTitle: String?, due: Date?) async throws -> String {
        try await ensureReminderAccess()
        let all = try await openReminderObjects().sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        let q = Self.norm(match)
        let exact = all.filter { Self.norm($0.title) == q }
        let hits = exact.isEmpty ? all.filter { Self.norm($0.title).contains(q) || (!Self.norm($0.title).isEmpty && q.contains(Self.norm($0.title))) } : exact
        guard let r = hits.first else {
            throw NSError(domain: "OSKAR", code: 4, userInfo: [NSLocalizedDescriptionKey:
                "Keine offene Erinnerung passt zu „\(match)“. Prüfe die Titel mit get_reminders."])
        }
        if exact.isEmpty && hits.count > 1 {
            let names = hits.prefix(5).map { "„\($0.title ?? "")“" }.joined(separator: ", ")
            throw NSError(domain: "OSKAR", code: 5, userInfo: [NSLocalizedDescriptionKey:
                "Mehrdeutig – passt auf \(hits.count): \(names). Nimm den genauen Titel."])
        }
        let before = Self.describe(r)
        switch action {
        case "rename":
            guard let t = newTitle?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { throw Self.err("new_title fehlt.") }
            r.title = t
            if let due { setDue(r, due) }
        case "reschedule":
            guard let due else { throw Self.err("due fehlt.") }
            setDue(r, due)
            if let t = newTitle, !t.isEmpty { r.title = t }
        case "complete":
            r.isCompleted = true
        case "delete":
            try store.remove(r, commit: true)
            return "Gelöscht: " + before
        default:
            throw Self.err("Unbekannte Aktion „\(action)“ (rename, reschedule, complete, delete).")
        }
        try store.save(r, commit: true)
        return action == "complete" ? "Abgehakt: " + before : "Geändert: " + Self.describe(r)
    }

    private func openReminderObjects() async throws -> [EKReminder] {
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
    }

    private func setDue(_ r: EKReminder, _ due: Date?) {
        r.alarms?.forEach { r.removeAlarm($0) }
        guard let due else { r.dueDateComponents = nil; return }
        r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        r.addAlarm(EKAlarm(absoluteDate: due))
    }

    private static func describe(_ r: EKReminder) -> String {
        var s = "„\(r.title ?? "")“"
        if let d = r.dueDateComponents.flatMap({ Calendar.current.date(from: $0) }) {
            let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EEE d. MMM, HH:mm 'Uhr'"
            s += " fällig \(f.string(from: d))" + ((r.alarms?.isEmpty ?? true) ? "" : " mit Hinweis")
        } else { s += " ohne Termin" }
        if let list = r.calendar?.title { s += " (Liste \(list))" }
        return s + "."
    }

    private static func norm(_ s: String?) -> String {
        (s ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func err(_ m: String) -> NSError { NSError(domain: "OSKAR", code: 6, userInfo: [NSLocalizedDescriptionKey: m]) }
}
