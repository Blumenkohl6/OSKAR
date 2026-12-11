import Foundation
import CoreGraphics

/// Mundform eines Videobilds als kleiner Zahlenvektor.
///
/// Grundlage sind die Lippen-Landmarken der Gesichtserkennung (Vision), relativ zum Gesichtsrahmen –
/// dadurch unabhängig von Abstand zur Kamera und Bildauflösung.
public struct MouthFrame: Codable, Equatable, Sendable {
    /// Merkmale: Breite, Höhe außen, Höhe innen, Fläche innen, Fläche außen, Öffnungsverhältnis, Kieferlage.
    public var values: [Float]

    public init(values: [Float]) { self.values = values }

    public static let count = 7

    /// Gewichte, damit alle Merkmale ähnlich stark in den Vergleich eingehen.
    static let weights: [Float] = [3.0, 3.0, 4.0, 12.0, 4.0, 1.0, 2.0]

    /// Berechnet die Merkmale aus Lippenpunkten (normiert 0…1 im Gesichtsrahmen).
    public init?(outerLips: [CGPoint], innerLips: [CGPoint]) {
        guard outerLips.count >= 6, innerLips.count >= 4 else { return nil }
        let ox = outerLips.map { Float($0.x) }, oy = outerLips.map { Float($0.y) }
        let iy = innerLips.map { Float($0.y) }
        let width = (ox.max() ?? 0) - (ox.min() ?? 0)
        let hOuter = (oy.max() ?? 0) - (oy.min() ?? 0)
        let hInner = (iy.max() ?? 0) - (iy.min() ?? 0)
        let aInner = Self.area(innerLips)
        let aOuter = Self.area(outerLips)
        let ratio = width > 0.001 ? hInner / width : 0
        let jaw = oy.reduce(0, +) / Float(oy.count)
        values = [width, hOuter, hInner, aInner, aOuter, ratio, jaw]
    }

    /// Fläche eines Polygons (Gaußsche Trapezformel).
    static func area(_ p: [CGPoint]) -> Float {
        var s: CGFloat = 0
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return Float(abs(s) / 2)
    }

    /// Abweichung von einer Ruhelage, gewichtet.
    func relative(to rest: MouthFrame) -> MouthFrame {
        MouthFrame(values: zip(zip(values, rest.values), Self.weights).map { ($0.0 - $0.1) * $1 })
    }

    /// Bewegungsstärke gegenüber der Ruhelage (für Sprechbeginn/-ende und Pegelanzeige).
    func energy(relativeTo rest: MouthFrame) -> Float {
        relative(to: rest).values.reduce(0) { $0 + abs($1) }
    }

    /// Median mehrerer Bilder (robuste Ruhelage).
    static func median(_ frames: [MouthFrame]) -> MouthFrame? {
        guard let first = frames.first else { return nil }
        let n = first.values.count
        let values: [Float] = (0..<n).map { i in
            let col = frames.map { $0.values[i] }.sorted()
            return col[col.count / 2]
        }
        return MouthFrame(values: values)
    }
}

/// Eine lautlos gesprochene Äußerung: Folge von Mundformen relativ zur Ruhelage.
public struct Utterance: Codable, Equatable, Sendable {
    public var frames: [MouthFrame]
    /// Was das Lippenlese-Netz im Mundbild sieht (ein Vektor pro Bild) – deutlich trennschärfer als die Mundformen.
    /// Fehlt bei älteren Aufnahmen und ohne eingebautes Modell.
    public var visual: VisualTrack?
    public init(frames: [MouthFrame], visual: VisualTrack? = nil) { self.frames = frames; self.visual = visual }
    public var duration: Double { Double(frames.count) / 30 }
}

/// Merkmalsfolge aus dem Encoder des Lippenlese-Modells: `count` Vektoren mit je `dim` Werten,
/// auf Länge 1 normiert (Vergleich per Kosinus), platzsparend als Float16 gespeichert.
public struct VisualTrack: Codable, Equatable, Sendable {
    public var count: Int
    public var dim: Int
    public var data: Data

    public init(vectors: [Float], count: Int, dim: Int) {
        self.count = count
        self.dim = dim
        var out = [Float16](repeating: 0, count: count * dim)
        for i in 0..<count {
            var n: Float = 0
            for k in 0..<dim { n += vectors[i * dim + k] * vectors[i * dim + k] }
            let inv = n > 0 ? 1 / n.squareRoot() : 0
            for k in 0..<dim { out[i * dim + k] = Float16(vectors[i * dim + k] * inv) }
        }
        data = out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Alle Werte als Float (Zeile für Zeile).
    public var vectors: [Float] {
        data.withUnsafeBytes { raw in raw.bindMemory(to: Float16.self).map { Float($0) } }
    }

    /// Teilstück (Bilder `range`).
    func slice(_ range: Range<Int>) -> VisualTrack {
        let r = range.clamped(to: 0..<count)
        var t = self
        t.count = r.count
        t.data = data.subdata(in: (r.lowerBound * dim * 2)..<(r.upperBound * dim * 2))
        return t
    }
}
