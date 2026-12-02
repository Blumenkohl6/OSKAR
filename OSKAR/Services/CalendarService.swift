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

    func createReminder(title: String, due: Date?) async throws {
        try await ensureReminderAccess()
        let r = EKReminder(eventStore: store)
        r.title = title
        r.calendar = store.defaultCalendarForNewReminders()
        if let due {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            r.addAlarm(EKAlarm(absoluteDate: due))
        }
        try store.save(r, commit: true)
    }
}
