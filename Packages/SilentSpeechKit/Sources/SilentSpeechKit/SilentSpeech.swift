import Foundation
import Observation

/// Einstiegspunkt der Bibliothek: angelernte Sätze verwalten, Beispiele aufnehmen, lautlos Gesprochenes erkennen.
///
/// ```swift
/// let silent = SilentSpeech()
/// let p = silent.addPhrase("Nächster Song")
/// try await silent.recordSample(for: p.id)   // 3× wiederholen
/// if let match = try await silent.recognize() { print(match.phrase.text) }
/// ```
@Observable
@MainActor
public final class SilentSpeech {
    public private(set) var phrases: [Phrase]
    /// Aktueller Zustand während Aufnahme/Erkennung (für die Oberfläche).
    public private(set) var state: ListenState?
    /// Bewegungsstärke 0…1 während der Aufnahme.
    public private(set) var level: Float = 0
    /// >1 strenger (weniger Fehlerkennungen), <1 großzügiger.
    public var strictness: Float = 1
    /// Angelernte Sätze berücksichtigen (aus = nur freies Lippenlesen über den Dienst).
    public var usesPhrases = true
    /// Diagnose der letzten Erkennung (z. B. „nächster Satz … Abstand … Grenze …“).
    public private(set) var lastDiagnosis = ""

    public let listener = SilentSpeechListener()
    /// Optionaler Lippenlese-Dienst für freien Text (alles, was nicht angelernt ist).
    public var server: LipReadingServer? {
        didSet { updateListener() }
    }

    /// Freies englisches Lippenlesen auf dem Gerät (hat Vorrang vor `server`).
    public var englishReader: EnglishLipReader? {
        didSet { updateListener() }
    }

    /// Lippenlese-Netz als Merkmalsgeber für angelernte Sätze – macht die Erkennung deutlich trennschärfer.
    /// Funktioniert für jede Sprache (verglichen werden Mundbewegungen, nicht Wörter).
    public var encoder: EnglishLipReader? {
        didSet { updateListener() }
    }

    private func updateListener() {
        listener.recordsVideo = server != nil
        listener.recordsMouth = englishReader != nil || encoder != nil
        listener.allowsLongPauses = readsFreeText
    }

    /// Ist freies Lippenlesen (Gerät oder Dienst) eingerichtet?
    public var readsFreeText: Bool { englishReader != nil || server != nil }

    /// Ergebnis von `read()`: angelernter Satz und/oder frei gelesener Text.
    public struct Reading: Sendable {
        public let phrase: Match?
        public let text: String?
        /// Was ausgeführt werden soll: angelernter Satz hat Vorrang, sonst der freie Text.
        public var best: String? {
            if let phrase { return phrase.phrase.text }
            if let text, !text.isEmpty { return text }
            return nil
        }
        /// Eindeutig erkannter angelernter Satz → ohne Rückfrage ausführen.
        /// Knappe Treffer und frei gelesener Text werden erst bestätigt (Nicken).
        public var isCertain: Bool { phrase?.isCertain == true }
    }
    private let store: PhraseStore

    public init(store: PhraseStore = PhraseStore()) {
        self.store = store
        self.phrases = store.load()
    }

    /// Angelernte und eingeschaltete Sätze – nur diese werden erkannt.
    public var trainedPhrases: [Phrase] { phrases.filter { !$0.samples.isEmpty && $0.isEnabled } }

    /// Sätze, die mit dem Lippenlese-Netz neu angelernt werden sollten (ältere Beispiele ohne Netz-Merkmale).
    /// Solange einer fehlt, vergleicht OSKAR alle Sätze nur über die Mundform.
    public var needsRetraining: [Phrase] {
        guard encoder != nil else { return [] }
        return trainedPhrases.filter { p in p.samples.filter { $0.visual != nil }.count < 2 }
    }

    /// Selbsttest der angelernten Sätze: Welche sind zuverlässig, welche sehen sich zu ähnlich?
    public func check() async -> [PhraseCheck] {
        let p = trainedPhrases
        return await Task.detached(priority: .userInitiated) { Matcher.check(p) }.value
    }

    public func setEnabled(_ id: UUID, _ on: Bool) {
        guard let i = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[i].isEnabled = on
        save()
    }

