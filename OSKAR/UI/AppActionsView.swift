import SwiftUI

/// Einstellungen → Apps für Aktionen: welche App OSKAR für Navigation, Nachrichten usw. nimmt.
struct AppActionsView: View {
    @State private var choices: [AppAction: String] = Dictionary(uniqueKeysWithValues: AppAction.allCases.map { ($0, $0.choice) })

    var body: some View {
        Form {
            ForEach(AppAction.allCases) { action in
                Section {
                    Picker(selection: binding(action)) {
                        ForEach(action.options, id: \.id) { o in
                            Text(installed(o.scheme) ? o.label : "\(o.label) – nicht installiert").tag(o.id)
                        }
                    } label: {
                        Label(action.title, systemImage: action.symbol)
                    }
                }
            }
            Section {
                Text("OSKAR nimmt für diese Aktionen immer die gewählte App – außer du nennst ausdrücklich eine andere („öffne das in Apple Karten“). Ist eine gewählte App nicht installiert, weicht er auf die Standard-App aus.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Apps für Aktionen")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func binding(_ a: AppAction) -> Binding<String> {
        Binding(get: { choices[a] ?? a.defaultChoice }, set: { choices[a] = $0; a.choice = $0; Prefs.personaVersion += 1 })
    }

    private func installed(_ scheme: String?) -> Bool {
        guard let scheme else { return true }
        return AppLauncher.canOpen(scheme)
    }
}
