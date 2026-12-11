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
    /// Eindeutig genug, um ohne Rückfrage ausgeführt zu werden. Sonst: nachfragen (Nicken).
    public let isCertain: Bool
}

/// Zuverlässigkeit eines Satzes im Selbsttest (jedes Beispiel gegen alle anderen).
public struct PhraseCheck: Sendable, Equatable {
    public let phrase: Phrase
    public let correct: Int
    public let total: Int
    /// Satz, mit dem er am ehesten verwechselt wird (wenn knapp oder falsch).
    public let confusedWith: String?
    public var isReliable: Bool { total > 0 && correct == total && confusedWith == nil }
}

/// Vergleicht Äußerungen per Dynamic Time Warping (gleicht unterschiedliches Sprechtempo aus).
///
/// Zwei Merkmalsarten: die Ausgabe des Lippenlese-Netzes (`visual`, trennscharf) und – für ältere Aufnahmen
/// oder ohne Modell – die Mundform aus den Lippenpunkten (`shape`). Verglichen wird immer nur Gleiches mit Gleichem.
public enum Matcher {

    enum Kind { case visual, shape }

    /// Netz-Merkmale, wenn die Äußerung sie hat und jeder Satz Beispiele damit – sonst Mundformen.
    static func kind(for u: Utterance, among phrases: [Phrase]) -> Kind {
        guard u.visual != nil, !phrases.isEmpty,
              phrases.allSatisfy({ $0.samples.contains { $0.visual != nil } }) else { return .shape }
        return .visual
    }

    static func samples(_ p: Phrase, _ k: Kind) -> [Utterance] {
        k == .visual ? p.samples.filter { $0.visual != nil } : p.samples
    }

    /// DTW-Abstand zweier Äußerungen (Netz-Merkmale, wenn beide sie haben).
    public static func distance(_ a: Utterance, _ b: Utterance, band: Double = 0.4) -> Float {
        distance(a, b, kind: a.visual != nil && b.visual != nil ? .visual : .shape, band: band)
    }

    static func distance(_ a: Utterance, _ b: Utterance, kind: Kind, band: Double = 0.4) -> Float {
        switch kind {
        case .visual:
            guard let va = a.visual, let vb = b.visual, va.dim == vb.dim else { return .infinity }
            let x = va.vectors, y = vb.vectors, d = va.dim
            return dtw(va.count, vb.count, band: band) { i, j in
                var dot: Float = 0
                x.withUnsafeBufferPointer { xp in y.withUnsafeBufferPointer { yp in
                    let xi = xp.baseAddress! + i * d, yj = yp.baseAddress! + j * d
                    for k in 0..<d { dot += xi[k] * yj[k] }
                } }
                return 1 - dot // Kosinus-Abstand (Vektoren sind normiert)
            }
        case .shape:
            let x = prepared(a), y = prepared(b)
            return dtw(x.count, y.count, band: band) { i, j in
                var s: Float = 0
                for (p, q) in zip(x[i], y[j]) { s += (p - q) * (p - q) }
                return s.squareRoot()
            }
        }
    }

    /// DTW mit Sakoe-Chiba-Band, normiert auf die Pfadlänge.
    static func dtw(_ n: Int, _ m: Int, band: Double, cost: (Int, Int) -> Float) -> Float {
        guard n > 0, m > 0 else { return .infinity }
        let w = max(Int(Double(max(n, m)) * band), abs(n - m) + 1)
        var prev = [Float](repeating: .infinity, count: m + 1)
        var cur = prev
        prev[0] = 0
        for i in 1...n {
            for j in 0...m { cur[j] = .infinity }
            let lo = max(1, i - w), hi = min(m, i + w)
            if lo <= hi {
                for j in lo...hi { cur[j] = cost(i - 1, j - 1) + min(prev[j], cur[j - 1], prev[j - 1]) }
            }
            swap(&prev, &cur)
        }
        return prev[m] / Float(n + m)
    }

    // MARK: Mundformen aufbereiten

