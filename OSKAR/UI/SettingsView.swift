import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var apiKey = Keychain.get("anthropicKey")
    @State private var spotifyId = Keychain.get("spotifyClientId")
    @State private var name = Prefs.userName
    @State private var hasBirthday = Prefs.birthday != nil
    @State private var birthday = Prefs.birthday ?? Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!
    @State private var language = Prefs.language
    @State private var modelID = Prefs.model
    @State private var computerControl = Prefs.computerControl
    @State private var musicVisualizer = Prefs.musicVisualizer
    @State private var voiceID = Prefs.voiceID
    @State private var engine = Prefs.engine
    @State private var kitURL = Prefs.kitBaseURL
    @State private var kitKey = Keychain.get("kitToolboxKey")
    @State private var kitModel = Prefs.kitModel
    @State private var kitTools = Prefs.kitToolsEnabled
    @State private var kitModels: [String] = []
    @State private var kitMessage = ""
    @State private var spotifyLoggedIn = SpotifyAuth.shared.isLoggedIn
    @State private var spotifyMessage = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Modell", selection: $engine) {
                        ForEach(AIEngine.allCases) { Text($0.label).tag($0) }
                    }
                    let local = LocalModel.status
                    Label(local.reason, systemImage: local.available ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(local.available ? .green : .orange)
                } header: { Text("Gehirn") } footer: {
                    Text("Automatisch: zuerst Apple Intelligence auf dem Gerät (offline, kostenlos), dann KIT KI-Toolbox, dann Claude. Fällt eins aus, übernimmt das nächste.")
                }

                Section {
                    TextField("Basis-URL", text: $kitURL)
                        .autocorrectionDisabled()
                    SecureField("API-Key", text: $kitKey)
                    HStack {
                        TextField("Modell-ID, z. B. GPT-OSS:120b", text: $kitModel)
                            .autocorrectionDisabled()
                        Button("Laden") { loadKitModels() }
                    }
                    if !kitModels.isEmpty {
                        Picker("Verfügbare Modelle", selection: $kitModel) {
                            ForEach(kitModels, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Toggle("Werkzeuge nutzen (Function Calling)", isOn: $kitTools)
                    if !kitMessage.isEmpty { Text(kitMessage).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("KIT KI-Toolbox") } footer: {
                    Text("Nur im KIT-Netz oder per VPN erreichbar. Key: ki-toolbox.scc.kit.edu → Einstellungen → Konto → „Create API Key“. Werkzeuge abschalten, falls das gewählte Modell kein Function Calling kann.")
                }

                Section {
                    SecureField("sk-ant-…", text: $apiKey)
                    Picker("Modell", selection: $modelID) {
                        Text("Claude Opus 5.5 (empfohlen)").tag("claude-opus-5-5")
                        Text("Claude Sonnet 5.5 (schneller)").tag("claude-sonnet-5-5")
                        Text("Claude Haiku 5.5 (am schnellsten)").tag("claude-haiku-5-5")
                    }
                } header: { Text("Claude") } footer: {
                    Text("API-Key von platform.claude.com. Wird nur in der Keychain gespeichert.")
                }

                Section("Persönlich") {
                    TextField("Dein Name", text: $name)
                    Toggle("Geburtstag angeben", isOn: $hasBirthday)
                    if hasBirthday {
                        DatePicker("Geburtstag", selection: $birthday, displayedComponents: .date)
                    }
                    Picker("Sprache", selection: $language) {
                        Text("Deutsch").tag("de-DE")
                        Text("English").tag("en-US")
                    }
                }

                Section {
                    Picker("Stimme", selection: $voiceID) {
                        Text(ThorstenVoice.isAvailable && !language.hasPrefix("en") ? "Automatisch (Thorsten)" : "Automatisch (beste)").tag("")
                        if ThorstenVoice.isAvailable && !language.hasPrefix("en") {
                            Text("Thorsten · natürlich, offline").tag(SpeechOutput.thorstenID)
                        }
                        ForEach(SpeechOutput.voices(for: language), id: \.identifier) { v in
                            Text("\(v.name) · \(SpeechOutput.qualityLabel(v))").tag(v.identifier)
                        }
                    }
                    .onChange(of: voiceID) { _, id in Prefs.voiceID = id; testVoice() }
                    Text(SpeechOutput.voiceSummary())
                        .font(.footnote.monospaced())
                    Button("Stimme testen") { testVoice() }
                    if SpeechOutput.onlyBasicVoices(for: language) && !SpeechOutput.useThorsten(for: language) {
                        Label("Nur einfache Stimmen installiert – lade eine bessere (kostenlos), siehe unten.",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } header: { Text("Stimme") } footer: {
                    Text(Self.voiceHelp)
                }

                Section {
                    TextField("Client-ID", text: $spotifyId)
                        .autocorrectionDisabled()
                    if spotifyLoggedIn {
                        Label("Mit Spotify verbunden – Autoplay aktiv", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Von Spotify abmelden", role: .destructive) {
                            SpotifyAuth.shared.logout(); spotifyLoggedIn = false
                        }
                    } else {
                        Button("Bei Spotify anmelden") { spotifyLogin() }
                            .disabled(spotifyId.isEmpty)
                    }
                    if !spotifyMessage.isEmpty { Text(spotifyMessage).font(.footnote).foregroundStyle(.secondary) }
                    Toggle("Schwarm bewegt sich zur Song-Stimmung", isOn: $musicVisualizer)
                } header: { Text("Spotify") } footer: {
                    Text("Für automatisches Abspielen (Spotify Premium): auf developer.spotify.com eine App anlegen, als Redirect-URI \(SpotifyAuth.redirectURI) eintragen, „Web API“ aktivieren, Client-ID hier einfügen und anmelden. Für die Song-Stimmung fragt OSKAR das eingestellte Modell einmal pro Song nach Titel und Interpret.")
                }

                #if os(macOS)
                Section {
                    Toggle("OSKAR darf den Mac bedienen", isOn: $computerControl)
                    Button("Berechtigungen anfragen") { MacControl.requestPermissions() }
                } header: { Text("Computersteuerung") } footer: {
                    Text("Erlaubt Screenshots, Mausklicks, Tastatureingaben und AppleScript. Benötigt „Bildschirmaufnahme“ und „Bedienungshilfen“.")
                }
                #endif

                Section {
                    Button("Neues Gespräch", role: .destructive) { model.newConversation() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Einstellungen")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { save(); dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private func save() {
        Keychain.set("anthropicKey", apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set("spotifyClientId", spotifyId.trimmingCharacters(in: .whitespacesAndNewlines))
        Prefs.userName = name
        Prefs.birthday = hasBirthday ? birthday : nil
        Prefs.language = language
        Prefs.model = modelID
        Prefs.computerControl = computerControl
        Prefs.musicVisualizer = musicVisualizer
        Prefs.engine = engine
        Prefs.kitBaseURL = kitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set("kitToolboxKey", kitKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Prefs.kitModel = kitModel.trimmingCharacters(in: .whitespacesAndNewlines)
        Prefs.kitToolsEnabled = kitTools
    }

    private func testVoice() {
        Task { await SpeechOutput.shared.speak(language.hasPrefix("en")
            ? "Hi, I'm OSKAR. Ready when you are."
            : "Hallo, ich bin OSKAR. Bereit, wenn du es bist.") }
    }

    #if os(macOS)
    private static let voiceHelp = "Bessere Stimmen kostenlos laden: Systemeinstellungen → Bedienungshilfen → Gesprochene Inhalte → Systemstimme → Stimmen verwalten → Deutsch → z. B. „Anna (Premium)“, „Helena (Erweitert)“ oder „Martin (Erweitert)“. Danach OSKAR neu öffnen."
    #else
    private static let voiceHelp = "Bessere Stimmen kostenlos laden: Einstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen → Deutsch → z. B. „Anna (Premium)“, „Helena (Erweitert)“ oder „Martin (Erweitert)“. Danach OSKAR neu öffnen."
    #endif

    private func spotifyLogin() {
        Keychain.set("spotifyClientId", spotifyId.trimmingCharacters(in: .whitespacesAndNewlines))
        spotifyMessage = ""
        Task {
            do {
                try await SpotifyAuth.shared.login()
                spotifyLoggedIn = true
            } catch {
                spotifyMessage = error.localizedDescription
            }
        }
    }

    private func loadKitModels() {
        kitMessage = "Lade Modelle …"
        Task {
            do {
                kitModels = try await KitToolboxAgent.availableModels(baseURL: kitURL, key: kitKey)
                kitMessage = kitModels.isEmpty ? "Keine Modelle gefunden." : "\(kitModels.count) Modelle gefunden."
                if kitModel.isEmpty, let first = kitModels.first { kitModel = first }
            } catch {
                kitMessage = "Nicht erreichbar – KIT-Netz oder VPN aktiv?"
            }
        }
    }
}
