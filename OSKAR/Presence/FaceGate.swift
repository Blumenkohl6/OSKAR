#if os(macOS)
import Foundation
import AVFoundation
import Vision
import CoreImage
import CoreML
import Observation

// MARK: - Gesichtsbild

/// Ein ausgerichtetes Gesichtsbild samt Kopfhaltung und Güte.
struct FaceShot: @unchecked Sendable {
    /// Augen waagerecht, fester Augenabstand, 224×224, graustufig mit abgedecktem Hintergrund (für Vision-Merkmale).
    let image: CGImage
    /// Auf 5 Punkte (Augen, Nasenspitze, Mundwinkel) ausgerichtet, 112×112, Farbe (für SFace).
    let aligned: CGImage?
    /// Grad. yaw < 0: Nase im Kamerabild nach links. pitch > 0: Blick nach unten.
    let yaw: Double, pitch: Double, roll: Double
    /// Vision-Aufnahmequalität 0…1 (Schärfe, Licht, Verdeckung).
    let quality: Float
    let faceCount: Int
    /// Gesichtsbreite relativ zur Bildbreite.
    let width: Double
    /// Mundbreite / Augenabstand (steigt beim Lächeln).
    let smile: Double
    /// Innere Lippenöffnung / Mundbreite (steigt beim Sprechen).
    let mouthOpen: Double
    /// Mittlere Helligkeit des Gesichts 0…1.
    let brightness: Double

    /// Kopfrichtung, wie man sie im Spiegelbild sieht (x nach rechts, y nach oben), in Grad.
    var mirroredDirection: CGPoint { CGPoint(x: -yaw, y: -pitch) }
    /// Wie weit der Kopf aus der Frontalansicht gedreht ist (Nicken zählt etwas stärker – man kann es weniger weit).
    var turn: Double { hypot(yaw, pitch * 1.4) }
}

