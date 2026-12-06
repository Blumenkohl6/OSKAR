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
/// Ablauf: Kamera an → ~⅓ s Ruhelage messen → warten, bis sich der Mund bewegt → aufnehmen, bis er
/// ~0,5 s still ist. Ergebnis ist eine `Utterance`, die man anlernen (`Phrase.samples`) oder mit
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
        queue.async { self.finish(.failure(CancellationError())) }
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
        guard continuation != nil, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        let face = (request.results ?? []).max { $0.boundingBox.width < $1.boundingBox.width }
        let frame = face?.landmarks.flatMap { lm -> MouthFrame? in
            guard let o = lm.outerLips?.normalizedPoints, let i = lm.innerLips?.normalizedPoints else { return nil }
            return MouthFrame(outerLips: o, innerLips: i)
        }
        let crop = (recordsVideo && frame != nil) ? face.flatMap { cropper.crop(pixels, faceBox: $0.boundingBox) } : nil
        let mouth = (recordsMouth && frame != nil) ? face.flatMap { aligner.patch(pixels, face: $0) } : nil
        process(frame, crop: crop, mouth: mouth)
    }

    private var recordsFreeText: Bool { recordsVideo || recordsMouth }

    private func process(_ frame: MouthFrame?, crop: Data?, mouth: Data?) {
        let now = Date()
        guard let frame else {
            if now.timeIntervalSince(lastFace) > 2 { finish(.failure(SilentSpeechError.noFace)) }
            return
        }
        lastFace = now

        // 1. Ruhelage messen
        if rest == nil {
            if state != .calibrating { setState(.calibrating) }
            calibration.append(frame)
            if calibration.count >= 10, let r = MouthFrame.median(calibration) {
                rest = r
                let noise = calibration.map { $0.energy(relativeTo: r) }.reduce(0, +) / Float(calibration.count)
                startThreshold = max(0.18, noise * 3)
                setState(.waiting)
            }
            return
        }
        guard let rest else { return }
        let energy = frame.energy(relativeTo: rest)
        let level = min(1, energy / (startThreshold * 3))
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
                if recentMouths.count > 10 { recentMouths.removeFirst() }
            }
            loud = energy > startThreshold ? loud + 1 : 0
            if loud >= 2 {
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
            quiet = energy < startThreshold * 0.6 ? quiet + 1 : 0
            // Freie Sätze haben Pausen zwischen Wörtern → mit Lippenlese-Dienst länger warten
            if quiet >= (recordsFreeText ? 24 : 15) || recorded.count >= maxFrames {
                let trimmed = Array(recorded.dropLast(max(0, quiet - 3)))
                if trimmed.count < 8 {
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
                    var gray = Data()
                    mouths.forEach { gray.append($0) }
                    let mouth = mouths.isEmpty ? nil : MouthClip(gray: gray, count: mouths.count, fps: fps)
                    finish(.success(Capture(utterance: Utterance(frames: trimmed), video: video, mouth: mouth)))
                }
            }
        default:
            break
        }
    }

    private func finish(_ result: Result<Capture, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        onState = nil
        onLevel = nil
        if session.isRunning { session.stopRunning() }
        c.resume(with: result)
    }
}
