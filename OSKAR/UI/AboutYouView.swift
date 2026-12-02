import SwiftUI

/// „Über dich“: Name, Geburtstag und ein Notizbuch mit allem, was OSKAR wissen soll.
/// Eingabe wie ein Satz an OSKAR („Merk dir: …“); das Thema wird erraten und lässt sich ändern.
struct AboutYouView: View {
    @State private var name = Prefs.userName
    @State private var hasBirthday = Prefs.birthday != nil
    @State private var birthday = Prefs.birthday ?? Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!
    @State private var facts = Prefs.facts
    @State private var draft = ""
    @State private var topic: Fact.Topic = .alltag
    @State private var topicTouched = false
    @State private var editing: Fact?
    @FocusState private var composerFocused: Bool

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    private static let suggestions = [
        "Ich arbeite als …", "Meine Freundin heißt …", "Ich fahre mit dem Fahrrad zur Arbeit",
        "Ich bin Vegetarier", "Montags habe ich Training", "Ich höre am liebsten …",
    ]

    var body: some View {
        List {
            Section {
                TextField("Dein Name", text: $name)
                    .textContentType(.givenName)
                Toggle("Geburtstag angeben", isOn: $hasBirthday.animation())
                if hasBirthday {
                    DatePicker("Geburtstag", selection: $birthday, displayedComponents: .date)
                }
            } header: { Text("Wer du bist") }

            if facts.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Erzähl OSKAR, was er wissen soll – Menschen, Arbeit, Vorlieben, Gewohnheiten. Er nutzt es in jeder Antwort und im Morgenbriefing.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 8) {
                            ForEach(Self.suggestions, id: \.self) { s in
                                Button(s) { start(with: s) }
                                    .font(.footnote)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(glow.opacity(0.14), in: Capsule())
                                    .foregroundStyle(glow)
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                } header: { Text("Was OSKAR über dich weiß") }
            } else {
                ForEach(Fact.Topic.allCases) { t in
                    let items = facts.filter { $0.topic == t }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { f in
                                Button { editing = f } label: {
                                    Text(f.text).foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                                .swipeActions {
                                    Button(role: .destructive) { remove(f) } label: { Label("Vergessen", systemImage: "trash") }
                                }
                                .contextMenu {
                                    Menu("Thema") {
                                        ForEach(Fact.Topic.allCases) { nt in
                                            Button { move(f, to: nt) } label: { Label(nt.label, systemImage: nt.symbol) }
                                        }
                                    }
                                    Button(role: .destructive) { remove(f) } label: { Label("Vergessen", systemImage: "trash") }
                                }
                            }
                        } header: { Label(t.label, systemImage: t.symbol) }
                    }
                }
                Section {} footer: {
                    Text("Antippen zum Bearbeiten, nach links wischen zum Vergessen, lange drücken für ein anderes Thema.")
                }
            }
        }
        .navigationTitle("Über dich")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) { composer }
        .sheet(item: $editing) { f in
            FactEditor(fact: f) { updated in
                if let i = facts.firstIndex(where: { $0.id == updated.id }) { facts[i] = updated }
            }
            .presentationDetents([.medium])
        }
        .onChange(of: name) { _, v in Prefs.userName = v.trimmingCharacters(in: .whitespaces) }
        .onChange(of: hasBirthday) { _, on in Prefs.birthday = on ? birthday : nil }
        .onChange(of: birthday) { _, d in if hasBirthday { Prefs.birthday = d } }
        .onChange(of: facts) { _, f in Prefs.facts = f }
        .onChange(of: draft) { _, d in if !topicTouched { topic = Fact.Topic.guess(d) } }
    }

    // MARK: Eingabe

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                ForEach(Fact.Topic.allCases) { t in
                    Button { topic = t; topicTouched = true } label: { Label(t.label, systemImage: t.symbol) }
                }
            } label: {
                Image(systemName: topic.symbol)
                    .font(.body.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .background(glow.opacity(0.16), in: Circle())
                    .foregroundStyle(glow)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel("Thema: \(topic.label)")

            TextField("Merk dir: …", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($composerFocused)
                .submitLabel(.done)
                .onSubmit(add)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 19, style: .continuous))

            Button(action: add) {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.bold))
                    .frame(width: 38, height: 38)
                    .background(canAdd ? glow : Color.secondary.opacity(0.3), in: Circle())
                    .foregroundStyle(.white)
            }
            .disabled(!canAdd)
            .accessibilityLabel("Merken")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canAdd: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func start(with suggestion: String) {
        draft = suggestion.replacingOccurrences(of: " …", with: " ")
        composerFocused = true
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        withAnimation(.spring(duration: 0.4)) {
            facts.append(Fact(text: text, topic: topic))
        }
        draft = ""
        topicTouched = false
        SwarmSignal.shared.feel(.zuneigung, hold: 3)
        SwarmSignal.shared.pulse(0.5)
    }

    private func remove(_ f: Fact) { withAnimation { facts.removeAll { $0.id == f.id } } }
    private func move(_ f: Fact, to t: Fact.Topic) {
        withAnimation { if let i = facts.firstIndex(where: { $0.id == f.id }) { facts[i].topic = t } }
    }
}

private struct FactEditor: View {
    @State var fact: Fact
    let onSave: (Fact) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Notiz", text: $fact.text, axis: .vertical).lineLimit(2...8)
                Picker("Thema", selection: $fact.topic) {
                    ForEach(Fact.Topic.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Notiz bearbeiten")
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { onSave(fact); dismiss() }
                        .disabled(fact.text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            #endif
            .macSheetBar("Notiz bearbeiten", doneLabel: "Sichern",
                         doneDisabled: fact.text.trimmingCharacters(in: .whitespaces).isEmpty,
                         cancel: { dismiss() }) { onSave(fact); dismiss() }
        }
    }
}

/// Einfacher Umbruch-Layout für die Vorschläge.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing
            row = max(row, sz.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            row = max(row, sz.height)
        }
    }
}
