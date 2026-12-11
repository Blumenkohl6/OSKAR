import SwiftUI

/// Einstellungen → Morning Briefing: was im Briefing vorkommt und welche Musik danach läuft.
struct BriefingSettingsView: View {
    @AppStorage("brief.music") private var music = BriefingMusic.auto.rawValue
    @AppStorage("brief.musicQuery") private var musicQuery = ""
    @AppStorage("brief.musicKind") private var musicKind = SpotifyService.PlayKind.track.rawValue
    @AppStorage("brief.format") private var format = BriefingFormat.classic.rawValue
    @State private var musicTest = ""
    private var isRadio: Bool { format == BriefingFormat.radio.rawValue }
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        Form {
            Section {
                Picker("Form", selection: $format) {
                    ForEach(BriefingFormat.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Format") } footer: {
                Text(isRadio
                     ? "Wie im Radio: Zuerst startet der Song, nach ein paar Sekunden spricht OSKAR das Briefing über die gedämpfte Musik, danach läuft der Song normal weiter."
                     : "Erst das Briefing, danach der Song.")
            }

            Section {
                ForEach(BriefingPart.allCases) { part in
                    PartToggle(part: part, glow: glow)
                }
            } header: { Text("Im Briefing") } footer: {
                Text("Abgewähltes bekommt das Modell gar nicht erst zu sehen – es kann also auch nicht darüber reden.")
            }

            Section {
                Picker("Musik danach", selection: $music) {
                    ForEach(BriefingMusic.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if music == BriefingMusic.fixed.rawValue {
                    Picker("Art", selection: $musicKind) {
                        Text("Song").tag(SpotifyService.PlayKind.track.rawValue)
                        Text("Playlist").tag(SpotifyService.PlayKind.playlist.rawValue)
                    }
                    .pickerStyle(.segmented)
                    TextField(musicKind == "playlist" ? "Playlist-Name oder Spotify-Link" : "Titel und Künstler oder Spotify-Link",
                              text: $musicQuery)
                        .autocorrectionDisabled()
                    Button {
                        musicTest = "Starte …"
                        Task {
                            musicTest = await SpotifyService.play(query: musicQuery,
                                                                 kind: SpotifyService.PlayKind(rawValue: musicKind) ?? .track)
                        }
                    } label: { Label("Jetzt anspielen", systemImage: "play.circle") }
                    .disabled(musicQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: { Text("Musik") } footer: {
                switch BriefingMusic(rawValue: music) ?? .auto {
                case .auto: Text("OSKAR wählt jeden Morgen einen Song, der zu Anlass, Jahreszeit, Wetter und Tag passt.")
                case .fixed: Text(musicTest.isEmpty ? "Spielt jeden Morgen genau das. Spotify-Links (Teilen → Link kopieren) treffen immer exakt." : musicTest)
                case .none: Text("Nach dem Briefing bleibt es still.")
                }
            }

        }
        .formStyle(.grouped)
        .navigationTitle("Morning Briefing")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// Kurzfassung für die Zeile in den Einstellungen.
    static var summary: String {
        let on = BriefingPart.allCases.filter(Prefs.briefingIncludes).count
        let parts = on == BriefingPart.allCases.count ? "Alle Inhalte" : "\(on) von \(BriefingPart.allCases.count) Inhalten"
        return "\(Prefs.briefingFormat.label) · \(parts) · \(Prefs.briefingMusic.label)"
    }
}

/// Schalter für einen Briefing-Inhalt (eigener Speicherplatz pro Inhalt).
private struct PartToggle: View {
    let part: BriefingPart
    let glow: Color
    @AppStorage private var on: Bool

    init(part: BriefingPart, glow: Color) {
        self.part = part
        self.glow = glow
        _on = AppStorage(wrappedValue: Prefs.briefingIncludes(part), "brief.\(part.rawValue)")
    }

    var body: some View {
        Toggle(isOn: $on) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.title)
                    Text(part.detail).font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: part.symbol).foregroundStyle(glow) }
        }
    }
}

