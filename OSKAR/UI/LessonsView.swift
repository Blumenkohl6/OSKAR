import SwiftUI

/// Zeigt OSKARs gelernte Vorgehens-Regeln; einzeln oder alle löschbar.
struct LessonsView: View {
    @State private var lessons = Lessons.all

    var body: some View {
        Form {
            if lessons.isEmpty {
                Text("Noch nichts gelernt. Nach längeren Aufgaben mit mehreren Schritten oder Fehlern legt OSKAR hier Regeln ab.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(lessons) { l in
                        VStack(alignment: .leading, spacing: 4) {
                            if let when = l.when { Text(when).font(.caption).bold().foregroundStyle(.secondary) }
                            Text(l.text)
                            Text(l.created, format: .dateTime.day().month().hour().minute())
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .contextMenu {
                            Button("Vergessen", role: .destructive) { remove(l.id) }
                        }
                    }
                    .onDelete { idx in idx.map { lessons[$0].id }.forEach(remove) }
                } footer: {
                    Text("Zum Löschen nach links wischen bzw. Rechtsklick → Vergessen.")
                }
                Section {
                    Button("Alles vergessen", role: .destructive) { Lessons.clear(); lessons = [] }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Gelernte Abläufe")
        .onAppear { lessons = Lessons.all }
    }

    private func remove(_ id: UUID) {
        Lessons.delete(id)
        lessons = Lessons.all
    }
}