    // MARK: Sätze

    @discardableResult
    public func addPhrase(_ text: String) -> Phrase {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = phrases.first(where: { $0.text.caseInsensitiveCompare(t) == .orderedSame }) { return existing }
        let p = Phrase(text: t)
        phrases.append(p)
        save()
        return p
    }

    public func removePhrase(_ id: UUID) {
        phrases.removeAll { $0.id == id }
        save()
    }

    public func clearSamples(_ id: UUID) {
        guard let i = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[i].samples = []
        save()
    }

    // MARK: Aufnehmen und Erkennen

    /// Nimmt ein Beispiel für einen Satz auf (lautlos sprechen, wenn bereit).
    public func recordSample(for id: UUID) async throws {
        defer { state = nil; level = 0 }
        let cap = try await listener.capture(onState: { [weak self] s in self?.state = s },
                                             onLevel: { [weak self] l in self?.level = l })
        let u = await withVisual(cap)
        guard let i = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[i].samples.append(u)
        // Sobald genug Beispiele mit Netz-Merkmalen da sind, die alten ohne verwerfen
        if phrases[i].samples.filter({ $0.visual != nil }).count >= Phrase.recommendedSamples {
            phrases[i].samples.removeAll { $0.visual == nil }
        }
        if phrases[i].samples.count > 6 { phrases[i].samples.removeFirst() } // die neuesten behalten
        save()
    }

    /// Ergänzt die Aufnahme um die Netz-Merkmale (wenn das Modell geladen ist).
    private func withVisual(_ cap: SilentSpeechListener.Capture) async -> Utterance {
        var u = cap.utterance
        if let encoder, let clip = cap.mouth, clip.count >= 10 {
            let t = Date()
            u.visual = try? await encoder.embed(clip)
            #if DEBUG
            print("[SilentSpeech] Netz-Merkmale: \(u.visual?.count ?? 0) Bilder in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
            #endif
        }
        return u
    }

    /// Hört einmal zu und liefert den erkannten Satz – oder `nil`, wenn nichts sicher passt.
    public func recognize() async throws -> Match? {
        try await read(phrases: true).phrase
    }

    /// Hört einmal zu: prüft angelernte Sätze und fragt – falls eingerichtet – den Lippenlese-Dienst nach freiem Text.
    /// - Parameter phrases: angelernte Sätze prüfen (Standard: `usesPhrases`); `false` = nur freies Lippenlesen.
    public func read(phrases: Bool? = nil) async throws -> Reading {
        defer { state = nil; level = 0 }
        let usePhrases = phrases ?? usesPhrases
        let cap = try await listener.capture(onState: { [weak self] s in self?.state = s },
                                             onLevel: { [weak self] l in self?.level = l })
        let u = usePhrases ? await withVisual(cap) : cap.utterance
        let match = usePhrases ? Matcher.classify(u, among: trainedPhrases, strictness: strictness) : nil
        if usePhrases, let n = Matcher.nearest(u, among: trainedPhrases, strictness: strictness) {
            lastDiagnosis = String(format: "Nächster Satz „%@“: Abstand %.3f, Grenze %.3f (%@)", n.phrase.text, n.distance, n.limit,
                                   Matcher.kind(for: u, among: trainedPhrases) == .visual ? "Lippenlese-Netz" : "Mundform")
        } else {
            lastDiagnosis = ""
        }
        #if DEBUG
        print("[SilentSpeech] \(lastDiagnosis) → \(match.map { "\($0.phrase.text) sicher=\($0.isCertain)" } ?? "nichts")")
        #endif
        // Angelernter Satz (auch knapp → wird bestätigt) → kein freies Lesen nötig (schneller, und Deutsch
        // über das englische Modell wäre ohnehin Unsinn)
        if let match { return Reading(phrase: match, text: nil) }
        var text: String?
        if let reader = englishReader, let clip = cap.mouth, clip.count >= 10 {
            text = try? await reader.read(clip)
        } else if let server, cap.video.count >= 10 {
            text = try? await server.read(cap.video).text
        }
        return Reading(phrase: match, text: text)
    }

    public func cancel() { listener.cancel() }

    private func save() { try? store.save(phrases) }
}
