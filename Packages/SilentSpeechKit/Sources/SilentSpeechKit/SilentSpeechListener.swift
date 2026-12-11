import Foundation
import AVFoundation
import Vision

public enum SilentSpeechError: LocalizedError, Equatable {
    case cameraDenied, noCamera, noFace, nothingSpoken

    public var errorDescription: String? {
        switch self {
        case .cameraDenied: "Kein Zugriff auf die Kamera – bitte in den Einstellungen erlauben."
        case .noCamera: "Keine Frontkamera gefunden."
        case .noFace: "Kein Gesicht erkannt – schau bitte in die Kamera."
        case .nothingSpoken: "Keine Mundbewegung erkannt."
        }
    }
}

/// Zustand beim Zuhören mit der Kamera.
public enum ListenState: Sendable, Equatable {
    case starting      // Kamera startet
    case calibrating   // Ruhelage des Mundes wird gemessen (Mund bitte geschlossen)
    case waiting       // bereit – warte auf Mundbewegung
    case speaking      // Bewegung erkannt, Aufnahme läuft
}

/// Liest eine lautlos gesprochene Äußerung über die Frontkamera.
///
/// Ablauf: Kamera an → ~½ s Ruhelage und Grundrauschen messen → warten, bis sich der Mund bewegt → aufnehmen,
/// bis er ~0,5 s still ist. Anfang und Ende hängen an der Bewegung, nicht an der Lage: wandert der Kopf, endet
/// die Aufnahme trotzdem. Ergebnis ist eine `Utterance`, die man anlernen (`Phrase.samples`) oder mit
/// `Matcher.classify` erkennen lassen kann. Alles läuft auf dem Gerät.
public final class SilentSpeechListener: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    /// Die Kamera-Sitzung, z. B. für eine Vorschau (`AVCaptureVideoPreviewLayer`).
    public let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "SilentSpeechKit.listener")
    private var configured = false
    #if os(iOS)
    private var rotation: AVCaptureDevice.RotationCoordinator?
    #endif

    // Zustand der laufenden Aufnahme (nur auf `queue`)
    /// Aufnahme: Mundformen (für angelernte Sätze) und Gesichtsausschnitte (für freies Lippenlesen).
    public struct Capture: Sendable {
        public let utterance: Utterance
        public let video: LipVideo
        /// Ausgerichtete Mundausschnitte für das englische Modell (nur mit `recordsMouth`).
        public let mouth: MouthClip?
    }

    private var continuation: CheckedContinuation<Capture, Error>?
    /// Gesichtsausschnitte mitschneiden (nur nötig, wenn ein Lippenlese-Dienst genutzt wird).
    public var recordsVideo = false
    /// Ausgerichtete Mundausschnitte mitschneiden (für `EnglishLipReader`).
    public var recordsMouth = false
    /// Längere Pausen zulassen (freie Sätze mit Pausen zwischen Wörtern).
    public var allowsLongPauses = false
    private let cropper = LipCropper()
    private let aligner = MouthAligner()
    private var recentMouths: [Data] = []
    private var mouths: [Data] = []
    private var recentCrops: [Data] = []
    private var crops: [Data] = []
    private var frameTimes: [Date] = []
    private var onState: ((ListenState) -> Void)?
    private var onLevel: ((Float) -> Void)?
    private var state: ListenState = .starting
    private var calibration: [MouthFrame] = []
    private var rest: MouthFrame?
    private var startThreshold: Float = 0.18
    /// Bewegung (geglättet) und ihr Grundrauschen – entscheidet über Anfang und Ende des Sprechens.
    private var motion: Float = 0
    private var motionThreshold: Float = 0.02
    private var calibrationMotion: [Float] = []
    private var lastWeighted: [[Float]] = []
    /// Kopfnicken/-schütteln abwarten (Bestätigung ohne Hände).
    private var nodContinuation: CheckedContinuation<Bool?, Never>?
    private var nodTrack: [(y: Float, yaw: Float)] = []
    private var nodDeadline = Date()
    private var recent: [MouthFrame] = []
    private var recorded: [MouthFrame] = []
    private var loud = 0
    private var quiet = 0
    private var lastFace = Date()
    private var started = Date()
    private var maxFrames = 180
    private var timeout: Double = 8

    public override init() { super.init() }

    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Nimmt eine Äußerung auf.
    /// - Parameters:
    ///   - timeout: so lange wird höchstens auf eine Mundbewegung gewartet (Sekunden).
    ///   - maxDuration: maximale Länge der Äußerung (Sekunden).
    public func listen(timeout: Double = 8, maxDuration: Double = 5,
                       onState: ((ListenState) -> Void)? = nil,
                       onLevel: ((Float) -> Void)? = nil) async throws -> Utterance {
        try await capture(timeout: timeout, maxDuration: maxDuration, onState: onState, onLevel: onLevel).utterance
    }

    /// Wie `listen`, liefert zusätzlich die Gesichtsausschnitte (wenn `recordsVideo` an ist).
    public func capture(timeout: Double = 8, maxDuration: Double = 8,
                        onState: ((ListenState) -> Void)? = nil,
                        onLevel: ((Float) -> Void)? = nil) async throws -> Capture {
        guard await Self.requestAccess() else { throw SilentSpeechError.cameraDenied }
        try configure()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.continuation?.resume(throwing: CancellationError())
                self.continuation = cont
                self.onState = onState
                self.onLevel = onLevel
                self.reset(timeout: timeout, maxDuration: maxDuration)
                self.setState(.starting)
                #if os(iOS)
                if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
                   let c = (self.session.outputs.first as? AVCaptureVideoDataOutput)?.connection(with: .video),
                   c.isVideoRotationAngleSupported(angle) {
                    c.videoRotationAngle = angle
                }
                #endif
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    /// Bricht eine laufende Aufnahme ab und schaltet die Kamera aus.
    public func cancel() {
        queue.async {
            self.finish(.failure(CancellationError()))
            self.finishNod(nil)
        }
    }

    /// Wartet auf Kopfnicken (`true`) oder Kopfschütteln (`false`); `nil` nach `timeout` oder ohne Gesicht.
    public func awaitNod(timeout: Double = 6) async -> Bool? {
        guard await Self.requestAccess(), (try? configure()) != nil else { return nil }
        return await withCheckedContinuation { cont in
            queue.async {
                self.nodContinuation?.resume(returning: nil)
                self.nodContinuation = cont
                self.nodTrack = []
                self.nodDeadline = Date().addingTimeInterval(timeout)
                if !self.session.isRunning { self.session.startRunning() }
                // falls die Kamera gar keine Bilder liefert
                self.queue.asyncAfter(deadline: .now() + timeout + 1) { if Date() > self.nodDeadline { self.finishNod(nil) } }
            }
        }
    }

    // MARK: Einrichtung

    private func configure() throws {
        guard !configured else { return }
        #if os(iOS)
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        #else
        let device = AVCaptureDevice.default(for: .video)
        #endif
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else { throw SilentSpeechError.noCamera }
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.vga640x480) ? .vga640x480 : .medium
        if session.canAddInput(input) { session.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()
        #if os(iOS)
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        #endif
        configured = true
    }

    // MARK: Auswertung (auf `queue`)

    private func reset(timeout: Double, maxDuration: Double) {
        calibration = []; rest = nil; recent = []; recorded = []
        recentCrops = []; crops = []; frameTimes = []; cropper.reset()
        recentMouths = []; mouths = []; aligner.reset()
        loud = 0; quiet = 0
        motion = 0; motionThreshold = 0.02; calibrationMotion = []; lastWeighted = []
        lastFace = Date(); started = Date()
        self.timeout = timeout
        maxFrames = Int(maxDuration * 30)
    }

    private func setState(_ s: ListenState) {
        state = s
        let cb = onState
        DispatchQueue.main.async { cb?(s) }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard continuation != nil || nodContinuation != nil, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        let face = (request.results ?? []).max { $0.boundingBox.width < $1.boundingBox.width }
        if nodContinuation != nil { processNod(face); return }
        let frame = face?.landmarks.flatMap { lm -> MouthFrame? in
            guard let o = lm.outerLips?.normalizedPoints, let i = lm.innerLips?.normalizedPoints else { return nil }
            return MouthFrame(outerLips: o, innerLips: i)
        }
        let crop = (recordsVideo && frame != nil) ? face.flatMap { cropper.crop(pixels, faceBox: $0.boundingBox) } : nil
        let mouth = (recordsMouth && frame != nil) ? face.flatMap { aligner.patch(pixels, face: $0) } : nil
        process(frame, crop: crop, mouth: mouth)
    }

    private func process(_ frame: MouthFrame?, crop: Data?, mouth: Data?) {
        let now = Date()
        guard let frame else {
            if now.timeIntervalSince(lastFace) > 2 { finish(.failure(SilentSpeechError.noFace)) }
            return
        }
        lastFace = now
        updateMotion(frame)

        // 1. Ruhelage und Grundrauschen der Bewegung messen (Mund still, ~½ s)
        if rest == nil {
            if state != .calibrating { setState(.calibrating) }
            calibration.append(frame)
            if calibration.count > 3 { calibrationMotion.append(motion) }
            if calibration.count >= 15, let r = MouthFrame.median(calibration) {
                rest = r
                let noise = calibration.map { $0.energy(relativeTo: r) }.reduce(0, +) / Float(calibration.count)
                startThreshold = max(0.18, noise * 3)
                let sorted = calibrationMotion.sorted()
                // Zittern der Gesichtserkennung als Grundpegel – nach oben begrenzt, falls beim Messen gesprochen wurde
                motionThreshold = min(0.05, max(0.015, sorted[sorted.count / 2] * 1.8))
                setState(.waiting)
            }
            return
        }
        guard let rest else { return }
        // Pegel aus der Bewegung, nicht aus der Lage – wandert der Kopf, bleibt er ruhig
        let level = min(1, motion / (motionThreshold * 5))
        let lv = onLevel
        DispatchQueue.main.async { lv?(level) }
        let rel = frame.relative(to: rest)

        switch state {
        case .waiting:
            recent.append(rel)
            if recent.count > 4 { recent.removeFirst() }
            if let crop {
                recentCrops.append(crop)
                if recentCrops.count > 10 { recentCrops.removeFirst() } // Vorlauf fürs Modell
            }
            if let mouth {
                recentMouths.append(mouth)
                if recentMouths.count > 8 { recentMouths.removeFirst() }
            }
            loud = motion > motionThreshold * 1.5 ? loud + 1 : 0
            if loud >= 3 {
                recorded = recent // etwas Vorlauf mitnehmen
                crops = recentCrops
                mouths = recentMouths
                frameTimes = [now]
                quiet = 0
                setState(.speaking)
            } else if now.timeIntervalSince(started) > timeout {
                finish(.failure(SilentSpeechError.nothingSpoken))
            }
        case .speaking:
            recorded.append(rel)
            if let crop { crops.append(crop) }
            if let mouth { mouths.append(mouth) }
            frameTimes.append(now)
            quiet = motion < motionThreshold ? quiet + 1 : 0
            // Freie Sätze haben Pausen zwischen Wörtern → mit freiem Lippenlesen länger warten
            if quiet >= (allowsLongPauses ? 24 : 15) || recorded.count >= maxFrames {
                let tail = max(0, quiet - 4)
                let trimmed = Array(recorded.dropLast(tail))
                if trimmed.count < 10 {
                    // zu kurz (Zucken) → weiter warten
                    recorded = []; recent = []; loud = 0; crops = []; mouths = []
                    setState(.waiting)
                } else {
                    // Gesichtsausschnitte samt etwas Nachlauf; Bildrate aus den echten Zeitstempeln
                    let span = max(0.1, (frameTimes.last ?? now).timeIntervalSince(frameTimes.first ?? now))
                    let fps = min(60, max(10, Double(max(1, frameTimes.count - 1)) / span))
                    var rgb = Data()
                    crops.forEach { rgb.append($0) }
                    let video = LipVideo(rgb: rgb, count: crops.count, fps: fps)
                    // Mundbilder ohne die stille Wartezeit am Ende
                    let keep = mouths.dropLast(min(tail, max(0, mouths.count - 10)))
                    var gray = Data()
                    keep.forEach { gray.append($0) }
                    let mouth = keep.isEmpty ? nil : MouthClip(gray: gray, count: keep.count, fps: fps)
                    finish(.success(Capture(utterance: Utterance(frames: trimmed), video: video, mouth: mouth)))
                }
            }
        default:
            break
        }
    }

    /// Geglättete Bewegung von Bild zu Bild (gewichtete Mundmerkmale, wie `Matcher.motion`).
    private func updateMotion(_ frame: MouthFrame) {
        lastWeighted.append(zip(frame.values, MouthFrame.weights).map { $0 * $1 })
        if lastWeighted.count > 4 { lastWeighted.removeFirst() }
        guard lastWeighted.count >= 2 else { return }
        func mean(_ f: ArraySlice<[Float]>) -> [Float] {
            f.first!.indices.map { d in f.reduce(0) { $0 + $1[d] } / Float(f.count) }
        }
        let n = lastWeighted.count
        let a = mean(lastWeighted[max(0, n - 3)..<n]), b = mean(lastWeighted[max(0, n - 4)..<(n - 1)])
        let v = zip(a, b).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
        motion = 0.6 * motion + 0.4 * v
    }

    // MARK: Nicken / Kopfschütteln

    private func processNod(_ face: VNFaceObservation?) {
        if Date() > nodDeadline { finishNod(nil); return }
        guard let face, let lm = face.landmarks, let le = lm.leftEye, let re = lm.rightEye, let nose = lm.nose else { return }
        func cx(_ r: VNFaceLandmarkRegion2D) -> Float {
            let p = r.normalizedPoints; return p.isEmpty ? 0 : Float(p.reduce(0) { $0 + $1.x }) / Float(p.count)
        }
        // Nicken: Gesicht wandert im Bild auf und ab (in Gesichtshöhen). Schütteln: Nase wandert zwischen den Augen.
        let eyes = [cx(le), cx(re)].sorted()
        let yaw = eyes[1] - eyes[0] > 0.01 ? (cx(nose) - eyes[0]) / (eyes[1] - eyes[0]) : 0.5
        let y = Float(face.boundingBox.midY / max(face.boundingBox.height, 0.01))
        nodTrack.append((y, yaw))
        if nodTrack.count > 45 { nodTrack.removeFirst() } // ~1,5 s
        guard nodTrack.count >= 12 else { return }
        let ys = nodTrack.map(\.y), ws = nodTrack.map(\.yaw)
        let yRange = (ys.max() ?? 0) - (ys.min() ?? 0), wRange = (ws.max() ?? 0) - (ws.min() ?? 0)
        // hin und zurück: Ausschlag liegt innen, Ende wieder nahe am Anfang
        func backAndForth(_ v: [Float], _ range: Float) -> Bool {
            guard let lo = v.min(), let hi = v.max(), let first = v.first, let last = v.last else { return false }
            let ext = abs(first - lo) > abs(first - hi) ? lo : hi
            let i = v.firstIndex(of: ext) ?? 0
            return i > 2 && i < v.count - 2 && abs(last - first) < range * 0.5
        }
        let nod = yRange > 0.09 && backAndForth(ys, yRange)
        let shake = wRange > 0.2 && backAndForth(ws, wRange)
        if nod || shake {
            #if DEBUG
            print("[SilentSpeech] Kopf: Nicken \(nod) (\(yRange)), Schütteln \(shake) (\(wRange))")
            #endif
            finishNod(nod && (!shake || yRange / 0.09 >= wRange / 0.2))
        }
    }

    private func finishNod(_ answer: Bool?) {
        guard let c = nodContinuation else { return }
        nodContinuation = nil
        nodTrack = []
        if continuation == nil, session.isRunning { session.stopRunning() }
        c.resume(returning: answer)
    }

    private func finish(_ result: Result<Capture, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        onState = nil
        onLevel = nil
        if nodContinuation == nil, session.isRunning { session.stopRunning() }
        c.resume(with: result)
    }
}
