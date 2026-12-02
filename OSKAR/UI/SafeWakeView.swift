import SwiftUI

struct SafeWakeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @AppStorage("wakeHour") private var hour = 7
    @AppStorage("wakeMinute") private var minute = 0
    @AppStorage("wakeDays") private var daysRaw = "mon,tue,wed,thu,fri"
    @State private var message = ""

    private let days: [(Locale.Weekday, String, String)] = [
        (.monday, "mon", "Mo"), (.tuesday, "tue", "Di"), (.wednesday, "wed", "Mi"), (.thursday, "thu", "Do"),
        (.friday, "fri", "Fr"), (.saturday, "sat", "Sa"), (.sunday, "sun", "So"),
    ]

    private var wakeTime: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        } set: { d in
            hour = Calendar.current.component(.hour, from: d)
            minute = Calendar.current.component(.minute, from: d)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("SafeWake weckt dich mit einem kurzen Briefing – erster Termin, Zeit bis dahin, Wetter mit Kleidungstipp und Erinnerungen – und startet danach einen zum Tag passenden Song in Spotify.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Section("Weckzeit") {
                    DatePicker("Uhrzeit", selection: wakeTime, displayedComponents: .hourAndMinute)
                    HStack(spacing: 6) {
                        ForEach(days, id: \.1) { _, key, label in
                            let on = daysRaw.split(separator: ",").contains(Substring(key))
                            Button(label) { toggle(key) }
                                .buttonStyle(.plain)
                                .frame(width: 36, height: 36)
                                .background(on ? Color.blue.opacity(0.6) : Color.white.opacity(0.08), in: Circle())
                        }
                    }
                    #if os(iOS)
                    Button("Wecker stellen") { schedule() }
                    Button("Wecker entfernen", role: .destructive) { cancel() }
                    #else
                    Text("Auf dem Mac: Kurzbefehle → Automation → Tageszeit → „SafeWake starten“.")
                        .font(.footnote).foregroundStyle(.secondary)
                    #endif
                }

                Section {
                    Button("Briefing jetzt testen") {
                        dismiss()
                        model.runSafeWake()
                    }
                } footer: {
                    if !message.isEmpty { Text(message) }
                }

                if let b = model.lastBriefing {
                    Section("Letztes Briefing") {
                        Text(b.briefing).font(.callout)
                        Label(b.song_query, systemImage: "music.note")
                        Text(b.song_reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("SafeWake")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func toggle(_ key: String) {
        var set = Set(daysRaw.split(separator: ",").map(String.init))
        if set.contains(key) { set.remove(key) } else { set.insert(key) }
        daysRaw = days.map(\.1).filter(set.contains).joined(separator: ",")
    }

    #if os(iOS)
    private func schedule() {
        let selected = Set(days.filter { daysRaw.contains($0.1) }.map(\.0))
        Task {
            if #available(iOS 26.0, *) {
                do {
                    try await SafeWakeScheduler.schedule(hour: hour, minute: minute, weekdays: selected)
                    message = String(format: "Wecker gestellt für %02d:%02d.", hour, minute)
                } catch {
                    message = error.localizedDescription
                }
            } else {
                message = "Der SafeWake-Wecker braucht iOS 26. Alternativ: Kurzbefehle-Automation „Wecker gestoppt“ → „SafeWake starten“."
            }
        }
    }

    private func cancel() {
        if #available(iOS 26.0, *) { SafeWakeScheduler.cancel(); message = "Wecker entfernt." }
    }
    #endif
}