    /// Gesprochener Teil, leicht geglättet und um die eigene Mitte verschoben – so stört es nicht,
    /// wenn Kopf oder Ruhelage während der Aufnahme wandern (früher der Hauptgrund für Verwechslungen).
    static func prepared(_ u: Utterance) -> [[Float]] {
        let raw = u.frames.map(\.values)
        let r = activeRange(raw)
        let part = Array(raw[r])
        guard !part.isEmpty else { return raw }
        // Glätten über 3 Bilder
        let smooth: [[Float]] = part.indices.map { i in
            let lo = max(0, i - 1), hi = min(part.count - 1, i + 1)
            return (0..<part[i].count).map { d in (lo...hi).reduce(0) { $0 + part[$1][d] } / Float(hi - lo + 1) }
        }
        let dims = smooth[0].count
        let mean = (0..<dims).map { d in smooth.reduce(0) { $0 + $1[d] } / Float(smooth.count) }
        return smooth.map { f in (0..<dims).map { f[$0] - mean[$0] } }
    }

    /// Bewegung pro Bild (geglättet) – Grundlage für Anfang und Ende des Sprechens.
    static func motion(_ frames: [[Float]]) -> [Float] {
        var out: [Float] = []
        var e: Float = 0
        for i in frames.indices {
            var v: Float = 0
            if i > 0 {
                let a = frames[max(0, i - 2)...i], b = frames[max(0, i - 3)...(i - 1)]
                let ma = mean(Array(a)), mb = mean(Array(b))
                for (p, q) in zip(ma, mb) { v += abs(p - q) }
            }
            e = 0.6 * e + 0.4 * v
            out.append(e)
        }
        return out
    }

    private static func mean(_ f: [[Float]]) -> [Float] {
        guard let first = f.first else { return [] }
        return first.indices.map { d in f.reduce(0) { $0 + $1[d] } / Float(f.count) }
    }

    /// Bereich vom ersten deutlichen Bewegen bis zur ersten halben Sekunde Stillstand (wie die Live-Erkennung).
    static func activeRange(_ frames: [[Float]], pad: Int = 3) -> Range<Int> {
        let n = frames.count
        guard n > 12 else { return 0..<n }
        let v = motion(frames)
        let sorted = v.dropFirst(2).sorted()
        let thr = max(0.015, sorted[sorted.count / 4] * 1.8) // Zittern der Erkennung als Grundpegel
        let start = (0..<(n - 2)).first { v[$0] > thr * 1.5 && v[$0 + 1] > thr * 1.5 && v[$0 + 2] > thr * 1.5 } ?? 0
        var quiet = 0, end = n
        for i in start..<n {
            quiet = v[i] < thr ? quiet + 1 : 0
            if quiet >= 15 { end = i - quiet + 1; break }
        }
        let lo = max(0, start - pad), hi = min(n, end + pad)
        return hi - lo >= 8 ? lo..<hi : 0..<n
    }

    // MARK: Entscheiden

    /// Typischer Abstand zwischen den Beispielen eines Satzes (wie stark er von Mal zu Mal schwankt).
    public static func spread(of phrase: Phrase) -> Float? {
        spread(samples(phrase, phrase.samples.allSatisfy { $0.visual != nil } ? .visual : .shape),
               kind: phrase.samples.allSatisfy { $0.visual != nil } ? .visual : .shape)
    }

    static func spread(_ s: [Utterance], kind: Kind) -> Float? {
        guard s.count >= 2 else { return nil }
        var ds: [Float] = []
        for i in 0..<s.count { for j in (i + 1)..<s.count { ds.append(distance(s[i], s[j], kind: kind)) } }
        return ds.reduce(0, +) / Float(ds.count)
    }

    static func limit(for p: Phrase, kind: Kind, strictness: Float) -> Float {
        // Echte Wiederholungen schwanken stärker als die Beispiele untereinander → großzügig
        let fallback: Float = kind == .visual ? 0.45 : 0.35
        let floor: Float = kind == .visual ? 0.08 : 0.12
        return (spread(samples(p, kind), kind: kind).map { max($0 * 2.6, floor) } ?? fallback) / strictness
    }

