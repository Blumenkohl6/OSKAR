import Foundation
import simd

/// Was OSKAR gerade tut – steuert die Schwarmbewegung.
enum SwarmMode: String, CaseIterable, Sendable {
    case idle, listening, thinking, speaking
}

/// Geteilter, nicht-beobachteter Zustand, den der Renderer jedes Frame liest.
/// Bewusst kein @Observable, damit Audio-Pegel-Updates keine SwiftUI-Re-Renders auslösen.
final class SwarmSignal: @unchecked Sendable {
    static let shared = SwarmSignal()
    var mode: SwarmMode = .idle
    /// 0…1, Lautstärke von Mikrofon (listening) oder Sprachausgabe (speaking).
    var level: Float = 0
    /// Kurzer Impuls, z. B. pro gesprochenem Wort.
    func pulse(_ amount: Float = 0.6) { level = max(level, amount) }
}

/// Simuliert einen dreidimensionalen Partikelschwarm.
/// Jeder Modus ist ein Feld von Zielpositionen; Übergänge werden gewichtet überblendet,
/// und eine langsam driftende "Stimmung" sorgt dafür, dass keine Bewegung exakt wiederkehrt.
/// Eine weiche, langsam wandernde Verformung hält die Kugel organisch statt perfekt rund.
final class SwarmEngine {
    struct Particle {
        var pos: SIMD3<Float>
        let home: SIMD3<Float>   // Punkt auf Einheitskugel
        let seed: Float
        let shell: Float          // individueller Radius 0.82…1.18
        let ring: Int             // Ring-Zugehörigkeit im Denk-Modus
        let speed: Float
        var brightness: Float = 0
    }

    struct Mood {
        var axis = SIMD3<Float>(0, 1, 0)
        var lobes: Float = 3
        var twist: Float = 1
        var turbulence: Float = 0.12
        var ringTilt: Float = 0.6
        /// Stärke der Formabweichung von der perfekten Kugel.
        var deform: Float = 0.1
        /// Ausrichtung der Verformung – wandert, damit die "Delle" mal hier, mal dort sitzt.
        var deformOffset = SIMD3<Float>(0, 0, 0)

        static func random() -> Mood {
            var m = Mood()
            m.axis = simd_normalize(SIMD3<Float>(.random(in: -0.6...0.6), 1, .random(in: -0.6...0.6)))
            m.lobes = .random(in: 2...6)
            m.twist = Bool.random() ? .random(in: 0.7...1.4) : -.random(in: 0.7...1.4)
            m.turbulence = .random(in: 0.07...0.18)
            m.ringTilt = .random(in: 0.3...1.1)
            m.deform = .random(in: 0.06...0.16)
            m.deformOffset = SIMD3(.random(in: -5...5), .random(in: -5...5), .random(in: -5...5))
            return m
        }

        mutating func approach(_ t: Mood, _ k: Float) {
            axis = simd_normalize(axis + (t.axis - axis) * k)
            lobes += (t.lobes - lobes) * k
            twist += (t.twist - twist) * k
            turbulence += (t.turbulence - turbulence) * k
            ringTilt += (t.ringTilt - ringTilt) * k
            deform += (t.deform - deform) * k
            deformOffset += (t.deformOffset - deformOffset) * k
        }
    }

    private(set) var particles: [Particle] = []
    private var weights: [SwarmMode: Float] = [.idle: 1, .listening: 0, .thinking: 0, .speaking: 0]
    private var mood = Mood.random()
    private var targetMood = Mood.random()
    private var nextMoodChange: Double = 0
    private(set) var time: Double = .random(in: 0...1000)
    private var smoothedLevel: Float = 0
    var lastFrame: Date?

    init(count: Int = 560) {
        let golden = Float.pi * (3 - sqrt(5))
        particles = (0..<count).map { i in
            let y = 1 - (Float(i) / Float(count - 1)) * 2
            let r = sqrt(max(0, 1 - y * y))
            let theta = golden * Float(i)
            let home = SIMD3<Float>(cos(theta) * r, y, sin(theta) * r)
            return Particle(
                pos: home * Float.random(in: 0.2...0.6),
                home: home,
                seed: .random(in: 0...1),
                shell: .random(in: 0.82...1.18),
                ring: Int.random(in: 0..<4),
                speed: .random(in: 0.6...1.4)
            )
        }
    }

    var level: Float { smoothedLevel }
    func weight(_ m: SwarmMode) -> Float { weights[m] ?? 0 }

