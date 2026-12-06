import SwiftUI
import AVFoundation
import SilentSpeechKit

extension Prefs {
    /// Antippen des Schwarms liest von den Lippen statt übers Mikrofon zuzuhören.
    static var silentSpeech: Bool {
        get { UserDefaults.standard.bool(forKey: "silentSpeech") }
        set { UserDefaults.standard.set(newValue, forKey: "silentSpeech") }
    }
    /// Angelernte Sätze berücksichtigen (aus = nur freies Lippenlesen).
    static var silentPhrases: Bool {
        get { UserDefaults.standard.object(forKey: "silentPhrases") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "silentPhrases") }
    }
    /// Adresse des Lippenlese-Dienstes für freien Text (leer = aus).
    static var lipServer: String {
        get {
            if let s = UserDefaults.standard.string(forKey: "lipServer"), !s.isEmpty { return s }
            #if os(macOS)
            return "http://localhost:8765" // auf dem Mac läuft der Lippenleser lokal
            #else
            return ""
            #endif
        }
        set { UserDefaults.standard.set(newValue, forKey: "lipServer") }
    }
    /// Freies Lippenlesen (alles, was nicht angelernt ist): aus, Englisch auf dem Gerät oder Deutsch über den Mac.
    enum FreeReading: String, CaseIterable, Identifiable {
        case off, english, german
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: "Aus"
            case .english: "Englisch – auf dem Gerät"
            case .german: "Deutsch – über den Mac (MultiVSR)"
            }
        }
    }
    static var freeReading: FreeReading {
        get {
            if let s = UserDefaults.standard.string(forKey: "lipFreeMode"), let m = FreeReading(rawValue: s) { return m }
            // Bisher eingetragener Dienst → Deutsch über den Mac beibehalten
            return (UserDefaults.standard.string(forKey: "lipServer") ?? "").isEmpty ? .off : .german
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lipFreeMode") }
    }
    /// Strenge der Erkennung (0.8 großzügig … 1.25 streng).
    static var silentStrictness: Float {
        get { UserDefaults.standard.object(forKey: "silentStrictness") as? Float ?? 1 }
        set { UserDefaults.standard.set(newValue, forKey: "silentStrictness") }
    }
}