    /// Diagnose: nächster Satz, sein Abstand und die geltende Grenze (auch wenn nichts akzeptiert wird).
    public static func nearest(_ u: Utterance, among phrases: [Phrase], strictness: Float = 1) -> (phrase: Phrase, distance: Float, limit: Float)? {
        let k = kind(for: u, among: phrases)
        guard let best = ranked(u, among: phrases, kind: k).first else { return nil }
        return (best.0, best.1, limit(for: best.0, kind: k, strictness: strictness))
    }

    static func ranked(_ u: Utterance, among phrases: [Phrase], kind: Kind) -> [(Phrase, Float)] {
        phrases.compactMap { p -> (Phrase, Float)? in
            let s = samples(p, kind)
            guard !s.isEmpty else { return nil }
            return (p, s.map { distance(u, $0, kind: kind) }.min() ?? .infinity)
        }.sorted { $0.1 < $1.1 }
    }

    /// Bester passender Satz – oder `nil`, wenn nichts plausibel passt.
    /// `isCertain` sagt, ob er eindeutig genug ist, um ohne Rückfrage ausgeführt zu werden.
    /// - Parameter strictness: >1 strenger, <1 großzügiger.
    public static func classify(_ u: Utterance, among phrases: [Phrase], strictness: Float = 1) -> Match? {
        let k = kind(for: u, among: phrases)
        let scored = ranked(u, among: phrases, kind: k)
        guard let best = scored.first, best.1.isFinite else { return nil }
        let limit = limit(for: best.0, kind: k, strictness: strictness)
        // Etwas über der Grenze: nur mit Rückfrage
        guard best.1 <= limit * 1.3 else { return nil }
        let second = scored.dropFirst().first?.1 ?? (limit * 2)
        // Gewinner muss vor dem Zweiten liegen
        let ratio = best.1 / max(second, 0.0001)
        guard ratio <= 0.95 || scored.count == 1 else { return nil }
        // Großzügig verschiebt nur die Grenze, nicht die Rückfrage bei knappen Treffern
        let certain = best.1 <= limit && (ratio <= min(0.8, 0.8 / strictness) || scored.count == 1)
        return Match(phrase: best.0, distance: best.1, confidence: max(0, min(1, 1 - ratio)), isCertain: certain)
    }

    /// Selbsttest: jedes Beispiel wird gegen alle übrigen erkannt. Zeigt, welche Sätze sich zu ähnlich sehen.
    public static func check(_ phrases: [Phrase]) -> [PhraseCheck] {
        let trained = phrases.filter { $0.samples.count >= 2 }
        let visual = trained.allSatisfy { p in p.samples.filter { $0.visual != nil }.count >= 2 }
        let k: Kind = visual ? .visual : .shape
        return trained.map { p in
            var correct = 0, total = 0
            var rival: [String: Int] = [:]
            for (i, u) in samples(p, k).enumerated() {
                var others = trained.map { q -> Phrase in
                    var q = q
                    if q.id == p.id { var s = samples(q, k); s.remove(at: i); q.samples = s } else { q.samples = samples(q, k) }
                    return q
                }
                others.removeAll { $0.samples.isEmpty }
                let r = ranked(u, among: others, kind: k)
                total += 1
                guard let top = r.first else { continue }
                if top.0.id == p.id {
                    correct += 1
                    // knapp? (Zweiter weniger als 25 % weiter weg)
                    if let second = r.dropFirst().first, top.1 / max(second.1, 0.0001) > 0.8 { rival[second.0.text, default: 0] += 1 }
                } else {
                    rival[top.0.text, default: 0] += 1
                }
            }
            return PhraseCheck(phrase: p, correct: correct, total: total, confusedWith: rival.max { $0.value < $1.value }?.key)
        }
    }
}
