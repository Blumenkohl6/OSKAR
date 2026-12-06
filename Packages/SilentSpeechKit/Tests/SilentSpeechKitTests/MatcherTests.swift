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