    func step(dt rawDt: Double, mode: SwarmMode, level: Float) {
        let dt = Float(min(rawDt, 1.0 / 20.0))
        time += Double(dt)
        let t = Float(time.truncatingRemainder(dividingBy: 10_000))

        // Pegel glätten (schnell rauf, langsam runter)
        let k: Float = level > smoothedLevel ? 18 : 4
        smoothedLevel += (level - smoothedLevel) * (1 - exp(-dt * k))

        // Stimmung driftet – neue Zielstimmung alle 6–12 s
        if time > nextMoodChange {
            targetMood = .random()
            nextMoodChange = time + .random(in: 6...12)
        }
        mood.approach(targetMood, 1 - exp(-dt * 0.35))

        // Modus-Gewichte überblenden
        for m in SwarmMode.allCases {
            let target: Float = (m == mode) ? 1 : 0
            weights[m, default: 0] += (target - weights[m, default: 0]) * (1 - exp(-dt * 2.2))
        }
        let wI = weights[.idle]!, wL = weights[.listening]!, wT = weights[.thinking]!, wS = weights[.speaking]!
        let total = max(0.0001, wI + wL + wT + wS)

        let follow = 1 - exp(-dt * 5.5)
        let lvl = smoothedLevel

        for i in particles.indices {
            let p = particles[i]
            var target = SIMD3<Float>(repeating: 0)
            var bright: Float = 0
            if wI > 0.005 { let (pos, b) = idle(p, t); target += pos * wI; bright += b * wI }
            if wL > 0.005 { let (pos, b) = listening(p, t, lvl); target += pos * wL; bright += b * wL }
            if wT > 0.005 { let (pos, b) = thinking(p, t); target += pos * wT; bright += b * wT }
            if wS > 0.005 { let (pos, b) = speaking(p, t, lvl); target += pos * wS; bright += b * wS }
            target /= total
            particles[i].pos += (target - p.pos) * follow
            particles[i].brightness = bright / total
        }
    }

    // MARK: - Modus-Felder

    /// Weiche, großflächige Formabweichung: die Kugel wölbt sich langsam mal hier, mal dort.
    /// Niedrige Frequenz → die Form bleibt als Ganzes erkennbar, nur nicht perfekt.
    private func shape(_ dir: SIMD3<Float>, _ t: Float) -> Float {
        let q = dir * 1.1 + mood.deformOffset + SIMD3(t * 0.07, -t * 0.05, t * 0.06)
        return 1 + mood.deform * noise(q)
    }

    private func idle(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: mood.axis, angle: t * 0.12 * p.speed * mood.twist)
        let n = noise(dir * 1.6 + SIMD3(repeating: t * 0.15 + p.seed * 3))
        let breathe = 1 + 0.05 * sin(t * 0.8 + p.seed * 0.6)
        let r = p.shell * 0.92 * breathe * shape(dir, t) + mood.turbulence * n
        let b = 0.55 + 0.25 * sin(t * 1.3 + p.seed * 30)
        return (dir * r, b)
    }

    private func listening(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        var dir = rotate(p.home, axis: SIMD3(0, 1, 0), angle: t * 0.05)
        let ripple = sin(dir.y * 7 - t * 4.5 + p.seed) * 0.05 * (0.4 + lvl * 2.5)
        let r = 0.78 * (0.9 + p.shell * 0.1) * shape(dir, t) + ripple + lvl * 0.28
        dir.y *= 0.88
        return (dir * r, 0.7 + lvl * 0.6)
    }

    private func thinking(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        let k = Float(p.ring)
        // Jeder Ring hat eine eigene, präzedierende Achse
        let base = rotate(SIMD3<Float>(sin(k * 1.9) * mood.ringTilt, 1, cos(k * 2.7) * mood.ringTilt),
                          axis: mood.axis, angle: t * (0.25 + 0.08 * k))
        let axis = simd_normalize(base)
        let u = simd_normalize(simd_cross(axis, SIMD3(0.31, 0.12, 0.94)))
        let v = simd_cross(axis, u)
        let dirSign: Float = p.ring % 2 == 0 ? 1 : -1
        let angle = p.seed * .pi * 2 + t * (1.3 + 0.35 * k) * dirSign * p.speed
        let ringDir = u * cos(angle) + v * sin(angle)
        // Ringe leicht unrund und atmend statt perfekte Kreise
        let radius = (0.42 + 0.17 * k + 0.04 * sin(angle * mood.lobes + t * 2)) * shape(ringDir, t)
        let wobble = sin(angle * mood.lobes + t * 2.4 + k) * 0.07
        let pos = ringDir * radius + axis * wobble
        let flicker = 0.55 + 0.45 * sin(t * 9 + p.seed * 40)
        return (pos, 0.6 + 0.5 * flicker)
    }

    private func speaking(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: mood.axis, angle: t * 0.22 * mood.twist)
        let lat = simd_dot(dir, mood.axis)
        let wave = sin(lat * mood.lobes * 2.2 - t * 7 + p.seed * 0.5)
        let n = noise(dir * 2.1 + SIMD3(repeating: t * 0.4))
        let r = p.shell * (0.9 + lvl * 0.38) * shape(dir, t) + wave * 0.07 * (0.35 + lvl * 1.6) + n * 0.04
        return (dir * r, 0.75 + lvl * 0.7 + 0.15 * wave)
    }

    // MARK: - Mathe

    private func rotate(_ v: SIMD3<Float>, axis a: SIMD3<Float>, angle: Float) -> SIMD3<Float> {
        let c = cos(angle), s = sin(angle)
        return v * c + simd_cross(a, v) * s + a * simd_dot(a, v) * (1 - c)
    }

    private func noise(_ p: SIMD3<Float>) -> Float {
        let a = sin(p.x * 1.7 + sin(p.y * 2.1)) * cos(p.y * 1.3 + sin(p.z * 1.9))
        let b = sin(p.z * 2.3 + cos(p.x * 1.1)) * cos(p.x * 0.9 - p.z * 0.6)
        return (a + b) * 0.5
    }
}
