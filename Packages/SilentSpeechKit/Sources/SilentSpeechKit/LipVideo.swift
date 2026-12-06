import Foundation
import CoreImage
import CoreGraphics
import CoreVideo

/// Gesichtsausschnitte einer Äußerung im Format, das Lippenlese-Modelle wie MultiVSR erwarten:
/// RGB, 96×96 Pixel, Mund mittig (vom Nasenansatz bis zum Kinn), ein Bild pro Videoframe.
public struct LipVideo: Sendable {
    public static let size = 96
    /// Rohdaten: `count` Bilder hintereinander, je 96×96×3 Byte (RGB).
    public var rgb: Data
    public var count: Int
    public var fps: Double

    public init(rgb: Data, count: Int, fps: Double) {
        self.rgb = rgb
        self.count = count
        self.fps = fps
    }

    public var duration: Double { Double(count) / fps }
}

/// Schneidet den Mundbereich aus einem Kamerabild – gleiche Geometrie wie die SyncNet-Vorverarbeitung von MultiVSR:
/// quadratischer Ausschnitt um das Gesicht (2,8 × halbe Gesichtsgröße, nach unten versetzt), davon die mittleren 60 %.
final class LipCropper {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var smoothed: CGRect?

    /// - Parameter faceBox: Gesichtsrahmen von Vision (normiert, Ursprung unten links).
    func crop(_ pixels: CVPixelBuffer, faceBox: CGRect) -> Data? {
        let w = CGFloat(CVPixelBufferGetWidth(pixels)), h = CGFloat(CVPixelBufferGetHeight(pixels))
        // In Pixel umrechnen (Ursprung oben links)
        let box = CGRect(x: faceBox.minX * w, y: (1 - faceBox.maxY) * h, width: faceBox.width * w, height: faceBox.height * h)
        let bs = max(box.width, box.height) / 2
        let mx = box.midX, my = box.midY
        var region = CGRect(x: mx - 0.84 * bs, y: my - 0.44 * bs, width: 1.68 * bs, height: 1.68 * bs)
        // Leicht glätten, damit der Ausschnitt nicht zittert
        if let s = smoothed {
            let k: CGFloat = 0.35
            region = CGRect(x: s.minX + (region.minX - s.minX) * k, y: s.minY + (region.minY - s.minY) * k,
                            width: s.width + (region.width - s.width) * k, height: s.height + (region.height - s.height) * k)
        }
        smoothed = region

        // CoreImage rechnet mit Ursprung unten links
        let ciRect = CGRect(x: region.minX, y: h - region.maxY, width: region.width, height: region.height)
        let scale = CGFloat(LipVideo.size) / region.width
        let image = CIImage(cvPixelBuffer: pixels)
            .clampedToExtent()
            .cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let n = LipVideo.size
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        context.render(image, toBitmap: &rgba, rowBytes: n * 4,
                       bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        var rgb = Data(count: n * n * 3)
        rgb.withUnsafeMutableBytes { dst in
            let d = dst.bindMemory(to: UInt8.self)
            for i in 0..<(n * n) {
                d[i * 3] = rgba[i * 4]; d[i * 3 + 1] = rgba[i * 4 + 1]; d[i * 3 + 2] = rgba[i * 4 + 2]
            }
        }
        return rgb
    }

    func reset() { smoothed = nil }
}

/// Spricht mit einem Lippenlese-Dienst (z. B. `Tools/lipserver/server.py` mit MultiVSR) und liefert freien Text.
public struct LipReadingServer: Sendable {
    public var url: URL
    public var language: String

    public init(url: URL, language: String = "de") {
        self.url = url
        self.language = language
    }

    public struct Reply: Decodable, Sendable { public let text: String; public let lang: String?; public let seconds: Double? }

    public func read(_ video: LipVideo, timeout: TimeInterval = 60) async throws -> Reply {
        var body = Data()
        var n = UInt32(video.count).littleEndian
        var fpsBits = Float32(video.fps).bitPattern.littleEndian
        body.append(Data(bytes: &n, count: 4))
        body.append(Data(bytes: &fpsBits, count: 4))
        body.append(video.rgb)
        var c = URLComponents(url: url.appendingPathComponent("read"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "lang", value: language)]
        var req = URLRequest(url: c.url!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "SilentSpeechKit", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Lippenleser antwortet nicht richtig: " + (String(data: data, encoding: .utf8) ?? "")])
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    /// Ist der Dienst erreichbar?
    public func isReachable() async -> Bool {
        var req = URLRequest(url: url.appendingPathComponent("health"), timeoutInterval: 3)
        req.httpMethod = "GET"
        guard let (_, r) = try? await URLSession.shared.data(for: req) else { return false }
        return (r as? HTTPURLResponse)?.statusCode == 200
    }
}
