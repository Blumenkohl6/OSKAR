#if os(macOS)
import SwiftUI
import AppKit

/// Einstellungen → Rewind: an/aus, Pause, Ausnahmen, Ton-Rückblick, Speicher – und die Zeitleiste.
struct RewindView: View {
    @State private var recorder = RewindRecorder.shared
    @State private var audio = AudioRewind.shared
    @State private var on = Prefs.rewindOn
    @State private var interval = Prefs.rewindInterval
    @State private var days = Prefs.rewindDays
    @State private var apps = Prefs.rewindExcludedApps
    @State private var words = Prefs.rewindExcludedWords.joined(separator: ", ")
    @State private var audioOn = Prefs.rewindAudio
    @State private var usage: (bytes: Int64, frames: Int) = (0, 0)
    @State private var confirmDelete = false
    @State private var screenAllowed = CGPreflightScreenCaptureAccess()

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    RewindTimelineView()
                } label: {
                    Label("Zeitleiste und Suche", systemImage: "clock.arrow.circlepath")
                }
                .disabled(usage.frames == 0)
            }
            Section {
                Toggle("Rewind", isOn: $on)
                    .onChange(of: on) { _, v in Prefs.rewindOn = v; v ? recorder.restart() : recorder.stop() }
                if on {
                    Text(recorder.status).font(.caption).foregroundStyle(.secondary)
                    if !screenAllowed {
                        Button("Bildschirmaufnahme erlauben …") { CGRequestScreenCaptureAccess(); screenAllowed = CGPreflightScreenCaptureAccess() }
                    }
                    HStack {
                        if recorder.isPaused {
                            Button("Weiter aufnehmen") { recorder.resume() }
                        } else {
                            Button("15 min pausieren") { recorder.pause(minutes: 15) }
                            Button("1 Stunde pausieren") { recorder.pause(minutes: 60) }
                        }
                    }
                    Stepper("Alle \(interval) Sekunden", value: $interval, in: 10...120, step: 5)
                        .onChange(of: interval) { _, v in Prefs.rewindInterval = v; recorder.restart() }
                    Picker("Aufheben", selection: $days) {
                        ForEach([1, 3, 7, 14, 30], id: \.self) { Text($0 == 1 ? "1 Tag" : "\($0) Tage").tag($0) }
                    }
                    .onChange(of: days) { _, v in Prefs.rewindDays = v; Task.detached { RewindStore.shared.prune(days: v) } }
                }
                LabeledContent("Belegt", value: "\(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)) · \(usage.frames) Momente")
                Button("Alles löschen …", role: .destructive) { confirmDelete = true }
                    .disabled(usage.frames == 0)
            } footer: {
                Text("OSKAR macht alle paar Sekunden ein Bildschirmfoto, erkennt den Text darauf und merkt sich App, Fenster und Datei – nur wenn sich etwas geändert hat und du am Mac bist. Alles bleibt auf diesem Mac: Text in einer lokalen Datenbank, Bilder verschlüsselt (Schlüssel im Schlüsselbund). Frag einfach: „Wo war das PDF mit der Rechnung Müller?“ oder „Was hatte ich gestern um 15 Uhr offen?“.")
            }

            Section {
                ForEach(apps, id: \.self) { id in
                    HStack {
                        Text(Self.appName(id))
                        Spacer()
                        Button { apps.removeAll { $0 == id }; Prefs.rewindExcludedApps = apps } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Menu("App hinzufügen") {
                    ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !apps.contains($0.bundleIdentifier ?? "") }
                        .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }, id: \.processIdentifier) { a in
                        Button(a.localizedName ?? a.bundleIdentifier ?? "?") {
                            if let id = a.bundleIdentifier { apps.append(id); Prefs.rewindExcludedApps = apps }
                        }
                    }
                }
                TextField("Wörter im Fenstertitel", text: $words, axis: .vertical)
                    .onSubmit(saveWords)
                    .onChange(of: words) { _, _ in saveWords() }
            } header: { Text("Nie aufnehmen") } footer: {
                Text("Diese Apps werden nie aufgenommen – auch nicht, wenn ihr Fenster im Hintergrund sichtbar ist. Steht eins der Wörter im Fenstertitel (kommagetrennt), pausiert die Aufnahme. Passwortfelder werden immer übersprungen.")
            }

            Section {
                Toggle("Letzte 60 Sekunden Ton behalten", isOn: $audioOn)
                    .onChange(of: audioOn) { _, v in Prefs.rewindAudio = v; v ? audio.start() : audio.stop() }
                if !audio.problem.isEmpty { Text(audio.problem).font(.caption).foregroundStyle(.orange) }
            } header: { Text("Ton-Rückblick") } footer: {
                Text("Für „Was hat sie gerade über den Termin gesagt?“: Das Mikrofon hält nur die letzten 60 Sekunden im Arbeitsspeicher – nichts wird gespeichert, Älteres wird laufend überschrieben. In Text umgewandelt wird nur, wenn du fragst, auf dem Gerät. Solange es an ist, zeigt macOS den orangen Mikrofon-Punkt. Wichtig: Gespräche anderer ohne deren Einverständnis aufzunehmen ist in Deutschland strafbar (§ 201 StGB) – nur einschalten, wenn alle Beteiligten Bescheid wissen und einverstanden sind.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Rewind")
        .task {
            usage = await Task.detached { RewindStore.shared.usage() }.value
            screenAllowed = CGPreflightScreenCaptureAccess()
        }
        .confirmationDialog("Alle Rewind-Aufnahmen löschen?", isPresented: $confirmDelete) {
            Button("Alles löschen", role: .destructive) {
                RewindStore.shared.deleteAll()
                usage = (0, 0)
            }
        } message: { Text("Bildschirmfotos, erkannter Text und Zeitleiste werden endgültig gelöscht.") }
    }

    private func saveWords() {
        Prefs.rewindExcludedWords = words.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func appName(_ bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

/// Zurückspulen: Tag wählen, mit dem Regler durch die Momente fahren oder suchen.
struct RewindTimelineView: View {
    @State private var day = Date()
    @State private var frames: [RewindFrame] = []
    @State private var index = 0.0
    @State private var image: CGImage?
    @State private var query = ""
    @State private var hits: [RewindHit] = []
    @State private var loadTask: Task<Void, Never>?
    @State private var jumpTo: Int64?

    private var current: RewindFrame? { frames.isEmpty ? nil : frames[min(frames.count - 1, Int(index))] }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                DatePicker("Tag", selection: $day, in: ...Date(), displayedComponents: .date).labelsHidden().fixedSize()
                TextField("Suchen, z. B. Rechnung Müller", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                if !hits.isEmpty { Button("Zurück zur Zeitleiste") { hits = []; query = "" } }
            }
            if !hits.isEmpty {
                List(hits, id: \.frame.id) { h in
                    Button { jump(to: h.frame) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Self.stamp(h.frame.time)) · \(h.frame.app)\(h.frame.title.isEmpty ? "" : " – \(h.frame.title)")").font(.callout.weight(.medium)).lineLimit(1)
                            Text(h.snippet.replacingOccurrences(of: "\n", with: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else if let f = current {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25))
                    if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Text(Self.stamp(f.time)).font(.title3.monospacedDigit().weight(.semibold))
                    Text("\(f.app)\(f.title.isEmpty ? "" : " – \(f.title)")").lineLimit(1)
                    Spacer()
                    if !f.document.isEmpty {
                        Button("Datei zeigen") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.document)]) }
                    }
                }
                Slider(value: $index, in: 0...Double(max(1, frames.count - 1)), step: 1)
                    .onChange(of: index) { _, _ in loadImage() }
                HStack {
                    Button { index = max(0, index - 1) } label: { Image(systemName: "backward.frame") }.keyboardShortcut(.leftArrow, modifiers: [])
                    Spacer()
                    Text("\(Int(index) + 1) von \(frames.count)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { index = min(Double(frames.count - 1), index + 1) } label: { Image(systemName: "forward.frame") }.keyboardShortcut(.rightArrow, modifiers: [])
                }
            } else {
                ContentUnavailableView("Keine Aufnahmen an diesem Tag", systemImage: "clock.arrow.circlepath")
            }
        }
        .padding()
        .navigationTitle("Zeitleiste")
        .onAppear(perform: loadDay)
        .onChange(of: day) { _, _ in loadDay() }
    }

    private func loadDay() {
        frames = RewindStore.shared.frames(on: day)
        if let id = jumpTo, let i = frames.firstIndex(where: { $0.id == id }) { index = Double(i) } else { index = Double(max(0, frames.count - 1)) }
        jumpTo = nil
        loadImage()
    }

    private func loadImage() {
        guard let f = current else { image = nil; return }
        loadTask?.cancel()
        loadTask = Task {
            let img = await Task.detached { RewindStore.shared.image(f) }.value
            if !Task.isCancelled { image = img }
        }
    }

    private func search() {
        let q = query
        hits = q.trimmingCharacters(in: .whitespaces).isEmpty ? [] : RewindStore.shared.search(q, limit: 30)
    }

    private func jump(to f: RewindFrame) {
        hits = []
        jumpTo = f.id
        if Calendar.current.isDate(day, inSameDayAs: f.time) { loadDay() } else { day = f.time } // onChange lädt den Tag
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "de_DE")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm:ss" : "EEE d.M. HH:mm"
        return f.string(from: d)
    }
}
#endif