/// Einstellungen → Lautlos sprechen: einschalten, Sätze anlernen, testen.
struct SilentSpeechView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("silentSpeech") private var enabled = false
    @AppStorage("silentStrictness") private var strictness: Double = 1
    @AppStorage("silentPhrases") private var usePhrases = true
    @State private var newText = ""
    @State private var server = Prefs.lipServer
    @State private var freeMode = Prefs.freeReading
    @State private var englishStatus = ""
    @State private var serverStatus = ""
    @State private var busyPhrase: UUID?
    @State private var testing = false
    @State private var message = ""

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)
    private static let suggestions = ["Pause", "Weiter", "Nächster Song", "Wie wird das Wetter?",
                                      "Was steht heute an?", "Stopp die Nachwecker", "Lauter", "Leiser"]

    private var silent: SilentSpeech { model.silent }
    private var recording: Bool { busyPhrase != nil || testing }

    var body: some View {
        Form {
            Section {
                Toggle("Lautlos sprechen", isOn: $enabled)
                Toggle("Angelernte Sätze verwenden", isOn: $usePhrases)
                    .onChange(of: usePhrases) { _, v in silent.usesPhrases = v }
                Picker("Erkennung", selection: $strictness) {
                    Text("Großzügig").tag(0.8)
                    Text("Normal").tag(1.0)
                    Text("Streng").tag(1.25)
                }
                .onChange(of: strictness) { _, v in silent.strictness = Float(v) }
            } footer: {
                Text("Ist es an, liest OSKAR beim Antippen des Schwarms von deinen Lippen statt zuzuhören – über die Frontkamera, nur auf dem Gerät. Er erkennt die Sätze, die du unten anlernst; jeder erkannte Satz wird wie gesprochen ausgeführt. Großzügig erkennt mehr, streng irrt seltener.")
            }

            Section {
                Picker("Freies Lippenlesen", selection: $freeMode) {
                    ForEach(Prefs.FreeReading.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: freeMode) { _, v in
                    Prefs.freeReading = v
                    model.configureLipServer()
                    if v == .english { loadEnglish() }
                }
                if freeMode == .english {
                    Label(englishStatus.isEmpty ? (model.englishLipModelBundled ? "Modell an Bord" : "Modell fehlt in dieser App-Version") : englishStatus,
                          systemImage: model.englishLipModelBundled ? "checkmark.seal" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(model.englishLipModelBundled ? glow : .orange)
                }
                if freeMode == .german {
                    TextField("Adresse des Lippenlesers", text: $server, prompt: Text("Adresse, z. B. http://192.168.178.10:8765"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .onSubmit { Prefs.lipServer = server; model.configureLipServer() }
                        .onChange(of: server) { _, v in Prefs.lipServer = v.trimmingCharacters(in: .whitespaces) }
                    Button("Verbindung prüfen") { checkServer() }
                        .disabled(server.isEmpty)
                    if !serverStatus.isEmpty { Text(serverStatus).font(.footnote) }
                }
            } header: { Text("Freies Lippenlesen") } footer: {
                switch freeMode {
                case .off:
                    Text("Nur angelernte Sätze werden erkannt.")
                case .english:
                    Text("Liest beliebige englische Sätze direkt auf diesem Gerät – offline, ohne Server (Auto-AVSR, Imperial College; trainiert auf LRS3, nur privat nutzbar). Sprich lautlos auf Englisch, deutlich und frontal zur Kamera, bis 8 Sekunden. Angelernte Sätze haben Vorrang.")
                case .german:
                    Text("Liest deutsche Sätze über den OSKAR-Lippenleser (MultiVSR) auf deinem Mac. Auf dem Mac selbst „http://localhost:8765“, auf iPhone/iPad die Adresse des Macs im selben WLAN. Starten mit: Vendor/MultiVSR/.venv/bin/python Tools/lipserver/server.py. Experimentell: Deutsch wird nur grob erkannt.")
                }
            }

            if recording {
                Section {
                    VStack(spacing: 10) {
                        CameraPreview(session: silent.listener.session)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Text(stateText).font(.callout.weight(.medium))
                        ProgressView(value: Double(silent.level)).tint(glow)
                        Button("Abbrechen", role: .cancel) { silent.cancel() }
                    }
                    .padding(.vertical, 6)
                }
            }

            Section {
                ForEach(silent.phrases) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.text).foregroundStyle(p.isEnabled ? .primary : .secondary)
                            Text(p.samples.isEmpty ? "noch nicht angelernt"
                                 : (p.isTrained ? "angelernt · \(p.samples.count) Beispiele" : "\(p.samples.count) von \(Phrase.recommendedSamples) Beispielen"))
                                .font(.caption).foregroundStyle(p.isTrained ? glow : .secondary)
                        }
                        Spacer()
                        Toggle("Aktiv", isOn: Binding(get: { p.isEnabled }, set: { silent.setEnabled(p.id, $0) }))
                            .labelsHidden()
                            .disabled(p.samples.isEmpty)
                            .accessibilityLabel("„\(p.text)“ verwenden")
                        Button(p.isTrained ? "Nachlernen" : "Anlernen") { train(p) }
                            .buttonStyle(.bordered)
                            .disabled(recording)
                    }
                    .swipeActions {
                        Button(role: .destructive) { silent.removePhrase(p.id) } label: { Label("Löschen", systemImage: "trash") }
                    }
                    .contextMenu {
                        Button("Beispiele zurücksetzen") { silent.clearSamples(p.id) }
                        Button("Löschen", role: .destructive) { silent.removePhrase(p.id) }
                    }
                }
                HStack {
                    TextField("Neuer Satz, z. B. Nächster Song", text: $newText)
                        .onSubmit(add)
                    Button("Hinzufügen", action: add).disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if silent.phrases.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(Self.suggestions, id: \.self) { s in
                                Button(s) { silent.addPhrase(s) }
                                    .font(.footnote)
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            } header: { Text("Sätze") } footer: {
                Text("„Anlernen“: Schau in die Frontkamera, halte kurz den Mund still, dann sprich den Satz lautlos – deutlich, in deinem normalen Tempo. Pro Satz \(Phrase.recommendedSamples)×. Ähnlich aussehende Sätze (z. B. „Lauter“/„Leiser“) brauchen mehr Beispiele.")
            }

            Section {
                Button { test() } label: { Label("Erkennung testen", systemImage: "mouth") }
                    .disabled(recording || ((silent.trainedPhrases.isEmpty || !usePhrases) && freeMode == .off))
                Button { test(freeOnly: true) } label: { Label("Nur freie Erkennung testen", systemImage: "text.bubble") }
                    .disabled(recording || freeMode == .off)
                if !message.isEmpty { Text(message).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Lautlos sprechen")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { silent.strictness = Float(strictness); silent.usesPhrases = usePhrases }
        .onDisappear { silent.cancel() }
    }

    private var stateText: String {
        switch silent.state {
        case .starting?: "Kamera startet …"
        case .calibrating?: "Mund kurz still halten …"
        case .waiting?: busyPhrase != nil || silent.readsFreeText ? "Jetzt lautlos sprechen" : "Sprich einen angelernten Satz"
        case .speaking?: "Lese mit …"
        case nil: "…"
        }
    }

    private func checkServer() {
        model.configureLipServer()
        serverStatus = "Prüfe …"
        Task {
            guard let s = silent.server else { serverStatus = "Ungültige Adresse."; return }
            serverStatus = await s.isReachable() ? "Verbunden – freies Lippenlesen aktiv." : "Nicht erreichbar. Läuft der Dienst auf dem Mac?"
        }
    }

    private func loadEnglish() {
        guard model.englishLipModelBundled else { return }
        englishStatus = "Lade Modell …"
        Task {
            englishStatus = await model.prepareFreeReading() ? "Modell geladen – bereit" : "Modell ließ sich nicht laden"
        }
    }

    private func add() {
        let t = newText.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        silent.addPhrase(t)
        newText = ""
    }

    private func train(_ p: Phrase) {
        busyPhrase = p.id
        message = ""
        Task {
            do {
                try await silent.recordSample(for: p.id)
                let count = silent.phrases.first { $0.id == p.id }?.samples.count ?? 0
                message = count < Phrase.recommendedSamples
                    ? "Beispiel \(count) für „\(p.text)“ gespeichert – noch \(Phrase.recommendedSamples - count)×."
                    : "„\(p.text)“ ist angelernt."
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
            busyPhrase = nil
        }
    }

    private func test(freeOnly: Bool = false) {
        testing = true
        message = ""
        Task {
            do {
                let ready = await model.prepareFreeReading()
                if freeOnly && !ready {
                    message = freeMode == .german ? "Erst die Adresse des Lippenlesers eintragen." : "Freies Lippenlesen ist nicht bereit."
                    testing = false; return
                }
                let r = try await silent.read(phrases: freeOnly ? false : usePhrases)
                if let m = r.phrase, r.best == m.phrase.text {
                    message = "Erkannt (angelernt): „\(m.phrase.text)“ – Sicherheit \(Int(m.confidence * 100)) %"
                } else if let t = r.text, !t.isEmpty {
                    message = "Gelesen (frei): „\(t)“"
                } else {
                    message = "Nichts sicher erkannt. Lern den Satz nach oder stell die Erkennung großzügiger."
                }
                if !silent.lastDiagnosis.isEmpty { message += "\n" + silent.lastDiagnosis }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
            testing = false
        }
    }
}

/// Kamera-Vorschau beim Anlernen (damit man sieht, ob das Gesicht im Bild ist).
#if os(iOS)
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView { let v = PreviewView(); v.layer0.session = session; v.layer0.videoGravity = .resizeAspectFill; return v }
    func updateUIView(_ v: PreviewView, context: Context) {}
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layer0: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
#else
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: session); l.videoGravity = .resizeAspectFill
        v.layer = l
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
#endif
