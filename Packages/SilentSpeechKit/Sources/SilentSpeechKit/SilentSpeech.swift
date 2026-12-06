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
        didSet { listener.recordsVideo = server != nil }
    }

    /// Freies englisches Lippenlesen auf dem Gerät (hat Vorrang vor `server`).
    public var englishReader: EnglishLipReader? {
        didSet { listener.recordsMouth = englishReader != nil }
    }

    /// Ist freies Lippenlesen (Gerät oder Dienst) eingerichtet?
    public var readsFreeText: Bool { englishReader != nil || server != nil }

    /// Ergebnis von `read()`: angelernter Satz und/oder frei gelesener Text.
    public struct Reading: Sendable {
        public let phrase: Match?
        public let text: String?
        /// Was ausgeführt werden soll: angelernter Satz hat Vorrang, sonst der freie Text.
        public var best: String? {
            if let phrase, phrase.confidence >= 0.25 || text?.isEmpty != false { return phrase.phrase.text }
            if let text, !text.isEmpty { return text }
            return phrase?.phrase.text
        }
    }
    private let store: PhraseStore

    public init(store: PhraseStore = PhraseStore()) {
        self.store = store
        self.phrases = store.load()
    }

    /// Angelernte und eingeschaltete Sätze – nur diese werden erkannt.
    public var trainedPhrases: [Phrase] { phrases.filter { !$0.samples.isEmpty && $0.isEnabled } }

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
        let u = try await capture()
        guard let i = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[i].samples.append(u)
        if phrases[i].samples.count > 6 { phrases[i].samples.removeFirst() } // die neuesten behalten
        save()
    }

    /// Hört einmal zu und liefert den erkannten Satz – oder `nil`, wenn nichts sicher passt.
    public func recognize() async throws -> Match? {
        let u = try await capture()
        return Matcher.classify(u, among: trainedPhrases, strictness: strictness)
    }

    /// Hört einmal zu: prüft angelernte Sätze und fragt – falls eingerichtet – den Lippenlese-Dienst nach freiem Text.
    /// - Parameter phrases: angelernte Sätze prüfen (Standard: `usesPhrases`); `false` = nur freies Lippenlesen.
    public func read(phrases: Bool? = nil) async throws -> Reading {
        defer { state = nil; level = 0 }
        let usePhrases = phrases ?? usesPhrases
        let cap = try await listener.capture(onState: { [weak self] s in self?.state = s },
                                             onLevel: { [weak self] l in self?.level = l })
        let match = usePhrases ? Matcher.classify(cap.utterance, among: trainedPhrases, strictness: strictness) : nil
        if usePhrases, let n = Matcher.nearest(cap.utterance, among: trainedPhrases, strictness: strictness) {
            lastDiagnosis = String(format: "Nächster Satz „%@“: Abstand %.2f, Grenze %.2f", n.phrase.text, n.distance, n.limit)
        } else {
            lastDiagnosis = ""
        }
        // Sicherer angelernter Satz → kein Server nötig (schneller)
        if let match, match.confidence >= 0.4 { return Reading(phrase: match, text: nil) }
        var text: String?
        if let reader = englishReader, let clip = cap.mouth, clip.count >= 10 {
            text = try? await reader.read(clip)
        } else if let server, cap.video.count >= 10 {
            text = try? await server.read(cap.video).text
        }
        return Reading(phrase: match, text: text)
    }

    public func cancel() { listener.cancel() }

    private func capture() async throws -> Utterance {
        defer { state = nil; level = 0 }
        return try await listener.listen(onState: { [weak self] s in self?.state = s },
                                         onLevel: { [weak self] l in self?.level = l })
    }

    private func save() { try? store.save(phrases) }
}
