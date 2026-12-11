#if os(macOS)
import SwiftUI
import AVFoundation

/// Geführtes Anlernen wie bei Face ID: gerade schauen, Kopf im Kreis bewegen (Ring füllt sich), lächeln, sprechen.
/// Zeigt laufend, wohin der Kopf noch muss, und nimmt nur gute Bilder (eine Person, scharf, hell genug, richtiger Abstand).
@MainActor
@Observable
final class FaceEnrollment: Identifiable {
    enum Phase: Equatable { case starting, front, ring, smile, talk, saving, done(String), failed(String) }

    static let sectors = 12
    /// Ab so viel Grad Drehung zählt ein Bild für den Ring.
    static let ringMin = 13.0, ringMax = 42.0

    var phase: Phase = .starting
    /// Aktuelle Kopfrichtung (Spiegelbild, Grad) – nil ohne Gesicht.
    var direction: CGPoint?
    var hint = ""
    var filled = Array(repeating: 0, count: sectors)
    var frontCount = 0
    var smileCount = 0
    var talkCount = 0
    /// Nächste fehlende Ringrichtung (Winkel im Bogenmaß, 0 = rechts, gegen den Uhrzeigersinn) für den Pfeil.
    var target: Double?

    @ObservationIgnored let feed = FaceFeed()
    @ObservationIgnored let name: String
    @ObservationIgnored let personID: UUID?
    @ObservationIgnored private var shots: [(shot: FaceShot, pose: Int, kind: String)] = []
    @ObservationIgnored private var lastTaken = Date.distantPast
    @ObservationIgnored private var baseSmile: [Double] = []
    @ObservationIgnored private var baseMouth: [Double] = []
    @ObservationIgnored private var started = Date()

    static let needFront = 4, perSector = 2, needSmile = 3, needTalk = 4

    init(name: String, personID: UUID?) { self.name = name; self.personID = personID }

    var ringProgress: Double { Double(filled.reduce(0) { $0 + min($1, Self.perSector) }) / Double(Self.sectors * Self.perSector) }
    var title: String {
        switch phase {
        case .starting: "Kamera startet …"
        case .front: "Schau gerade in die Kamera"
        case .ring: "Kopf langsam im Kreis bewegen"
        case .smile: "Jetzt lächeln"
        case .talk: "Sag etwas – z. B. zähl bis zehn"
        case .saving: "Speichere …"
        case .done: "Fertig"
        case .failed: "Abgebrochen"
        }
    }