enum FaceAnalyzer {
    /// Analysiert ein Kamerabild: größtes Gesicht, Haltung, Güte, Ausdruck – oder nil ohne Gesicht.
    static func analyze(_ pixels: CVPixelBuffer, context: CIContext) -> FaceShot? {
        let img = CIImage(cvPixelBuffer: pixels)
        let handler = VNImageRequestHandler(ciImage: img)
        let rects = VNDetectFaceRectanglesRequest()
        rects.revision = VNDetectFaceRectanglesRequestRevision3 // liefert yaw, pitch, roll
        try? handler.perform([rects])
        let all = rects.results ?? []
        guard let face = all.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }
        let marks = VNDetectFaceLandmarksRequest()
        marks.inputFaceObservations = [face]
        let quality = VNDetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = [face]
        try? handler.perform([marks, quality])
        guard let f = marks.results?.first, let lm = f.landmarks, let le = lm.leftEye, let re = lm.rightEye,
              let lips = lm.outerLips, let inner = lm.innerLips else { return nil }
        let size = img.extent.size
        func pts(_ r: VNFaceLandmarkRegion2D) -> [CGPoint] { r.pointsInImage(imageSize: size) }
        func center(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(max(1, p.count)), y: p.map(\.y).reduce(0, +) / CGFloat(max(1, p.count)))
        }
        var a = center(pts(le)), b = center(pts(re))
        if a.x > b.x { swap(&a, &b) }
        let eyeDist = hypot(b.x - a.x, b.y - a.y)
        guard eyeDist > 8 else { return nil }
        let outer = pts(lips), inn = pts(inner)
        let mouthW = (outer.map(\.x).max() ?? 0) - (outer.map(\.x).min() ?? 0)
        let innerH = (inn.map(\.y).max() ?? 0) - (inn.map(\.y).min() ?? 0)

        // Ausrichten: Augenmitte an feste Stelle, Augen waagerecht, Augenabstand = 36 % der Kantenlänge
        let side: CGFloat = 224
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let t = CGAffineTransform(translationX: -mid.x, y: -mid.y)
            .concatenating(CGAffineTransform(rotationAngle: -atan2(b.y - a.y, b.x - a.x)))
            .concatenating(CGAffineTransform(scaleX: side * 0.36 / eyeDist, y: side * 0.36 / eyeDist))
            .concatenating(CGAffineTransform(translationX: side / 2, y: side * 0.58))
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let aligned = img.transformed(by: t).cropped(to: rect)
        guard let cg = context.createCGImage(normalizedFace(aligned, rect: rect), from: rect) else { return nil }

        // SFace-Ausrichtung: Pupillen, Nasenspitze, Mundwinkel per Ähnlichkeitstransformation auf die Vorlage
        var ea = a, eb = b
        if let lp = lm.leftPupil.flatMap({ pts($0).first }), let rp = lm.rightPupil.flatMap({ pts($0).first }) {
            (ea, eb) = lp.x < rp.x ? (lp, rp) : (rp, lp)
        }
        var aligned112: CGImage?
        let eyeMid = CGPoint(x: (ea.x + eb.x) / 2, y: (ea.y + eb.y) / 2)
        if let crest = lm.noseCrest.map(pts),
           let nose = crest.max(by: { hypot($0.x - eyeMid.x, $0.y - eyeMid.y) < hypot($1.x - eyeMid.x, $1.y - eyeMid.y) }) {
            let axis = CGPoint(x: eb.x - ea.x, y: eb.y - ea.y)
            let along = { (p: CGPoint) in p.x * axis.x + p.y * axis.y }
            if let ml = outer.min(by: { along($0) < along($1) }), let mr = outer.max(by: { along($0) < along($1) }) {
                let t = similarity(from: [ea, eb, nose, ml, mr], to: sfaceTemplate)
                let r = CGRect(x: 0, y: 0, width: 112, height: 112)
                aligned112 = context.createCGImage(img.transformed(by: t).cropped(to: r), from: r)
            }
        }
        // Helligkeit: Mittelwert des Ausschnitts
        var px = [UInt8](repeating: 0, count: 4)
        if let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: aligned, kCIInputExtentKey: CIVector(cgRect: rect)])?.outputImage {
            context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        }
        let deg = { (n: NSNumber?) in (n?.doubleValue ?? 0) * 180 / .pi }
        return FaceShot(image: cg, aligned: aligned112, yaw: deg(face.yaw), pitch: deg(face.pitch), roll: deg(face.roll),
                        quality: quality.results?.first?.faceCaptureQuality ?? 0, faceCount: all.count,
                        width: face.boundingBox.width, smile: mouthW / eyeDist, mouthOpen: mouthW > 0 ? innerH / mouthW : 0,
                        brightness: (0.299 * Double(px[0]) + 0.587 * Double(px[1]) + 0.114 * Double(px[2])) / 255)
    }
}

extension FaceAnalyzer {
    /// Nur das Gesicht zählt: graustufig (Lichtfarbe egal), Hintergrund und Haare außen grau abgedeckt –
    /// sonst würden zwei Menschen vor derselben Wand und im selben Licht ähnlicher wirken, als sie sind.
    static func normalizedFace(_ face: CIImage, rect: CGRect) -> CIImage {
        let gray = face.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 1.1])
        // Ellipse um Augen, Nase, Mund, Kinn (Augen liegen bei 58 % Höhe)
        let mask = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: 0, y: 0), "inputRadius0": 0.82 * rect.width / 2, "inputRadius1": rect.width / 2,
            "inputColor0": CIColor.white, "inputColor1": CIColor.black,
        ])!.outputImage!
            .transformed(by: CGAffineTransform(scaleX: 0.78, y: 1).concatenating(CGAffineTransform(translationX: rect.midX, y: rect.height * 0.47)))
            .cropped(to: rect)
        let background = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: rect)
        return gray.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: mask])
    }
}

extension FaceAnalyzer {
    /// ArcFace/SFace-Vorlage (112×112): Augen, Nasenspitze, Mundwinkel – y nach oben (Core Image).
    static let sfaceTemplate: [CGPoint] = [(38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041)]
        .map { CGPoint(x: $0.0, y: 112 - $0.1) }

