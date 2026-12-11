#if os(macOS)
import SwiftUI

/// Einstellungen → Anwesenheit: weg/zurück erkennen, Willkommen, vertraute Personen anlernen.
struct PresenceView: View {
    @State private var presence = PresenceWatch.shared
    @State private var faces = FaceGate.shared
    @State private var on = Prefs.presenceOn
    @State private var seconds = Prefs.presenceAwaySeconds
    @State private var pauseMusic = Prefs.presencePauseMusic
    @State private var speak = Prefs.presenceSpeak
    @State private var camera = Prefs.presenceCamera
    @State private var recheck = Prefs.presenceRecheck
    @State private var recheckSeconds = Prefs.presenceRecheckSeconds
    @State private var verify = Prefs.presenceVerify
    @State private var lock = Prefs.presenceLockStranger
    @State private var newName = ""
    @State private var busy = false
    @State private var message = ""
    @State private var enrolling: FaceEnrollment?

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        Form {
            Section {
                Toggle("Anwesenheit erkennen", isOn: $on)
                    .onChange(of: on) { _, v in Prefs.presenceOn = v; v ? presence.restart() : presence.stop() }
                LabeledContent("Weg nach") {
                    HStack(spacing: 8) {
                        TextField("Sekunden", value: $seconds, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("Sekunden ohne Eingabe").foregroundStyle(.secondary)
                        Stepper("", value: $seconds, in: 10...7200, step: seconds < 60 ? 5 : 30).labelsHidden()
                    }
                }
                .onChange(of: seconds) { _, v in
                    let clamped = max(10, v)
                    if clamped != v { seconds = clamped }
                    Prefs.presenceAwaySeconds = clamped
                }
                HStack {
                    ForEach([10, 30, 120, 300, 900], id: \.self) { v in
                        Button(v < 60 ? "\(v) s" : "\(v / 60) min") { seconds = v }
                            .buttonStyle(.bordered).controlSize(.small)
                            .tint(seconds == v ? glow : nil)
                    }
                    Spacer()
                    Text("= \(Prefs.durationText(seconds))").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Musik beim Weggehen pausieren und danach fortsetzen", isOn: $pauseMusic)
                    .onChange(of: pauseMusic) { _, v in Prefs.presencePauseMusic = v }
                Toggle("Willkommen auch sagen (nicht nur schreiben)", isOn: $speak)
                    .onChange(of: speak) { _, v in Prefs.presenceSpeak = v }
                Toggle("Vorher per Kamera schauen, ob doch jemand da ist", isOn: $camera)
                    .onChange(of: camera) { _, v in Prefs.presenceCamera = v }
                Toggle("Nach dem Wegmelden nochmal per Kamera nachsehen", isOn: $recheck)
                    .onChange(of: recheck) { _, v in Prefs.presenceRecheck = v }
                if recheck {
                    LabeledContent("Nachsehen nach") {
                        HStack(spacing: 8) {
                            TextField("Sekunden", value: $recheckSeconds, format: .number)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 60)
                            Text("Sekunden").foregroundStyle(.secondary)
                            Stepper("", value: $recheckSeconds, in: 5...300, step: 5).labelsHidden()
                        }
                    }
                    .onChange(of: recheckSeconds) { _, v in
                        let clamped = min(300, max(5, v))
                        if clamped != v { recheckSeconds = clamped }
                        Prefs.presenceRecheckSeconds = clamped
                    }
                }
                if !presence.lastEvent.isEmpty {
                    Text(presence.lastEvent).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Gehst du weg (keine Eingabe oder Bildschirm gesperrt), merkt sich OSKAR, wo du warst – die Musik läuft weiter, außer du lässt sie oben pausieren. Kommst du zurück, sagt er kurz, wo du warst, wie viele Mails kamen und was als Nächstes ansteht. Mit Kamera schaut er vor dem Wegmelden und während du weg bist einmal pro Minute kurz hin – so gilt Lesen oder Video schauen nicht als weg, und er merkt auch, wenn du dich nur hinsetzt. Mit „Nochmal nachsehen“ ist das Wegmelden erst vorläufig: Sitzt du nach \(Prefs.durationText(recheckSeconds)) doch noch da (oder bist in der Zeit zurück), zählt es nicht – kein Willkommen. Pausiert OSKAR beim Weggehen die Musik, dann erst, wenn die Kamera bestätigt, dass niemand da ist. Mit angelernten Personen hebt nur eine vertraute Person die Abwesenheit auf.")
            }
            .disabled(busy)

            Section {
                Toggle("Prüfen, wer zurückkommt", isOn: $verify)
                    .onChange(of: verify) { _, v in Prefs.presenceVerify = v }
                    .disabled(!faces.isTrained)
                Toggle("Sperren, wenn niemand Vertrautes erkannt wird", isOn: $lock)
                    .onChange(of: lock) { _, v in Prefs.presenceLockStranger = v }
                    .disabled(!verify || !faces.isTrained)
                ForEach(faces.people) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            if faces.needsRetraining(p) {
                                Text("Mit älterer Version angelernt – bitte neu anlernen").font(.caption).foregroundStyle(.orange)
                            } else {
                                Text("\(p.faceSamples.count) Bilder · \(p.coveredAngles) Blickwinkel").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(faces.needsRetraining(p) ? "Neu anlernen" : "Nachlernen") { train(p.name, id: p.id) }
                            .buttonStyle(.bordered).disabled(busy)
                        Button(role: .destructive) { faces.remove(p.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).disabled(busy)
                    }
                }
                HStack {
                    TextField("Name, z. B. \(Prefs.userName.isEmpty ? "Philipp" : Prefs.userName)", text: $newName)
                        .onSubmit { add() }
                    Button("Anlernen") { add() }
                        .disabled(busy || newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Button { test() } label: { Label("Jetzt prüfen", systemImage: "person.crop.circle.badge.checkmark") }
                    .disabled(busy || !faces.isTrained)
                if !message.isEmpty { Text(message).font(.callout) }
            } header: { Text("Vertraute Personen") } footer: {
                Text("Anlernen wie bei Face ID: gerade schauen, Kopf im Kreis bewegen, bis der Ring voll ist, dann lächeln und sprechen – der Pfeil zeigt, wohin der Kopf noch muss. Kommt jemand nach einer Pause zurück, schaut OSKAR 1–2 Sekunden durch die Kamera und entscheidet über mehrere Bilder: Nur wenn die klare Mehrheit passt, gilt die Person als erkannt. Uneindeutig zählt nie als erkannt – dann verrät er nichts und schaut gleich nochmal. Bei Unbekannten liest er nichts vor, setzt keine Musik fort, nennt dir den Besuch später und sperrt auf Wunsch den Bildschirm. Gesperrt wird dann auch, wenn jemand tippt oder die Maus bewegt, aber kein Gesicht vor der Kamera ist – oder nach drei Versuchen niemand sicher erkannt wird. Entsperrst du selbst mit Passwort oder Touch ID, ist keine Prüfung nötig. Gesichtsdaten bleiben verschlüsselt auf diesem Mac. Ohne Tiefensensor ist das ein Privatsphäre-Schutz, kein Sicherheitsschloss: Ein gutes Foto oder Video kann ihn täuschen. Mit „Nachlernen“ ergänzt du Brille, anderes Licht oder Abendstimmung.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Anwesenheit")
        .sheet(item: $enrolling) { m in
            FaceEnrollView(model: m) { text in
                enrolling = nil
                if let text { message = text }
            }
        }
    }

    private func add() {
        let n = newName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        train(n, id: nil)
        newName = ""
    }

    private func train(_ name: String, id: UUID?) {
        message = ""
        enrolling = FaceEnrollment(name: name, personID: id)
    }

    private func test() {
        busy = true; message = "Schau in die Kamera …"
        Task {
            message = switch await faces.check() {
            case .trusted(let n): "Erkannt: \(n)."
            case .stranger: "Unbekannte Person."
            case .unsure: "Nicht sicher – würde nichts verraten und gleich nochmal schauen."
            case .noFace: "Kein Gesicht im Bild."
            }
            busy = false
        }
    }
}
#endif