    func start() {
        Task {
            do {
                try await FaceFeed.authorize()
                feed.every = 2
                feed.onShot = { [weak self] s in Task { @MainActor in self?.handle(s) } }
                try feed.start()
                started = Date()
                phase = .front
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { feed.stop() }

    /// Lächeln/Sprechen überspringen (z. B. wenn die Erkennung des Ausdrucks nicht klappt).
    func skip() {
        switch phase {
        case .smile: phase = .talk
        case .talk: finish()
        default: break
        }
    }

    private func handle(_ s: FaceShot?) {
        guard [.front, .ring, .smile, .talk].contains(phase) else { return }
        guard let s else { direction = nil; hint = "Kein Gesicht zu sehen – schau in die Kamera."; return }
        direction = s.mirroredDirection
        // Gütekontrolle: nur Bilder, die wirklich taugen
        if s.faceCount > 1 { hint = "Bitte nur eine Person ins Bild."; return }
        if s.width < 0.16 { hint = "Etwas näher an die Kamera."; return }
        if s.width > 0.62 { hint = "Etwas weiter weg."; return }
        if s.brightness < 0.16 { hint = "Zu dunkel – mehr Licht aufs Gesicht."; return }
        if abs(s.roll) > 25 { hint = "Kopf nicht zur Seite neigen."; return }
        let minQuality: Float = phase == .ring ? 0.12 : 0.2
        if s.quality < minQuality { hint = "Kurz stillhalten – das Bild ist unscharf."; return }
        let spaced = Date().timeIntervalSince(lastTaken) > 0.25

        switch phase {
        case .front:
            guard s.turn < 8 else { hint = "Gerade in die Kamera schauen."; return }
            hint = "Gut so – stillhalten."
            guard spaced else { return }
            take(s, pose: -1, kind: "frontal")
            baseSmile.append(s.smile); baseMouth.append(s.mouthOpen)
            frontCount += 1
            if frontCount >= Self.needFront { phase = .ring; hint = "" }
        case .ring:
            updateTarget()
            if s.turn > Self.ringMax { hint = "Nicht so weit drehen."; return }
            if s.turn >= Self.ringMin {
                let k = sector(of: s.mirroredDirection)
                if filled[k] < Self.perSector, spaced {
                    take(s, pose: k, kind: "ring")
                    filled[k] += 1
                }
            }
            hint = guidance()
            if filled.allSatisfy({ $0 >= Self.perSector }) { phase = .smile; hint = ""; target = nil }
            else if Date().timeIntervalSince(started) > 60, filled.filter({ $0 > 0 }).count >= Self.sectors * 3 / 4 {
                phase = .smile; hint = ""; target = nil // fast voll – reicht
            }
        case .smile:
            guard s.turn < 15 else { hint = "Wieder gerade in die Kamera schauen."; return }
            let base = median(baseSmile)
            guard s.smile > base * 1.1 else { hint = "Lächeln – ruhig breit."; return }
            hint = "Schön!"
            guard Date().timeIntervalSince(lastTaken) > 0.4 else { return }
            take(s, pose: -1, kind: "laecheln")
            smileCount += 1
            if smileCount >= Self.needSmile { phase = .talk; hint = "" }
        case .talk:
            guard s.turn < 20 else { hint = "Wieder gerade in die Kamera schauen."; return }
            guard s.mouthOpen > median(baseMouth) + 0.08 else { hint = "Sprich ruhig deutlich."; return }
            hint = "Weiter so …"
            guard Date().timeIntervalSince(lastTaken) > 0.4 else { return }
            take(s, pose: -1, kind: "sprechen")
            talkCount += 1
            if talkCount >= Self.needTalk { finish() }
        default: break
        }
    }

    private func take(_ s: FaceShot, pose: Int, kind: String) {
        shots.append((s, pose, kind))
        lastTaken = Date()
    }

    private func finish() {
        feed.stop()
        phase = .saving
        Task {
            let (n, warning) = await FaceGate.shared.store(shots, name: name, into: personID)
            if n < 5 { phase = .failed("Zu wenige brauchbare Bilder – bitte noch einmal bei besserem Licht."); return }
            let angles = filled.filter { $0 > 0 }.count
            phase = .done("\(n) Bilder von \(name) gespeichert – \(angles) von \(Self.sectors) Blickwinkeln, mit Lächeln und Sprechen." + (warning.map { "\n" + $0 } ?? ""))
        }
    }

    // MARK: Richtung

    /// Sektor einer Kopfrichtung: 0 = rechts, gegen den Uhrzeigersinn.
    private func sector(of d: CGPoint) -> Int {
        var a = atan2(d.y * 1.4, d.x) // Nicken ist kleiner → gestreckt, damit oben/unten gleich leicht erreichbar sind
        if a < 0 { a += 2 * .pi }
        let w = 2 * Double.pi / Double(Self.sectors)
        return Int((a + w / 2) / w) % Self.sectors
    }

    private func updateTarget() {
        guard let d = direction else { return }
        var a = atan2(d.y * 1.4, d.x)
        if a < 0 { a += 2 * .pi }
        let w = 2 * Double.pi / Double(Self.sectors)
        let missing = (0..<Self.sectors).filter { filled[$0] < Self.perSector }
        // Nächste fehlende Richtung – bei Frontalblick einfach die erste, damit der Pfeil nicht springt
        let here = hypot(d.x, d.y * 1.4) < 6 ? (target ?? Double(missing.first ?? 0) * w) : a
        target = missing.map { Double($0) * w }.min { angleDiff($0, here) < angleDiff($1, here) }
    }

    private func guidance() -> String {
        guard let t = target else { return "" }
        let dirs = ["rechts", "rechts oben", "rechts oben", "oben", "links oben", "links oben", "links", "links unten", "links unten", "unten", "rechts unten", "rechts unten"]
        let k = Int((t / (2 * .pi) * Double(Self.sectors)).rounded()) % Self.sectors
        let done = filled.filter { $0 >= Self.perSector }.count
        return done == 0 ? "Kopf langsam nach \(dirs[k]) drehen, dann im Kreis." : "Weiter nach \(dirs[k]) …"
    }

    private func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 2 * .pi)
        return min(d, 2 * .pi - d)
    }

    private func median(_ v: [Double]) -> Double {
        let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2]
    }
}