    /// Beste Ähnlichkeitstransformation (Drehen, gleichmäßig Skalieren, Verschieben) von `p` auf `q` – kleinste Quadrate.
    static func similarity(from p: [CGPoint], to q: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(p.count)
        let mp = CGPoint(x: p.map(\.x).reduce(0, +) / n, y: p.map(\.y).reduce(0, +) / n)
        let mq = CGPoint(x: q.map(\.x).reduce(0, +) / n, y: q.map(\.y).reduce(0, +) / n)
        var den: CGFloat = 0, sa: CGFloat = 0, sb: CGFloat = 0
        for (u, v) in zip(p, q) {
            let px = u.x - mp.x, py = u.y - mp.y, qx = v.x - mq.x, qy = v.y - mq.y
            den += px * px + py * py
            sa += px * qx + py * qy
            sb += px * qy - py * qx
        }
        guard den > 0 else { return .identity }
        let a = sa / den, b = sb / den
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: mq.x - (a * mp.x - b * mp.y), ty: mq.y - (b * mp.x + a * mp.y))
    }
}

// MARK: - Merkmale

/// Macht aus einem ausgerichteten Gesicht einen Merkmalsvektor (auf Länge 1 normiert, Vergleich per Abstand).
protocol FaceEmbedder: Sendable {
    /// Kennung – gespeicherte Vektoren eines anderen Verfahrens sind nicht vergleichbar.
    var id: String { get }
    func vector(_ shot: FaceShot) -> [Float]?
    /// Bis hier gilt ein Bild als dieselbe Person.
    var acceptBelow: Float { get }
    /// Ab hier gilt ein Bild sicher als jemand anderes.
    var rejectAbove: Float { get }
    /// So eindeutige Treffer werden mitgelernt.
    var learnBelow: Float { get }
}

/// Vision-Bildmerkmale auf dem abgedeckten Graustufen-Gesicht. Gemessen (5 Personen, ohne Hintergrund):
/// dieselbe Person meist ≤ 0,34 (selten bis 0,55), Fremde ≥ 0,43 – die Bereiche berühren sich,
/// daher streng eingestellt und nur in klarer Mehrheit über mehrere Bilder.
struct FeaturePrintEmbedder: FaceEmbedder {
    let id = "vision-featureprint-mask"
    let acceptBelow: Float = 0.36
    let rejectAbove: Float = 0.50
    let learnBelow: Float = 0.25

    func vector(_ shot: FaceShot) -> [Float]? {
        let r = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: shot.image).perform([r])
        guard let p = r.results?.first else { return nil }
        return Self.floats(p)
    }

    static func floats(_ p: VNFeaturePrintObservation) -> [Float] {
        let n = p.elementCount
        let v: [Float] = p.data.withUnsafeBytes { raw in
            p.elementType == .double ? raw.bindMemory(to: Double.self).prefix(n).map { Float($0) } : Array(raw.bindMemory(to: Float.self).prefix(n))
        }
        return normalized(v)
    }
}

/// SFace (OpenCV-Modellzoo, Apache-2.0): ein echtes Gesichtserkennungsmodell, darauf trainiert, Menschen zu
/// unterscheiden – unabhängig von Licht, Hintergrund und Ausdruck. 128 Merkmale; Abstand = euklidisch auf Länge 1
/// (OpenCV-Grenze „gleiche Person“: Kosinus 0,363 ≙ Abstand 1,13 – hier deutlich strenger).
final class SFaceEmbedder: FaceEmbedder, @unchecked Sendable {
    let id = "sface-2021dec"
    let acceptBelow: Float
    let rejectAbove: Float
    let learnBelow: Float
    private let model: MLModel
    private let lock = NSLock()

