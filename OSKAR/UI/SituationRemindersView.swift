import SwiftUI

/// Einstellungen → Erinnerungen an Situationen: ansehen, „jedes Mal“ umschalten, löschen.
/// Angelegt werden sie per Sprache oder Chat („Wenn ich das nächste Mal auf dem InvoiceFlow-Server bin, erinnere mich ans Backup“).
struct SituationRemindersView: View {
    @State private var watch = SituationWatch.shared

    var body: some View {
        Form {
            if watch.reminders.isEmpty {
                Section {
                    Text("Noch keine. Sag zum Beispiel:")
                    ForEach(["„Wenn ich das nächste Mal auf dem InvoiceFlow-Server bin, erinnere mich ans Backup.“",
                             "„Wenn das Meeting mit Anna anfängt, erinnere mich an die Folien.“",
                             "„Wenn ich wieder am Mac bin, erinnere mich an die Rechnung.“",
                             "„Sobald ich im Büro-WLAN bin, erinnere mich ans Paket.“"], id: \.self) {
                        Text($0).font(.callout).foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    ForEach(watch.reminders) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: symbol(r.kind)).foregroundStyle(.secondary)
                                Text(r.text).font(.body.weight(.medium))
                                Spacer()
                                Button(role: .destructive) { watch.remove(r.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("„\(r.text)“ löschen")
                            }
                            Text(r.condition.prefix(1).uppercased() + r.condition.dropFirst())
                                .font(.caption).foregroundStyle(.secondary)
                            Picker("Wie oft", selection: Binding(get: { r.times == 0 ? 0 : r.times == 1 ? 1 : 2 },
                                                                 set: { watch.setTimes(r.id, $0 == 2 ? max(2, r.times) : $0) })) {
                                Text("Einmalig").tag(1)
                                Text("Die nächsten … Male").tag(2)
                                Text("Jedes Mal").tag(0)
                            }
                            .pickerStyle(.menu)
                            if r.times > 1 {
                                Stepper(value: Binding(get: { r.times }, set: { watch.setTimes(r.id, max(2, $0)) }), in: 2...99) {
                                    Text("Noch \(r.times)-mal")
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            Section {} footer: {
                Text("OSKAR prüft alle paar Sekunden die vorderste App und ihren Fenstertitel, beginnende Termine, das WLAN und ob du nach einer Pause zurück bist – nur auf diesem Mac, ohne KI-Aufrufe. Er meldet sich, wenn die Situation eintritt: Mitteilung, Chat und – wenn er gerade frei ist – kurz per Stimme. Fenstertitel liest er nur mit der Bedienungshilfen-Erlaubnis.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Erinnerungen an Situationen")
    }

    private func symbol(_ k: SituationReminder.Kind) -> String {
        switch k {
        case .app: "macwindow"
        case .meeting: "person.2"
        case .wifi: "wifi"
        case .back: "figure.walk.arrival"
        }
    }
}
