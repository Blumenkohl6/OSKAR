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

    /// Stimmung des gerade laufenden Songs (nil = keine Musik). Der Schwarm bewegt sich im Ruhemodus passend dazu.
    var musicMood: MoodMix?
    /// Position im laufenden Song (Sekunden) und wann sie gemessen wurde – daraus ergibt sich der Takt.
    var songPosition: (seconds: Double, at: Date)?

    /// Aktueller Takt: Schläge pro Sekunde und Songposition jetzt. `nil`, wenn Tempo oder Position fehlen.
    var beatClock: (hz: Float, position: Double)? {
        guard let bpm = musicMood?.bpm, let p = songPosition else { return nil }
        return (bpm / 60, p.seconds + Date().timeIntervalSince(p.at))
    }

    private var emotion: Emotion = .neutral
    private var emotionUntil = Date.distantPast
    /// Gefühl setzen; nach `hold` Sekunden kehrt der Schwarm zu neutral zurück.
    func feel(_ e: Emotion, hold: TimeInterval = 10) {
        emotion = e
        emotionUntil = Date().addingTimeInterval(hold)
    }
    /// Aktuelle Emotion verlängern (z. B. nach dem Sprechen noch kurz nachklingen lassen).
    func linger(_ hold: TimeInterval) {
        if Date() < emotionUntil { emotionUntil = Date().addingTimeInterval(hold) }
    }
    var currentEmotion: Emotion { Date() < emotionUntil ? emotion : .neutral }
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
            m.ringTilt = .random(in: 0.9...1.6)
            m.deform = .random(in: 0.04...0.09)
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
    /// Weich überblendete Wirkung der aktuellen Emotion.
    private(set) var feel = Emotion.Feel()
    private var lastEmotion: Emotion = .neutral
    private var burst: Float = 0
    private var beatPhase: Float = 0
    /// Feldzeit – läuft je nach Emotion schneller oder langsamer.
    private var fieldTime: Double = .random(in: 0...1000)
    /// Kamerawinkel, ebenfalls emotionsabhängig schnell.
    private(set) var cameraTime: Double = .random(in: 0...1000)
    /// Aufsummierte Drehwinkel. Nie „Zeit × Tempo“ rechnen: Ändert sich das Tempo bei großer Zeit,
    /// springt der Winkel, die Punkte rasen um die Achse und ziehen sich zu einer Säule zusammen.
    private var idleSpin: Float = .random(in: 0...6.28)
    private var speakSpin: Float = .random(in: 0...6.28)
    /// Weich überblendete Bewegung zur Song-Stimmung (neutral, wenn keine Musik läuft).
    private(set) var motion = MusicMood.Motion()
    private var musicTime: Float = 0
    private var swayPhase: Float = 0
    private var swirlPhase: Float = 0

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

    /// Vielfaches des Takts (¼, ½, 1, 2 …), das der gewünschten Frequenz am nächsten liegt.
    static func beatMultiple(for wanted: Float, beatHz: Float, options: [Float] = [0.25, 0.5, 1, 2]) -> Float {
        guard beatHz > 0, wanted > 0 else { return 1 }
        return options.min { abs(log2(beatHz * $0 / wanted)) < abs(log2(beatHz * $1 / wanted)) } ?? 1
    }

    func step(dt rawDt: Double, mode: SwarmMode, level: Float, emotion: Emotion = .neutral, music: MoodMix? = nil, beat: (hz: Float, position: Double)? = nil) {
        let dt = Float(min(rawDt, 1.0 / 20.0))
        time += Double(dt)

        // Emotion weich überblenden; beim Wechsel kurz aufblähen (Überraschung am stärksten)
        if emotion != lastEmotion {
            burst = max(burst, emotion.feel.burst)
            lastEmotion = emotion
        }
        feel.approach(emotion.feel, 1 - exp(-dt * 1.8))
        burst *= exp(-dt * 2.2)
        if let beat {
            // Emotions-Rhythmus (Hüpfen, Herzschlag, Wogen) auf den Songtakt legen: passendes Vielfaches des Takts
            // wählen und die Phase sanft auf die Songposition ziehen – so fallen Impulse auf die Schläge.
            let k = Self.beatMultiple(for: feel.rate, beatHz: beat.hz)
            let target = Float((beat.position * Double(beat.hz * k)).truncatingRemainder(dividingBy: 1))
            beatPhase = (beatPhase + dt * beat.hz * k).truncatingRemainder(dividingBy: 1)
            var err = target - beatPhase
            err -= err.rounded()            // auf −0,5…0,5 Zyklen
            beatPhase += err * min(1, dt * 3)
        } else {
            beatPhase = (beatPhase + dt * feel.rate).truncatingRemainder(dividingBy: 1000)
        }
        fieldTime += Double(dt * feel.speed)
        cameraTime += Double(dt * (0.6 + 0.4 * feel.speed))
        let t = Float(fieldTime.truncatingRemainder(dividingBy: 10_000))
        let pulse = emotionPulse()
        // Song-Stimmung langsam überblenden (ca. 2 s), damit Songwechsel weich wirken
        motion.approach(music?.motion ?? MusicMood.Motion(), 1 - exp(-dt * 0.8))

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

        // Song-Stimmung wirkt nur im Ruhemodus. Alle Winkel/Phasen werden aufsummiert (nie Zeit × Tempo).
        let viz = wI / total
        let idleSpeed = 1 + viz * (motion.speed - 1)
        idleSpin += dt * feel.speed * idleSpeed * 0.12 * mood.twist
        speakSpin += dt * feel.speed * 0.22 * mood.twist
        musicTime += dt * motion.chaosRate * viz
        if let beat, viz > 0.01 {
            // Wogen der Musik ebenfalls im Takt (ganze Takte bzw. halbe/doppelte)
            let k = Self.beatMultiple(for: motion.swayRate, beatHz: beat.hz, options: [0.125, 0.25, 0.5, 1])
            let target = Float((beat.position * Double(beat.hz * k)).truncatingRemainder(dividingBy: 1)) * 2 * .pi
            swayPhase = (swayPhase + dt * beat.hz * k * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
            var err = (target - swayPhase) / (2 * .pi)
            err -= err.rounded()
            swayPhase += err * 2 * .pi * min(1, dt * 2)
        } else {
            swayPhase += dt * motion.swayRate * 2 * .pi * viz
        }
        swirlPhase += dt * motion.swirl * 0.8 * viz
        let follow = 1 - exp(-dt * (5.5 + 10 * motion.chaos * viz))
        let lvl = smoothedLevel

        for i in particles.indices {
            let p = particles[i]
            var sum = SIMD3<Float>(repeating: 0)
            var radius: Float = 0
            var bright: Float = 0
            func add(_ r: (SIMD3<Float>, Float), _ w: Float) {
                sum += r.0 * w; radius += simd_length(r.0) * w; bright += r.1 * w
            }
            if wI > 0.005 { add(idle(p, t), wI) }
            if wL > 0.005 { add(listening(p, t, lvl), wL) }
            if wT > 0.005 { add(thinking(p, t), wT) }
            if wS > 0.005 { add(speaking(p, t, lvl), wS) }
            // Richtung mitteln, Abstand zur Mitte separat mitteln → beim Moduswechsel
            // fällt die Wolke nicht in sich zusammen (Mittel gegenüberliegender Punkte ≈ 0).
            let dirLen = simd_length(sum)
            var target = dirLen > 0.0001 ? sum / dirLen * (radius / total) : p.pos
            target = applyFeel(target, p, t, pulse)
            target = applyMusic(target, p, viz)
            particles[i].pos += (target - p.pos) * follow
            particles[i].brightness = bright / total * feel.bright
        }
    }

    // MARK: - Emotion

    /// Globaler Rhythmus: sanftes Wogen, Herzschlag (doppelter Schlag) oder fröhliches Hüpfen.
    private func emotionPulse() -> Float {
        let ph = beatPhase * 2 * .pi
        let wave = sin(ph) * feel.waveAmp
        let beat = (pow(max(0, sin(ph)), 12) + 0.6 * pow(max(0, sin(ph - 0.9)), 12)) * feel.beatAmp
        let hop = abs(sin(ph)) * feel.hopAmp
        return wave + beat + hop + burst * 0.16
    }

    private func applyFeel(_ target: SIMD3<Float>, _ p: Particle, _ t: Float, _ pulse: Float) -> SIMD3<Float> {
        // Streuung: jede Partikel-Schale weiter nach außen/innen schieben
        let spread = 1 + (p.shell - 1) * (feel.spread - 1) * 1.5
        var v = target * (feel.scale * spread * (1 + pulse))
        // Heben/Hängen: Traurigkeit lässt die Wolke nach unten durchhängen, Freude hebt sie leicht
        let len = max(0.001, simd_length(target))
        v.y += feel.lift * (1.1 - 0.4 * target.y / len)
        // feines Zittern (besorgt) – je Partikel eigene Phase
        if feel.jitter > 0.0005 {
            v += SIMD3(sin(t * 31 + p.seed * 97), sin(t * 27 + p.seed * 61), sin(t * 35 + p.seed * 43)) * feel.jitter
        }
        return v
    }

    // MARK: - Musik

    /// Song-Visualizer nach Stimmung – nur Bewegung, Helligkeit bleibt gleich:
    /// entspannt = langsam und weich, elegant = gegenläufig gleitende Bänder,
    /// schnell/wild = ungeordnetes Durcheinanderwirbeln, melancholisch = langsam und leicht hängend.
    private func applyMusic(_ target: SIMD3<Float>, _ p: Particle, _ w: Float) -> SIMD3<Float> {
        let m = motion
        // Gleitende Bänder: Drehung um die Achse, Winkel je nach Breitengrad unterschiedlich und gegenläufig.
        // Drehung ändert den Abstand zur Mitte nicht → die Kugel bleibt Kugel.
        var v = abs(swirlPhase) > 0.0001
            ? rotate(target, axis: mood.axis, angle: swirlPhase * cos(p.home.y * 4.2)) : target
        guard w > 0.005 else { return v }
        let len = max(0.001, simd_length(v))
        let dir = v / len
        // Streuung
        v *= 1 + (p.shell - 1) * (m.spread - 1) * 1.5 * w
        // Weiches Wogen über die Oberfläche
        let lat = simd_dot(dir, mood.axis)
        v *= 1 + m.sway * w * sin(lat * 3 + swayPhase + p.seed * 0.4)
        // Durcheinanderwirbeln (schnelle Songs)
        if m.chaos > 0.002 {
            let q = p.home * 2.3 + SIMD3(repeating: musicTime + p.seed * 9)
            let n = SIMD3(noise(q), noise(q + SIMD3(5.2, 1.3, 7.7)), noise(q + SIMD3(2.9, 8.1, 3.4)))
            v += n * (m.chaos * w * len)
        }
        // Schweben und Heben/Senken
        v.y += (m.bob * sin(swayPhase * 1.3 + p.home.y * 1.5) + m.lift) * w
        return v
    }

    // MARK: - Modus-Felder

    /// Weiche, großflächige Formabweichung: die Kugel wölbt sich langsam mal hier, mal dort.
    /// Niedrige Frequenz → die Form bleibt als Ganzes erkennbar, nur nicht perfekt.
    private func shape(_ dir: SIMD3<Float>, _ t: Float) -> Float {
        let q = dir * 1.1 + mood.deformOffset + SIMD3(t * 0.07, -t * 0.05, t * 0.06)
        return 1 + mood.deform * noise(q)
    }

    /// Ruhe: große, locker gestreute, rotierende Kugel. Lebendig durch Wandern der Punkte
    /// entlang der Oberfläche – der Radius bleibt praktisch konstant, nichts zieht sich zusammen.
    private func idle(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        var dir = rotate(p.home, axis: mood.axis, angle: idleSpin * p.speed)
        let q = dir * 1.3
        let wander = SIMD3(noise(q + SIMD3(t * 0.11, p.seed * 7, 0)),
                           noise(q + SIMD3(0, t * 0.13, p.seed * 5)),
                           noise(q + SIMD3(p.seed * 3, 0, t * 0.12)))
        dir = simd_normalize(dir + wander * 0.14)
        let shell = 1 + (p.shell - 1) * 1.6                       // ca. 0.71…1.29 → gestreut
        let wobble = 0.012 * sin(t * 0.9 + p.seed * 40)            // je Partikel eigene Phase, kein Atmen des Ganzen
        let r = 1.04 * shell * (1 + 0.3 * (shape(dir, t) - 1)) + wobble
        let b = 0.55 + 0.25 * sin(t * 1.3 + p.seed * 30)
        return (dir * r, b)
    }

    private func listening(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: SIMD3(0, 1, 0), angle: t * 0.05)
        let ripple = sin(dir.y * 7 - t * 4.5 + p.seed) * 0.05 * (0.4 + lvl * 2.5)
        let r = 0.92 * (0.85 + p.shell * 0.15) * shape(dir, t) + ripple + lvl * 0.18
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
        let radius = (0.55 + 0.15 * k + 0.04 * sin(angle * mood.lobes + t * 2)) * shape(ringDir, t)
        // Ringe als dicke Bänder statt dünner Linien – bleiben auch von der Seite gesehen voluminös
        let thickness = (p.speed - 1) * 0.35 + sin(angle * mood.lobes + t * 2.4 + k) * 0.08
        let pos = ringDir * (radius + (p.shell - 1) * 0.3) + axis * thickness
        let flicker = 0.55 + 0.45 * sin(t * 9 + p.seed * 40)
        return (pos, 0.6 + 0.5 * flicker)
    }

    private func speaking(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: mood.axis, angle: speakSpin)
        let lat = simd_dot(dir, mood.axis)
        let wave = sin(lat * mood.lobes * 2.2 - t * 7 + p.seed * 0.5)
        let n = noise(dir * 2.1 + SIMD3(repeating: t * 0.4))
        let r = p.shell * (0.98 + lvl * 0.2) * shape(dir, t) + wave * 0.06 * (0.35 + lvl * 1.4) + n * 0.04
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
