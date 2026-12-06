import SwiftUI
import simd

/// OSKARs Gestalt: ein Schwarm blau glühender Kügelchen, perspektivisch projiziert
/// und additiv geblendet, damit sich überlagernde Partikel zu Licht verdichten.
struct SwarmView: View {
    var signal: SwarmSignal = .shared
    @State private var engine = SwarmEngine()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: false) { ctx, size in
                let now = timeline.date
                let dt = engine.lastFrame.map { now.timeIntervalSince($0) } ?? 1.0 / 60
                engine.lastFrame = now

                // Pegel klingt von selbst ab (Wort-Impulse beim Sprechen)
                signal.level *= Float(exp(-dt * 3))
                engine.step(dt: dt, mode: signal.mode, level: signal.level, emotion: signal.currentEmotion, music: signal.musicMood, beat: signal.beatClock)
                draw(&ctx, size: size)
            } symbols: {
                GlowSprite().tag(0)
            }
        }
        .background(Color.black)
        .accessibilityLabel("OSKAR")
        .accessibilityValue(signal.mode.rawValue)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let scale = Float(min(size.width, size.height)) * 0.30
        let t = Float(engine.cameraTime)
        let feel = engine.feel
        let tint = Color(red: Double(feel.tint.x), green: Double(feel.tint.y), blue: Double(feel.tint.z))
        let yaw = t * 0.07
        let pitch = 0.28 * sin(t * 0.05)
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let focal: Float = 3.0
        let think = engine.weight(.thinking)
        let speak = engine.weight(.speaking)

        // Zentraler Lichtkern
        let coreR = CGFloat(scale) * CGFloat(0.9 + engine.level * 0.4)
        let coreAlpha = (0.18 + Double(think) * 0.12 + Double(engine.level) * 0.2) * Double(feel.bright)
        let coreTint = Color(red: 0.33 * Double(feel.tint.x), green: 0.58 * Double(feel.tint.y), blue: Double(feel.tint.z))
        ctx.fill(Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                 with: .radialGradient(Gradient(colors: [coreTint.opacity(coreAlpha), .clear]),
                                       center: center, startRadius: 0, endRadius: coreR))

        guard let sprite = ctx.resolveSymbol(id: 0) else { return }

        // Farbe: Ruhe = Tiefblau, Sprechen = Cyan, Denken = leicht violett; Emotion färbt über den Filter
        let coreColor = Color(red: 0.75 + Double(think) * 0.1, green: 0.9 - Double(think) * 0.1, blue: 1)

        ctx.drawLayer { ctx in
        ctx.addFilter(.colorMultiply(tint))
        ctx.blendMode = .plusLighter
        for p in engine.particles {
            // Kamera-Rotation
            let x1 = p.pos.x * cy - p.pos.z * sy
            let z1 = p.pos.x * sy + p.pos.z * cy
            let y2 = p.pos.y * cp - z1 * sp
            let z2 = p.pos.y * sp + z1 * cp
            let persp = focal / (focal - z2)
            let sx = center.x + CGFloat(x1 * persp * scale)
            let syP = center.y - CGFloat(y2 * persp * scale)
            let depth = (z2 + 1.3) / 2.6 // 0 hinten … 1 vorne
            let b = max(0.05, min(1.6, p.brightness)) * (0.35 + 0.65 * depth)

            let glow = CGFloat((15 + 10 * speak) * persp * (0.6 + b * 0.5))
            ctx.opacity = Double(b) * 0.8
            ctx.draw(sprite, in: CGRect(x: sx - glow, y: syP - glow, width: glow * 2, height: glow * 2))

            let dot = CGFloat(1.1 * persp * (0.7 + b * 0.4))
            ctx.opacity = Double(min(1, b))
            ctx.fill(Path(ellipseIn: CGRect(x: sx - dot, y: syP - dot, width: dot * 2, height: dot * 2)), with: .color(coreColor))
        }
        }
    }
}

private struct GlowSprite: View {
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(red: 0.6, green: 0.8, blue: 1).opacity(0.9),
                                          Color(red: 0.15, green: 0.43, blue: 1).opacity(0.35),
                                          .clear],
                                 center: .center, startRadius: 0, endRadius: 32))
            .frame(width: 64, height: 64)
    }
}

#Preview("Schwarm – alle Modi") {
    SwarmPreview()
}

private struct SwarmPreview: View {
    @State private var mode: SwarmMode = .idle
    var body: some View {
        ZStack(alignment: .bottom) {
            SwarmView()
            Picker("Modus", selection: $mode) {
                ForEach(SwarmMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding()
            .onChange(of: mode) { _, m in SwarmSignal.shared.mode = m }
        }
        .preferredColorScheme(.dark)
    }
}