    init(url: URL, accept: Float = 0.95, reject: Float = 1.15, learn: Float = 0.75) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: cfg)
        acceptBelow = accept; rejectAbove = reject; learnBelow = learn
    }

    /// Sucht das kompilierte Modell im App-Bundle (oben oder im Unterordner „FaceID“).
    static func bundled() -> SFaceEmbedder? {
        let b = Bundle.main
        guard let url = b.url(forResource: "SFace", withExtension: "mlmodelc") ?? b.url(forResource: "SFace", withExtension: "mlmodelc", subdirectory: "FaceID") else { return nil }
        return try? SFaceEmbedder(url: url)
    }

    func vector(_ shot: FaceShot) -> [Float]? {
        guard let img = shot.aligned, let input = try? MLMultiArray(shape: [1, 3, 112, 112], dataType: .float32) else { return nil }
        // RGB, 0…255, Kanäle nacheinander (wie cv2.dnn.blobFromImage mit swapRB)
        var px = [UInt8](repeating: 0, count: 112 * 112 * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 112 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 112, height: 112))
            return true
        }
        guard drawn else { return nil }
        let plane = 112 * 112
        let dst = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
        for i in 0..<plane {
            dst[i] = Float(px[i * 4])
            dst[plane + i] = Float(px[i * 4 + 1])
            dst[2 * plane + i] = Float(px[i * 4 + 2])
        }
        lock.lock(); defer { lock.unlock() }
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["data": input])),
              let f = out.featureValue(for: "feature")?.multiArrayValue else { return nil }
        var v = [Float](repeating: 0, count: f.count)
        for i in 0..<f.count { v[i] = f[i].floatValue }
        return normalized(v)
    }
}

func normalized(_ v: [Float]) -> [Float] {
    let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
    return n > 0 ? v.map { $0 / n } : v
}

func faceDistance(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count else { return .infinity }
    var s: Float = 0
    for i in a.indices { let d = a[i] - b[i]; s += d * d }
    return s.squareRoot()
}

// MARK: - Vertraute Personen

struct FaceSample: Codable, Equatable {
    /// Merkmalsvektor (Float32).
    var data: Data
    /// -1 = frontal, 0…11 = Richtung im Ring, -2 = älteres/gelerntes Bild.
    var pose: Int
    /// ring, laecheln, sprechen, gelernt, alt
    var kind: String
    var quality: Float

    var vector: [Float] { data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
    init(vector: [Float], pose: Int, kind: String, quality: Float) {
        data = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        self.pose = pose; self.kind = kind; self.quality = quality
    }
}

/// Vertraute Person, die OSKAR am Gesicht wiedererkennt.
struct TrustedPerson: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var model: String?
    var samples: [FaceSample]?
    /// Ältere Version: archivierte Vision-Merkmale.
    var prints: [Data]?
    var trained = Date()

    var faceSamples: [FaceSample] { samples ?? [] }
    /// Blickwinkel, die abgedeckt sind (für die Anzeige).
    var coveredAngles: Int { Set(faceSamples.filter { $0.pose >= -1 }.map(\.pose)).count }
}

/// Wer sitzt am Mac? Erkennt angelernte vertraute Personen über die Kamera – nur auf diesem Mac.
///
/// Angelernt wird geführt wie bei Face ID (Ring aus Blickwinkeln, dann Lächeln und Sprechen). Geprüft wird über
/// mehrere Bilder: Nur wenn die klare Mehrheit passt, gilt die Person als erkannt; uneindeutig ist nie „erkannt“.
/// Mit einer normalen Kamera (ohne Tiefensensor) ist das ein Privatsphäre-Schutz, kein Sicherheitsschloss.
@MainActor
@Observable
final class FaceGate {
    static let shared = FaceGate()

    enum Verdict: Equatable {
        case trusted(String)
        /// sicher jemand anderes
        case stranger
        /// weder sicher erkannt noch sicher fremd
        case unsure
        case noFace
    }

