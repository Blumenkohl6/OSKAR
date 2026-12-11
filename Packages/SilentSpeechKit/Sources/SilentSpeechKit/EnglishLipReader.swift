import Foundation
import CoreML

/// Freies englisches Lippenlesen auf dem Gerät mit Auto-AVSR (Ma et al., 2023; Conformer + Transformer, LRS3-trainiert).
///
/// Erwartet die mit `Tools/avsr/convert.py` erzeugten Modelle: `AVSREncoder`, `AVSRDecoder` (kompiliert, .mlmodelc)
/// und `avsr_vocab.txt`. Dekodiert wird wie im Original: Strahlsuche mit Attention-Decoder (0,9) und CTC-Präfix (0,1).
public final class EnglishLipReader: @unchecked Sendable {
    // Feste Größen aus der Konvertierung
    static let maxFrames = 200, beam = 10, maxTokens = 48, dim = 768
    static let fps = 25.0, mean: Float = 0.421, std: Float = 0.165

    private let encoder: MLModel
    private let decoder: MLModel
    private let vocab: [String]
    private let eos: Int
    private let lock = NSLock()

    /// - Parameters: URLs der kompilierten Modelle und der Vokabeldatei.
    public init(encoder: URL, decoder: URL, vocabulary: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU // variable Länge → GPU; spart außerdem die lange ANE-Übersetzung
        self.encoder = try MLModel(contentsOf: encoder, configuration: cfg)
        self.decoder = try MLModel(contentsOf: decoder, configuration: cfg)
        self.vocab = try String(contentsOf: vocabulary, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        self.eos = vocab.count - 1
    }

    /// Sucht die Modelle in einem Bundle (oben oder im Unterordner „LipReading“).
    public convenience init?(bundle: Bundle) {
        func find(_ name: String, _ ext: String) -> URL? {
            bundle.url(forResource: name, withExtension: ext) ?? bundle.url(forResource: name, withExtension: ext, subdirectory: "LipReading")
        }
        guard let e = find("AVSREncoder", "mlmodelc"), let d = find("AVSRDecoder", "mlmodelc"),
              let v = find("avsr_vocab", "txt") else { return nil }
        try? self.init(encoder: e, decoder: d, vocabulary: v)
    }

    public static func isAvailable(in bundle: Bundle) -> Bool {
        (bundle.url(forResource: "AVSREncoder", withExtension: "mlmodelc")
            ?? bundle.url(forResource: "AVSREncoder", withExtension: "mlmodelc", subdirectory: "LipReading")) != nil
    }

    /// Liest englischen Text von den Lippen (läuft im Hintergrund).
    public func read(_ clip: MouthClip) async throws -> String {
        try await Task.detached(priority: .userInitiated) { try self.decode(clip) }.value
    }

    /// Einmal mit einem Dummy-Video rechnen, damit die GPU-Programme übersetzt und gecacht sind.
    /// - Parameter decoder: auch die Textsuche vorbereiten (nur für freies englisches Lesen nötig).
    public func warmUp(decoder: Bool = true) {
        let n = 60
        let clip = MouthClip(gray: Data(repeating: 128, count: n * MouthClip.size * MouthClip.size), count: n, fps: Self.fps)
        _ = try? encode(clip)
        if decoder { _ = try? decode(clip) }
    }

    // MARK: Ablauf

    /// Was das Netz im Mundbild sieht – ein Merkmalsvektor pro Bild (25 Bilder/s), für den Vergleich angelernter Sätze.
    /// Nur der Encoder, ohne Textsuche: auf dem Mac Bruchteile einer Sekunde.
    public func embed(_ clip: MouthClip) async throws -> VisualTrack? {
        try await Task.detached(priority: .userInitiated) { try self.encode(clip) }.value
    }

    func encode(_ clip: MouthClip) throws -> VisualTrack? {
        lock.lock(); defer { lock.unlock() }
        guard let frames = try Self.input(clip) else { return nil }
        let enc = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["frames": frames]))
        guard let encoded = enc.featureValue(for: "encoded")?.multiArrayValue else { return nil }
        let v = Self.floats(encoded)
        let n = v.count / Self.dim
        return n > 0 ? VisualTrack(vectors: v, count: n, dim: Self.dim) : nil
    }

    /// Mundbilder als Netz-Eingabe: auf 25 Bilder/s umgerechnet (wie im Training), höchstens 8 s, normiert.
    static func input(_ clip: MouthClip) throws -> MLMultiArray? {
        let side = MouthClip.size, px = side * side
        let n = min(maxFrames, Int((Double(clip.count) / max(clip.fps, 1) * fps).rounded()))
        guard n >= 8 else { return nil }
        let frames = try MLMultiArray(shape: [1, NSNumber(value: n), 1, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let fp = frames.dataPointer.assumingMemoryBound(to: Float.self)
        clip.gray.withUnsafeBytes { raw in
            let g = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                let src = min(clip.count - 1, Int((Double(i) + 0.5) * clip.fps / fps))
                for k in 0..<px { fp[i * px + k] = (Float(g[src * px + k]) / 255 - mean) / std }
            }
        }
        return frames
    }

    func decode(_ clip: MouthClip) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard let frames = try Self.input(clip) else { return "" }
        let n = frames.shape[1].intValue
        let enc = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["frames": frames]))
        guard let encoded = enc.featureValue(for: "encoded")?.multiArrayValue,
              let ctcArr = enc.featureValue(for: "ctc")?.multiArrayValue else { return "" }
        let V = vocab.count
        let ctc = Self.floats(ctcArr) // n × V
        let mem = Self.floats(encoded) // n × 768

        // Decoder-Eingaben: Speicher für alle Strahlen kopiert, Rest maskiert
        let B = Self.beam, T = Self.maxFrames, L = Self.maxTokens, D = Self.dim
        let memory = try MLMultiArray(shape: [NSNumber(value: B), NSNumber(value: T), NSNumber(value: D)], dataType: .float32)
        let mask = try MLMultiArray(shape: [NSNumber(value: B), NSNumber(value: T)], dataType: .float32)
        let mp = memory.dataPointer.assumingMemoryBound(to: Float.self)
        let kp = mask.dataPointer.assumingMemoryBound(to: Float.self)
        memset(mp, 0, B * T * D * 4); memset(kp, 0, B * T * 4)
        for b in 0..<B {
            mem.withUnsafeBufferPointer { m in
                (mp + b * T * D).update(from: m.baseAddress!, count: n * D)
            }
            for t in 0..<n { kp[b * T + t] = 1 }
        }
        let tokens = try MLMultiArray(shape: [NSNumber(value: B), NSNumber(value: L)], dataType: .int32)
        let tp = tokens.dataPointer.assumingMemoryBound(to: Int32.self)

        let scorer = CTCPrefixScorer(logp: ctc, frames: n, vocab: V, blank: 0, eos: eos)
        var hyps = [Hyp(y: [eos], score: 0, ctc: scorer.initial)]
        var ended: [(score: Float, y: [Int])] = []
        let preBeam = Int(1.5 * Double(B))

        for _ in 0..<min(n, L - 1) {
            for b in 0..<B {
                let y = hyps[min(b, hyps.count - 1)].y
                for j in 0..<L { tp[b * L + j] = Int32(j < y.count ? y[j] : eos) }
            }
            let out = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "tokens": tokens, "memory": memory, "mask": mask]))
            guard let logp = out.featureValue(for: "logp")?.multiArrayValue else { break }

            var cands: [(score: Float, hyp: Int, token: Int, ctc: CTCState?)] = []
            for (k, h) in hyps.enumerated() {
                let row = Self.row(logp, b: k, pos: h.y.count - 1, vocab: V)
                for c in Self.topK(row, preBeam) where c != 0 {
                    let (delta, state) = scorer.extend(h.y, h.ctc, c)
                    cands.append((h.score + 0.9 * row[c] + 0.1 * delta, k, c, state))
                }
            }
            cands.sort { $0.score > $1.score }
            var next: [Hyp] = []
            for c in cands.prefix(B) {
                let y = hyps[c.hyp].y + [c.token]
                if c.token == eos { ended.append((c.score, y)) }
                else if let s = c.ctc { next.append(Hyp(y: y, score: c.score, ctc: s)) }
            }
            hyps = next
            // Weiterlaufende Strahlen können nur schlechter werden → fertig, wenn ein Ende besser ist
            if hyps.isEmpty { break }
            if let bestEnd = ended.map(\.score).max(), let bestRun = hyps.map(\.score).max(), bestEnd >= bestRun { break }
        }
        if ended.isEmpty, let h = hyps.max(by: { $0.score < $1.score }) { ended.append((h.score, h.y + [eos])) }
        guard let best = ended.max(by: { $0.score < $1.score }) else { return "" }
        let text = best.y.dropFirst().filter { $0 != eos && $0 > 0 && $0 < vocab.count }
            .map { vocab[$0] }.joined().replacingOccurrences(of: "▁", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return Self.sentenceCase(text)
    }

    struct Hyp { var y: [Int]; var score: Float; var ctc: CTCState }

    // MARK: Hilfen

    /// „HELLO I'M HERE“ → „Hello I'm here“
    static func sentenceCase(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        let words = s.lowercased().split(separator: " ").map { w -> String in
            (w == "i" || w.hasPrefix("i'")) ? "I" + w.dropFirst() : String(w)
        }
        let j = words.joined(separator: " ")
        return j.prefix(1).uppercased() + j.dropFirst()
    }

    static func topK(_ v: [Float], _ k: Int) -> [Int] {
        var best: [(Float, Int)] = []
        best.reserveCapacity(k + 1)
        for (i, x) in v.enumerated() where best.count < k || x > best[best.count - 1].0 {
            let at = best.firstIndex { $0.0 < x } ?? best.count
            best.insert((x, i), at: at)
            if best.count > k { best.removeLast() }
        }
        return best.map(\.1)
    }

    /// Alle Werte einer Ausgabe als Float (beachtet Schrittweiten und Float16).
    static func floats(_ a: MLMultiArray) -> [Float] {
        let shape = a.shape.map(\.intValue), strides = a.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        var out = [Float](repeating: 0, count: count)
        var idx = [Int](repeating: 0, count: shape.count)
        for i in 0..<count {
            var off = 0
            for d in 0..<shape.count { off += idx[d] * strides[d] }
            out[i] = value(a, off)
            var d = shape.count - 1
            while d >= 0 { idx[d] += 1; if idx[d] < shape[d] { break }; idx[d] = 0; d -= 1 }
        }
        return out
    }

    /// Eine Zeile [b, pos, :] der Decoder-Ausgabe.
    static func row(_ a: MLMultiArray, b: Int, pos: Int, vocab: Int) -> [Float] {
        let s = a.strides.map(\.intValue)
        let base = b * s[0] + pos * s[1]
        return (0..<vocab).map { value(a, base + $0 * s[2]) }
    }

    @inline(__always) static func value(_ a: MLMultiArray, _ off: Int) -> Float {
        switch a.dataType {
        case .float16: return Float(a.dataPointer.assumingMemoryBound(to: Float16.self)[off])
        case .double: return Float(a.dataPointer.assumingMemoryBound(to: Double.self)[off])
        default: return a.dataPointer.assumingMemoryBound(to: Float.self)[off]
        }
    }
}

