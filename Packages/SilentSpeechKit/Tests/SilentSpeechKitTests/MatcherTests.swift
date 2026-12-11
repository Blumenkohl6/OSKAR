import XCTest
import CoreGraphics
@testable import SilentSpeechKit

final class MatcherTests: XCTestCase {

    /// Künstliche Mundbewegung: Öffnung folgt einer Kurve, mit Tempo und etwas Rauschen.
    private func utterance(_ shape: (Float) -> Float, frames: Int, noise: Float = 0.01, seed: UInt64 = 1) -> Utterance {
        var rng = SeededRNG(seed: seed)
        return Utterance(frames: (0..<frames).map { i in
            let t = Float(i) / Float(frames - 1)
            let open = shape(t)
            func n() -> Float { Float.random(in: -noise...noise, using: &rng) }
            return MouthFrame(values: [open * 0.3 + n(), open + n(), open * 1.2 + n(), open * 0.5 + n(),
                                       open * 0.4 + n(), open * 0.6 + n(), open * 0.2 + n()])
        })
    }

    private let ah: (Float) -> Float = { sin($0 * .pi) }                      // einmal auf, zu
    private let papa: (Float) -> Float = { abs(sin($0 * .pi * 2)) }            // zweimal auf, zu
    private let oo: (Float) -> Float = { $0 < 0.5 ? $0 * 2 * 0.4 : (1 - $0) * 0.8 } // klein, rund

    func testSameWordDifferentTempoIsClose() {
        let a = utterance(ah, frames: 20, seed: 1)
        let b = utterance(ah, frames: 32, seed: 2)
        let c = utterance(papa, frames: 24, seed: 3)
        XCTAssertLessThan(Matcher.distance(a, b), Matcher.distance(a, c))
    }

    func testClassifyPicksRightPhrase() {
        let phrases = [
            Phrase(text: "Pause", samples: [utterance(ah, frames: 20, seed: 1), utterance(ah, frames: 24, seed: 2), utterance(ah, frames: 22, seed: 3)]),
            Phrase(text: "Nächster Song", samples: [utterance(papa, frames: 30, seed: 4), utterance(papa, frames: 34, seed: 5), utterance(papa, frames: 28, seed: 6)]),
            Phrase(text: "Wetter", samples: [utterance(oo, frames: 18, seed: 7), utterance(oo, frames: 22, seed: 8), utterance(oo, frames: 20, seed: 9)]),
        ]
        XCTAssertEqual(Matcher.classify(utterance(papa, frames: 31, seed: 10), among: phrases)?.phrase.text, "Nächster Song")
        XCTAssertEqual(Matcher.classify(utterance(ah, frames: 26, seed: 11), among: phrases)?.phrase.text, "Pause")
        XCTAssertEqual(Matcher.classify(utterance(oo, frames: 19, seed: 12), among: phrases)?.phrase.text, "Wetter")
    }

    func testUnknownMovementIsRejected() {
        let phrases = [
            Phrase(text: "Pause", samples: [utterance(ah, frames: 20, seed: 1), utterance(ah, frames: 24, seed: 2), utterance(ah, frames: 22, seed: 3)]),
        ]
        let weird = utterance({ $0 < 0.2 ? 1 : 0 }, frames: 40, seed: 13)
        XCTAssertNil(Matcher.classify(weird, among: phrases))
    }

    func testFeaturesFromLipPoints() {
        let outer = (0..<12).map { i -> CGPoint in let a = Double(i) / 12 * 2 * .pi; return CGPoint(x: 0.5 + 0.2 * cos(a), y: 0.25 + 0.08 * sin(a)) }
        let inner = (0..<8).map { i -> CGPoint in let a = Double(i) / 8 * 2 * .pi; return CGPoint(x: 0.5 + 0.15 * cos(a), y: 0.25 + 0.04 * sin(a)) }
        let f = MouthFrame(outerLips: outer, innerLips: inner)
        XCTAssertNotNil(f)
        XCTAssertEqual(f!.values.count, MouthFrame.count)
        XCTAssertEqual(f!.values[0], 0.4, accuracy: 0.01) // Breite
    }