    private(set) var people: [TrustedPerson] = []
    /// SFace, wenn das Modell da ist (Tools/faceid/convert.py), sonst Vision-Merkmale.
    @ObservationIgnored let embedder: any FaceEmbedder = SFaceEmbedder.bundled() ?? FeaturePrintEmbedder()
    static let maxSamples = 120

    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("trusted-faces.data")
    }

    private init() {
        SpotifyService.log("Gesichtserkennung: \(embedder.id)")
        guard let data = try? Data(contentsOf: Self.url), var list = try? JSONDecoder().decode([TrustedPerson].self, from: data) else { return }
        // Ältere Aufnahmen übernehmen (gleiche Merkmale, nur anders gespeichert)
        for i in list.indices where list[i].samples == nil {
            let old = (list[i].prints ?? []).compactMap {
                try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0)
            }
            list[i].samples = old.map { FaceSample(vector: FeaturePrintEmbedder.floats($0), pose: -2, kind: "alt", quality: 0) }
            list[i].model = "vision-featureprint" // ohne Maske → neu anlernen
            list[i].prints = nil
        }
        people = list
    }

    /// Personen, deren Aufnahmen zum aktuellen Verfahren passen.
    private var usable: [TrustedPerson] { people.filter { $0.model == embedder.id && $0.faceSamples.count >= 5 } }
    var isTrained: Bool { !usable.isEmpty }
    /// Wurde mit einem älteren Verfahren angelernt → neu anlernen.
    func needsRetraining(_ p: TrustedPerson) -> Bool { p.model != embedder.id || !p.faceSamples.contains { $0.kind == "ring" } }

    func remove(_ id: UUID) {
        people.removeAll { $0.id == id }
        save()
    }

    /// Speichert geführt aufgenommene Bilder. `into`: bestehende Person ergänzen (z. B. mit Brille, anderes Licht).
    /// - Returns: Anzahl gespeicherter Bilder und ggf. eine Warnung (ähnelt einer anderen Person zu stark).
    func store(_ shots: [(shot: FaceShot, pose: Int, kind: String)], name: String, into id: UUID?) async -> (Int, String?) {
        let e = embedder
        let samples: [FaceSample] = await Task.detached {
            shots.compactMap { s in e.vector(s.shot).map { FaceSample(vector: $0, pose: s.pose, kind: s.kind, quality: s.shot.quality) } }
        }.value
        guard !samples.isEmpty else { return (0, nil) }
        var warning: String?
        // Sieht die neue Person einer anderen vertrauten Person zu ähnlich? Dann würden beide verwechselt.
        for other in usable where other.id != id {
            let close = samples.filter { s in other.faceSamples.contains { faceDistance($0.vector, s.vector) < e.acceptBelow } }.count
            if close * 3 > samples.count { warning = "Achtung: ähnelt „\(other.name)“ stark – die beiden könnten verwechselt werden." }
        }
        if let id, let i = people.firstIndex(where: { $0.id == id }) {
            var all = needsRetraining(people[i]) ? [] : people[i].faceSamples
            all += samples
            people[i].samples = Array(all.suffix(Self.maxSamples))
            people[i].model = e.id
            people[i].trained = Date()
        } else {
            people.append(TrustedPerson(name: name, model: e.id, samples: samples))
        }
        save()
        return (samples.count, warning)
    }

    // MARK: Prüfen

    /// Schaut bis zu 4 s in die Kamera (bis 6 brauchbare Bilder) und entscheidet über die Mehrheit.
    func check() async -> Verdict {
        guard isTrained else { return .noFace }
        let shots = (try? await FaceFeed.collect(count: 6, timeout: 4) { s in
            s.faceCount >= 1 && s.width > 0.1 && s.quality >= 0.2 && abs(s.yaw) < 45 && abs(s.pitch) < 35
        }) ?? []
        guard shots.count >= 3 else { return .noFace }
        let e = embedder
        let known = usable.map { ($0.id, $0.name, $0.faceSamples.map(\.vector)) }
        let probes: [[Float]] = await Task.detached { shots.compactMap { e.vector($0) } }.value
        guard probes.count >= 3 else { return .noFace }

        // Für jede Person: pro Bild der Abstand zum nächsten gelernten Bild
        var best: (id: UUID, name: String, ds: [Float])?
        for (id, name, vectors) in known {
            let ds = probes.map { p in vectors.map { faceDistance(p, $0) }.min() ?? .infinity }
            if median(ds) < median(best?.ds ?? [.infinity]) { best = (id, name, ds) }
        }
        guard let best else { return .noFace }
        let n = best.ds.count, med = median(best.ds)
        let hits = best.ds.filter { $0 <= e.acceptBelow }.count
        let misses = best.ds.filter { $0 >= e.rejectAbove }.count
        let need = Int((Double(n) * 2 / 3).rounded(.up))
        SpotifyService.log(String(format: "Gesicht: %@ – Median %.2f, %d/%d Bilder passen (Grenze %.2f)", best.name, med, hits, n, e.acceptBelow))
        if hits >= need, med <= e.acceptBelow {
            learn(best.id, probes: probes, distances: best.ds)
            return .trusted(best.name)
        }
        if misses >= need, med >= e.rejectAbove { return .stranger }
        return .unsure
    }

    /// Alle Bilder eindeutig → das am wenigsten ähnliche (aber noch eindeutige) dazulernen: deckt neue Lichtverhältnisse ab.
    private func learn(_ id: UUID, probes: [[Float]], distances: [Float]) {
        guard distances.allSatisfy({ $0 <= embedder.learnBelow }),
              let (probe, d) = zip(probes, distances).max(by: { $0.1 < $1.1 }), d > 0.08,
              let i = people.firstIndex(where: { $0.id == id }) else { return }
        var s = people[i].faceSamples
        // Gelerntes ersetzt älteres Gelerntes zuerst, nie die geführten Aufnahmen
        if s.count >= Self.maxSamples, let old = s.firstIndex(where: { $0.kind == "gelernt" || $0.kind == "alt" }) { s.remove(at: old) }
        guard s.count < Self.maxSamples else { return }
        s.append(FaceSample(vector: probe, pose: -2, kind: "gelernt", quality: 0))
        people[i].samples = s
        save()
    }

    private func median(_ v: [Float]) -> Float {
        let s = v.sorted(); return s.isEmpty ? .infinity : s[s.count / 2]
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(people) else { return }
        try? data.write(to: Self.url, options: [.atomic, .completeFileProtection])
    }
}