struct FaceEnrollView: View {
    @State var model: FaceEnrollment
    var onClose: (String?) -> Void

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)
    private let size: CGFloat = 260

    var body: some View {
        VStack(spacing: 16) {
            Text(model.title).font(.title2.weight(.semibold))
            ZStack {
                MirrorPreview(session: model.feed.session)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 1))
                ring
                if model.phase == .ring { pointer }
                if case .done = model.phase {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
                        .background(Circle().fill(.background).padding(6))
                }
            }
            .frame(width: size + 60, height: size + 60)
            steps
            Group {
                switch model.phase {
                case .done(let text), .failed(let text): Text(text)
                default: Text(model.hint.isEmpty ? " " : model.hint)
                }
            }
            .font(.callout).multilineTextAlignment(.center).frame(minHeight: 40)
            HStack {
                switch model.phase {
                case .done(let text):
                    Button("Fertig") { onClose(text) }.keyboardShortcut(.defaultAction)
                case .failed:
                    Button("Schließen") { onClose(nil) }
                default:
                    Button("Abbrechen") { model.cancel(); onClose(nil) }.keyboardShortcut(.cancelAction)
                    if model.phase == .smile || model.phase == .talk {
                        Button("Überspringen") { model.skip() }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear { model.start() }
        .onDisappear { model.cancel() }
    }

    /// 12 Richtungen × je 2 Ticks rund um das Kamerabild – gefüllt, sobald die Richtung aufgenommen ist.
    private var ring: some View {
        let ticks = FaceEnrollment.sectors * 5
        return ZStack {
            ForEach(0..<ticks, id: \.self) { i in
                let a = Double(i) / Double(ticks) * 2 * .pi
                let k = Int((Double(i) / Double(ticks) * Double(FaceEnrollment.sectors)).rounded()) % FaceEnrollment.sectors
                let n = model.filled[k]
                let on = model.phase != .front && model.phase != .starting && n > 0
                let full = n >= FaceEnrollment.perSector
                Capsule()
                    .fill(full ? Color.green : on ? glow : Color.secondary.opacity(0.35))
                    .frame(width: 3, height: full ? 16 : 11)
                    .offset(y: -(size / 2 + 16))
                    .rotationEffect(.radians(.pi / 2 - a)) // 0 = rechts, gegen den Uhrzeigersinn
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.filled)
    }

    /// Punkt = wohin der Kopf gerade zeigt; Pfeil = wohin er noch soll.
    private var pointer: some View {
        let r = size / 2
        let d = model.direction ?? .zero
        let scale = r / CGFloat(FaceEnrollment.ringMax)
        let p = CGPoint(x: max(-r, min(r, d.x * scale)), y: max(-r, min(r, d.y * 1.4 * scale)))
        return ZStack {
            Circle().stroke(glow.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                .frame(width: CGFloat(FaceEnrollment.ringMin) * scale * 2, height: CGFloat(FaceEnrollment.ringMin) * scale * 2)
            if model.direction != nil {
                Circle().fill(glow).frame(width: 14, height: 14).shadow(color: glow, radius: 6)
                    .offset(x: p.x, y: -p.y)
            }
            if let t = model.target {
                Image(systemName: "arrow.right")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                    .rotationEffect(.radians(-t))
                    .offset(x: cos(t) * r * 0.62, y: -sin(t) * r * 0.62)
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.direction?.x)
    }

    private var steps: some View {
        HStack(spacing: 14) {
            step("Gerade", done: model.frontCount >= FaceEnrollment.needFront, active: model.phase == .front)
            step("Ring \(Int(model.ringProgress * 100)) %", done: model.ringProgress >= 1 || [.smile, .talk, .saving].contains(model.phase), active: model.phase == .ring)
            step("Lächeln", done: model.smileCount >= FaceEnrollment.needSmile, active: model.phase == .smile)
            step("Sprechen", done: model.talkCount >= FaceEnrollment.needTalk, active: model.phase == .talk)
        }
        .font(.caption)
    }

    private func step(_ title: String, done: Bool, active: Bool) -> some View {
        Label(title, systemImage: done ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
            .foregroundStyle(done ? .green : active ? glow : .secondary)
    }
}

/// Live-Kamerabild, gespiegelt wie ein Spiegel.
struct MirrorPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let c = layer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        // Die Verbindung entsteht erst, wenn die Sitzung konfiguriert ist
        if let c = (view.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported, !c.isVideoMirrored {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }
}
#endif
