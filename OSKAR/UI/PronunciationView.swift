import SwiftUI

/// Einstellungen → Stimme → Aussprache: Wörter, die OSKAR anders aussprechen soll (Namen, englische Begriffe …).
struct PronunciationView: View {
    @State private var entries = Pronunciation.entries
    @State private var word = ""
    @State private var spoken = ""
    @FocusState private var focus: Field?
    private enum Field { case word, spoken }

    var body: some View {
        Form {
            Section {
                TextField("Wort, z. B. Siobhan", text: $word)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .word)
                    .onSubmit { focus = .spoken }
                TextField("So sprechen, z. B. Schiwohn oder [ˈʃɪvoːn]", text: $spoken)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .spoken)
                    .onSubmit(add)
                HStack {
                    Button { preview() } label: { Label("Anhören", systemImage: "waveform") }
                        .disabled(word.isEmpty && spoken.isEmpty)
                    Spacer()
                    Button("Hinzufügen", action: add)
                        .buttonStyle(.borderedProminent)
                        .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty || spoken.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: { Text("Neues Wort") } footer: {
                Text("Schreib die Aussprache so, wie man sie auf Deutsch lesen würde – oder als Lautschrift (IPA) in eckigen Klammern, z. B. [ˈʃɪvoːn]. Apple-Stimmen sprechen Lautschrift exakt; Thorsten liest eine möglichst nahe deutsche Umschreibung. Mit „Anhören“ hörst du sofort, wie es klingt.")
            }

            if !entries.isEmpty {
                Section("Deine Wörter") {
                    ForEach(entries) { e in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.word)
                                Text(Pronunciation.isIPA(e.spoken) ? "Lautschrift: \(e.spoken)" : "gesprochen: \(e.spoken)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { listen(e.word) } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("\(e.word) anhören")
                        }
                    }
                    .onDelete { entries.remove(atOffsets: $0); Pronunciation.entries = entries }
                }
            }

            Section {
                Text("Daten („am 3.12.“ → „am dritten Dezember“), Uhrzeiten, Abkürzungen (Dr., z. B., Str.), Einheiten und Begriffe wie iPhone, Spotify oder WLAN spricht OSKAR schon richtig aus. Eigene Einträge haben Vorrang.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Automatisch") }
        }
        .formStyle(.grouped)
        .navigationTitle("Aussprache")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func add() {
        let w = word.trimmingCharacters(in: .whitespaces), s = spoken.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !s.isEmpty else { return }
        entries.removeAll { $0.word.lowercased() == w.lowercased() }
        entries.append(.init(word: w, spoken: s))
        entries.sort { $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }
        Pronunciation.entries = entries
        word = ""; spoken = ""; focus = .word
    }

    /// Noch nicht gespeicherten Eintrag probehören: das Wort wird mit der eingegebenen Aussprache gesprochen.
    private func preview() {
        let w = word.trimmingCharacters(in: .whitespaces), s = spoken.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { listen(s); return }
        Pronunciation.preview = s.isEmpty ? nil : .init(word: w, spoken: s)
        Task {
            await SpeechOutput.shared.speak(w)
            Pronunciation.preview = nil
        }
    }

    private func listen(_ text: String) {
        Task { await SpeechOutput.shared.speak(text) }
    }
}