enum FaceGateError: LocalizedError {
    case cameraDenied, noCamera
    var errorDescription: String? {
        switch self {
        case .cameraDenied: "Kein Zugriff auf die Kamera – bitte in den Systemeinstellungen erlauben."
        case .noCamera: "Keine Kamera gefunden."
        }
    }
}

// MARK: - Kamera

/// Liefert analysierte Gesichtsbilder aus der Kamera – laufend (Anlernen) oder als kurze Sammlung (Prüfen).
final class FaceFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "OSKAR.FaceFeed")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var configured = false
    private var frame = 0
    /// Wird für jedes analysierte Bild aufgerufen (auf einer Hintergrund-Warteschlange); nil = kein Gesicht.
    var onShot: ((FaceShot?) -> Void)?
    /// Jedes n-te Kamerabild auswerten.
    var every = 2

    static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { return }
        default: break
        }
        throw FaceGateError.cameraDenied
    }

    func start() throws {
        try configure()
        frame = 0
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
    }

    func stop() {
        queue.async {
            self.onShot = nil
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() throws {
        guard !configured else { return }
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { throw FaceGateError.noCamera }
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .medium
        if session.canAddInput(input) { session.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()
        configured = true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let cb = onShot, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frame += 1
        // Die ersten Bilder sind oft unterbelichtet (Kamera regelt noch)
        guard frame > 6, frame % every == 0 else { return }
        cb(FaceAnalyzer.analyze(pixels, context: context))
    }

    /// Sammelt bis zu `count` Bilder, die `accept` erfüllen, höchstens `timeout` Sekunden lang.
    static func collect(count: Int, timeout: Double, accept: @escaping @Sendable (FaceShot) -> Bool = { _ in true }) async throws -> [FaceShot] {
        try await authorize()
        let feed = FaceFeed()
        feed.every = 3
        try feed.start()
        return await withCheckedContinuation { cont in
            let lock = NSLock()
            var shots: [FaceShot] = [], done = false
            func finish() {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                feed.stop()
                cont.resume(returning: shots)
            }
            feed.onShot = { s in
                guard let s, accept(s) else { return }
                lock.lock(); shots.append(s); let full = shots.count >= count; lock.unlock()
                if full { finish() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish() }
        }
    }
}

/// Kurzer Blick: Ist ein Gesicht vor der Kamera? (für die Anwesenheit)
enum FaceCamera {
    static func faces(count: Int, timeout: Double) async -> Int {
        ((try? await FaceFeed.collect(count: count, timeout: timeout) { $0.width > 0.06 }) ?? []).count
    }
}
#endif
