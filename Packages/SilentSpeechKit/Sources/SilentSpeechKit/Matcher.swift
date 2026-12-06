import Foundation

/// Ein angelernter Satz mit seinen Beispielaufnahmen.
public struct Phrase: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var samples: [Utterance]
    /// Einzeln abschaltbar, ohne die Beispiele zu verlieren.
    public var isEnabled: Bool

    public init(id: UUID = UUID(), text: String, samples: [Utterance] = [], isEnabled: Bool = true) {
        self.id = id
        self.text = text
        self.samples = samples
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey { case id, text, samples, isEnabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        samples = try c.decodeIfPresent([Utterance].self, forKey: .samples) ?? []
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true // ältere Dateien
    }

    /// Ab so vielen Beispielen gilt ein Satz als angelernt.
    public static let recommendedSamples = 3
    public var isTrained: Bool { samples.count >= Self.recommendedSamples }
}

/// Ergebnis einer Erkennung.
public struct Match: Sendable, Equatable {
    public let phrase: Phrase
    /// Abstand zum besten Beispiel (kleiner = ähnlicher).
    public let distance: Float
    /// 0…1: wie deutlich der Gewinner vor dem Zweitbesten liegt.
    public let confidence: Float
}

/// Vergleicht Äußerungen per Dynamic Time Warping (gleicht unterschiedliches Sprechtempo aus).
public enum Matcher {

    /// DTW-Abstand zweier Folgen, normiert auf die Pfadlänge.
    public static func distance(_ a: Utterance, _ b: Utterance, band: Double = 0.4) -> Float {
        let n = a.frames.count, m = b.frames.count
        guard n > 0, m > 0 else { return .infinity }
        let w = max(Int(Double(max(n, m)) * band), abs(n - m) + 1) // Sakoe-Chiba-Band
        var prev = [Float](repeating: .infinity, count: m + 1)
        var cur = prev
        prev[0] = 0
        for i in 1...n {
            cur = [Float](repeating: .infinity, count: m + 1)
            let lo = max(1, i - w), hi = min(m, i + w)
            if lo <= hi {
                for j in lo...hi {
                    let d = frameDistance(a.frames[i - 1], b.frames[j - 1])
                    cur[j] = d + min(prev[j], cur[j - 1], prev[j - 1])
                }
            }
            prev = cur
        }
        return prev[m] / Float(n + m)
    }

    static func frameDistance(_ x: MouthFrame, _ y: MouthFrame) -> Float {
        var s: Float = 0
        for (a, b) in zip(x.values, y.values) { s += (a - b) * (a - b) }
        return s.squareRoot()
    }

    /// Typischer Abstand zwischen den Beispielen eines Satzes (wie stark er von Mal zu Mal schwankt).
    public static func spread(of phrase: Phrase) -> Float? {
        let s = phrase.samples
        guard s.count >= 2 else { return nil }
        var ds: [Float] = []
        for i in 0..<s.count { for j in (i + 1)..<s.count { ds.append(distance(s[i], s[j])) } }
        return ds.reduce(0, +) / Float(ds.count)
    }

    /// Diagnose: nächster Satz, sein Abstand und die geltende Grenze (auch wenn nichts akzeptiert wird).
    public static func nearest(_ u: Utterance, among phrases: [Phrase], strictness: Float = 1) -> (phrase: Phrase, distance: Float, limit: Float)? {
        let scored = phrases.compactMap { p -> (Phrase, Float)? in
            guard !p.samples.isEmpty else { return nil }
            return (p, p.samples.map { distance(u, $0) }.min() ?? .infinity)
        }.sorted { $0.1 < $1.1 }
        guard let best = scored.first else { return nil }
        return (best.0, best.1, limit(for: best.0, strictness: strictness))
    }

    static func limit(for p: Phrase, strictness: Float) -> Float {
        // Echte Wiederholungen schwanken stärker als die Beispiele untereinander → großzügig
        (spread(of: p).map { max($0 * 2.6, 0.12) } ?? 0.35) / strictness
    }

    /// Bester passender Satz – oder `nil`, wenn nichts eindeutig genug passt.
    /// - Parameter strictness: >1 strenger, <1 großzügiger.
    public static func classify(_ u: Utterance, among phrases: [Phrase], strictness: Float = 1) -> Match? {
        let scored: [(Phrase, Float)] = phrases.compactMap { p in
            guard !p.samples.isEmpty else { return nil }
            return (p, p.samples.map { distance(u, $0) }.min() ?? .infinity)
        }.sorted { $0.1 < $1.1 }
        guard let best = scored.first, best.1.isFinite else { return nil }
        // Schwelle: Schwankung des Satzes selbst, großzügig skaliert; ohne Vergleich ein fester Wert
        let limit = limit(for: best.0, strictness: strictness)
        guard best.1 <= limit else { return nil }
        let second = scored.dropFirst().first?.1 ?? (limit * 2)
        // Gewinner muss klar vor dem Zweiten liegen
        let ratio = best.1 / max(second, 0.0001)
        guard ratio <= 0.92 * (1 / strictness) || scored.count == 1 else { return nil }
        return Match(phrase: best.0, distance: best.1, confidence: max(0, min(1, 1 - ratio)))
    }
}