    /// Kopf wandert (Versatz) und die Aufnahme hat stillen Nachlauf – darf die Erkennung nicht kippen.
    func testDriftAndTrailingStillnessAreIgnored() {
        func drifted(_ u: Utterance, offset: Float, still: Int) -> Utterance {
            var f = u.frames.map { MouthFrame(values: $0.values.map { $0 + offset }) }
            let last = f.last!
            f += (0..<still).map { i in MouthFrame(values: last.values.map { $0 + Float(i % 2) * 0.003 }) }
            return Utterance(frames: f)
        }
        let phrases = [
            Phrase(text: "Pause", samples: [utterance(ah, frames: 30, seed: 1), utterance(ah, frames: 34, seed: 2), utterance(ah, frames: 32, seed: 3)]),
            Phrase(text: "Nächster Song", samples: [utterance(papa, frames: 40, seed: 4), utterance(papa, frames: 44, seed: 5), utterance(papa, frames: 38, seed: 6)]),
        ]
        let q = drifted(utterance(papa, frames: 41, seed: 10), offset: 0.3, still: 90)
        XCTAssertEqual(Matcher.classify(q, among: phrases)?.phrase.text, "Nächster Song")
        XCTAssertLessThan(Matcher.activeRange(q.frames.map(\.values)).count, 70)
    }

    /// Netz-Merkmale haben Vorrang, sobald alle Sätze sie haben; der Selbsttest erkennt Verwechslungen.
    func testVisualFeaturesAndSelfCheck() {
        func track(_ base: [Float], count: Int, seed: UInt64) -> VisualTrack {
            var rng = SeededRNG(seed: seed)
            var v: [Float] = []
            for i in 0..<count { for k in 0..<base.count { v.append(base[k] * Float(1 + i % 3) + Float.random(in: -0.2...0.2, using: &rng)) } }
            return VisualTrack(vectors: v, count: count, dim: base.count)
        }
        let a: [Float] = [1, 0, 0, 0, 1, 0, 0, 0], b: [Float] = [0, 1, 0, 1, 0, 0, 1, 0]
        func u(_ base: [Float], _ seed: UInt64) -> Utterance {
            Utterance(frames: utterance(ah, frames: 20, seed: seed).frames, visual: track(base, count: 15, seed: seed))
        }
        let phrases = [Phrase(text: "A", samples: [u(a, 1), u(a, 2), u(a, 3)]), Phrase(text: "B", samples: [u(b, 4), u(b, 5), u(b, 6)])]
        XCTAssertEqual(Matcher.kind(for: u(b, 7), among: phrases), .visual)
        let m = Matcher.classify(u(b, 7), among: phrases)
        XCTAssertEqual(m?.phrase.text, "B")
        XCTAssertEqual(m?.isCertain, true)
        XCTAssertTrue(Matcher.check(phrases).allSatisfy(\.isReliable))
        // Gleiche Bewegung unter zwei Namen → Selbsttest meldet die Verwechslung
        let twins = [Phrase(text: "A", samples: [u(a, 1), u(a, 2), u(a, 3)]), Phrase(text: "A2", samples: [u(a, 4), u(a, 5), u(a, 6)])]
        XCTAssertFalse(Matcher.check(twins).allSatisfy(\.isReliable))
    }

    /// Messung auf echten Aufnahmen: `LIP_PHRASES=/pfad/phrases.json swift test --filter Real`
    func testRealPhrasesIfGiven() throws {
        guard let path = ProcessInfo.processInfo.environment["LIP_PHRASES"] else { throw XCTSkip("LIP_PHRASES nicht gesetzt") }
        let phrases = PhraseStore(url: URL(fileURLWithPath: path)).load().filter { !$0.samples.isEmpty }
        for c in Matcher.check(phrases) {
            print("CHECK \(c.phrase.text): \(c.correct)/\(c.total) netz=\(c.phrase.samples.filter { $0.visual != nil }.count) verwechselbar=\(c.confusedWith ?? "-")")
        }
    }

    func testStoreRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = PhraseStore(url: url)
        let p = [Phrase(text: "Test", samples: [utterance(ah, frames: 10)])]
        try store.save(p)
        XCTAssertEqual(store.load(), p)
    }
}

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