/// Zustand der CTC-Präfixbewertung eines Strahls.
struct CTCState {
    var r0: [Float]   // log P(Präfix, endet bei t auf Nicht-Leerzeichen)
    var r1: [Float]   // … endet auf Leerzeichen
    var psi: Float    // Präfixwert
}

/// CTC-Präfixbewertung wie in ESPnet (`CTCPrefixScore`).
struct CTCPrefixScorer {
    let x: [Float]; let n: Int; let V: Int; let blank: Int; let eos: Int

    init(logp: [Float], frames: Int, vocab: Int, blank: Int, eos: Int) {
        x = logp; n = frames; V = vocab; self.blank = blank; self.eos = eos
    }

    var initial: CTCState {
        var r1 = [Float](repeating: 0, count: n)
        var acc: Float = 0
        for t in 0..<n { acc += x[t * V + blank]; r1[t] = acc }
        return CTCState(r0: [Float](repeating: -.infinity, count: n), r1: r1, psi: 0)
    }

    @inline(__always) func lae(_ a: Float, _ b: Float) -> Float {
        if a == -.infinity { return b }
        if b == -.infinity { return a }
        let m = max(a, b)
        return m + log1p(exp(-abs(a - b)))
    }

    /// Wertzuwachs für Token `c` hinter `y` und der neue Zustand (`nil` bei Satzende).
    func extend(_ y: [Int], _ s: CTCState, _ c: Int) -> (Float, CTCState?) {
        if c == eos { return (lae(s.r0[n - 1], s.r1[n - 1]) - s.psi, nil) }
        let out = y.count - 1
        var r0 = [Float](repeating: -.infinity, count: n), r1 = r0
        if out == 0 { r0[0] = x[c] }
        let same = c == y.last
        let start = max(out, 1)
        guard start < n + 1 else { return (-.infinity, CTCState(r0: r0, r1: r1, psi: -.infinity)) }
        var psi = r0[start - 1]
        if start < n {
            for t in start..<n {
                let phi = same ? s.r1[t - 1] : lae(s.r0[t - 1], s.r1[t - 1])
                let xc = x[t * V + c]
                r0[t] = lae(r0[t - 1], phi) + xc
                r1[t] = lae(r0[t - 1], r1[t - 1]) + x[t * V + blank]
                psi = lae(psi, phi + xc)
            }
        }
        return (psi - s.psi, CTCState(r0: r0, r1: r1, psi: psi))
    }
}
