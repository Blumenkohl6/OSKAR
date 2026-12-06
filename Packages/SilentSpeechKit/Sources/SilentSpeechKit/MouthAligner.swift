import Foundation
import CoreVideo
import Vision

/// Mundausschnitte einer Äußerung für Auto-AVSR: 88×88 Graustufen, ein Bild pro Videoframe.
public struct MouthClip: Sendable {
    public static let size = 88
    /// `count` Bilder hintereinander, je 88×88 Byte (Grauwert).
    public var gray: Data
    public var count: Int
    public var fps: Double

    public init(gray: Data, count: Int, fps: Double) {
        self.gray = gray
        self.count = count
        self.fps = fps
    }
}

/// Richtet das Gesicht wie die Auto-AVSR-Vorverarbeitung aus: Ähnlichkeitstransformation von
/// (Auge, Auge, Nase, Mund) auf ein Durchschnittsgesicht (256×256), dann 96×96 um den Mund, davon die mittleren 88×88.
final class MouthAligner {
    /// Augen, Nasenunterkante, Mundmitte des Durchschnittsgesichts (`20words_mean_face.npy`).
    private static let reference: [SIMD2<Double>] = [
        SIMD2(102.0739, 94.2723), SIMD2(156.3613, 93.5782),
        SIMD2(129.0037, 135.9034), SIMD2(129.3134, 157.8230),
    ]
    /// Letzte Landmarken – geglättet gegen Zittern (wie das Original mit einem Fenster von ±6 Bildern).
    private var history: [[SIMD2<Double>]] = []

    func reset() { history = [] }

    func patch(_ pixels: CVPixelBuffer, face: VNFaceObservation) -> Data? {
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        let size = CGSize(width: w, height: h)
        guard let lm = face.landmarks, let le = lm.leftEye, let re = lm.rightEye,
              let nose = lm.nose, let lips = lm.outerLips else { return nil }

        // Schwerpunkte in Bildpixeln (Ursprung oben links)
        func center(_ r: VNFaceLandmarkRegion2D) -> SIMD2<Double> {
            let pts = r.pointsInImage(imageSize: size)
            guard !pts.isEmpty else { return .zero }
            let sx = pts.reduce(0) { $0 + Double($1.x) }, sy = pts.reduce(0) { $0 + Double($1.y) }
            return SIMD2(sx / Double(pts.count), Double(h) - sy / Double(pts.count))
        }
        var eyes = [center(le), center(re)].sorted { $0.x < $1.x } // linkes Bild-Auge zuerst, wie die Referenz
        let points = [eyes.removeFirst(), eyes.removeFirst(), center(nose), center(lips)]

        history.append(points)
        if history.count > 7 { history.removeFirst() }
        var smooth = (0..<4).map { i in history.reduce(SIMD2<Double>.zero) { $0 + $1[i] } / Double(history.count) }
        // Position vom aktuellen Bild, Drehung/Größe geglättet
        let shift = points.reduce(.zero, +) / 4 - smooth.reduce(.zero, +) / 4
        smooth = smooth.map { $0 + shift }

        // Ähnlichkeitstransformation q = A·p + t (kleinste Quadrate)
        let ref = Self.reference
        let pm = smooth.reduce(.zero, +) / 4, qm = ref.reduce(.zero, +) / 4
        var a = 0.0, b = 0.0, n = 0.0
        for i in 0..<4 {
            let p = smooth[i] - pm, q = ref[i] - qm
            a += p.x * q.x + p.y * q.y
            b += p.x * q.y - p.y * q.x
            n += p.x * p.x + p.y * p.y
        }
        guard n > 1 else { return nil }
        let c = a / n, s = b / n                // s·cosθ, s·sinθ
        let t = qm - SIMD2(c * pm.x - s * pm.y, s * pm.x + c * pm.y)
        // Mundmitte im ausgerichteten Bild → Ausschnitt
        let mouth = smooth[3]
        let mc = SIMD2(c * mouth.x - s * mouth.y, s * mouth.x + c * mouth.y) + t
        let x0 = (mc.x - 48).rounded() + 4, y0 = (mc.y - 48).rounded() + 4
        // Umkehrung: p = A⁻¹(q − t)
        let det = c * c + s * s
        let ic = c / det, isn = s / det

        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let src = base.assumingMemoryBound(to: UInt8.self)
        @inline(__always) func gray(_ x: Int, _ y: Int) -> Double {
            guard x >= 0, y >= 0, x < w, y < h else { return 0 } // schwarzer Rand wie im Original
            let o = y * row + x * 4
            return 0.114 * Double(src[o]) + 0.587 * Double(src[o + 1]) + 0.299 * Double(src[o + 2])
        }

        let side = MouthClip.size
        var out = Data(count: side * side)
        out.withUnsafeMutableBytes { raw in
            let d = raw.bindMemory(to: UInt8.self)
            for v in 0..<side {
                for u in 0..<side {
                    let q = SIMD2(x0 + Double(u), y0 + Double(v)) - t
                    let px = ic * q.x + isn * q.y, py = -isn * q.x + ic * q.y
                    let fx = floor(px), fy = floor(py)
                    let ix = Int(fx), iy = Int(fy), dx = px - fx, dy = py - fy
                    let g = gray(ix, iy) * (1 - dx) * (1 - dy) + gray(ix + 1, iy) * dx * (1 - dy)
                          + gray(ix, iy + 1) * (1 - dx) * dy + gray(ix + 1, iy + 1) * dx * dy
                    d[v * side + u] = UInt8(max(0, min(255, g.rounded())))
                }
            }
        }
        return out
    }
}
