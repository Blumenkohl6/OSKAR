import Foundation
import simd

/// OSKARs Gefühlslage. Die Modelle markieren sie im Antworttext mit Tags wie „[freude]“;
/// die Tags werden nicht vorgelesen, sondern verändern, wie sich der Schwarm bewegt.
enum Emotion: String, CaseIterable, Sendable {
    case neutral, freude, begeistert, ruhe, zuneigung, neugierig, ueberrascht, besorgt, traurig

    /// Tag-Schreibweisen, die erkannt werden (Deutsch + Englisch, mit/ohne Umlaut).
    private static let aliases: [String: Emotion] = {
        var m: [String: Emotion] = [:]
        for e in Emotion.allCases { m[e.rawValue] = e }
        let extra: [String: Emotion] = [
            "überrascht": .ueberrascht, "surprised": .ueberrascht, "surprise": .ueberrascht,
            "joy": .freude, "happy": .freude, "froh": .freude, "fröhlich": .freude,
            "excited": .begeistert, "begeisterung": .begeistert,
            "calm": .ruhe, "ruhig": .ruhe, "gelassen": .ruhe,
            "warm": .zuneigung, "herzlich": .zuneigung, "affection": .zuneigung, "liebevoll": .zuneigung,
            "curious": .neugierig, "neugier": .neugierig, "interessiert": .neugierig,
            "concerned": .besorgt, "worried": .besorgt, "sorge": .besorgt,
            "sad": .traurig, "traurigkeit": .traurig, "mitfühlend": .traurig,
        ]
        m.merge(extra) { a, _ in a }
        return m
    }()

    static func from(tag: String) -> Emotion? {
        aliases[tag.lowercased().trimmingCharacters(in: .whitespaces)]
    }

    /// Anzeigename für den Chat.
    var label: String {
        switch self {
        case .neutral: "neutral"
        case .freude: "Freude"
        case .begeistert: "begeistert"
        case .ruhe: "Ruhe"
        case .zuneigung: "herzlich"
        case .neugierig: "neugierig"
        case .ueberrascht: "überrascht"
        case .besorgt: "besorgt"
        case .traurig: "traurig"
        }
    }

    /// Stimmlage: Tonhöhe in Cent (100 = ein Halbton) und Sprechtempo. Bewusst dezent – soll natürlich klingen.
    var voice: (pitchCents: Float, rate: Float) {
        switch self {
        case .neutral: (0, 1.0)
        case .freude: (60, 1.04)
        case .begeistert: (110, 1.08)
        case .ruhe: (-40, 0.93)
        case .zuneigung: (25, 0.96)
        case .neugierig: (45, 1.02)
        case .ueberrascht: (95, 1.05)
        case .besorgt: (-30, 0.95)
        case .traurig: (-85, 0.9)
        }
    }

    /// Thorsten (emotionales Modell): Sprechstil und leichte Tempo-Abweichung je Stimmung.
    /// Wut, Ekel und „betrunken“ nutzt OSKAR bewusst nicht; Flüstern klingt nur bei Zuneigung passend.
    var thorstenStyle: (style: ThorstenVoice.Style, speed: Float) {
        switch self {
        case .neutral: (.neutral, 1.0)
        case .freude: (.amused, 1.0)
        case .begeistert: (.amused, 1.06)
        case .ueberrascht: (.surprised, 1.0)
        case .neugierig: (.surprised, 0.98)
        case .zuneigung: (.amused, 0.95)
        case .ruhe: (.neutral, 0.93)
        case .besorgt: (.neutral, 0.95)
        case .traurig: (.sleepy, 0.95)
        }
    }

    /// Antwort-Marker für „Aktion erledigt, nichts sagen“.
    static let silentMarker = "[still]"
    static let silentHint = """
    Bestätigung: Hast du eine Aktion ausgeführt (z. B. „spiele …“, „öffne …“, „erinnere mich …“, „trag ein …“), \
    bestätige sie in EINEM sehr knappen Satz von höchstens etwa sechs Wörtern, der sagt, was du getan hast – \
    z. B. „Erinnerung für morgen elf Uhr gesetzt.“ oder „Läuft.“. Kein Kommentar, keine Zusatzfrage, keine Wiederholung der Bitte. \
    Nur bei Fehlern, Rückfragen oder wenn der Nutzer etwas wissen will, antwortest du ausführlicher.
    """

    /// Kurze Anleitung für die System-Prompts.
    static let promptHint = """
    Emotionen: Du kannst deine Stimmung im Text markieren, indem du an der passenden Stelle ein Emotions-Tag \
    in eckigen Klammern einfügst, z. B. „[freude] Das klingt nach einem tollen Tag!“. \
    Erlaubt sind nur: [freude], [begeistert], [ruhe], [zuneigung], [neugierig], [überrascht], [besorgt], [traurig], [neutral]. \
    Tags werden nicht vorgelesen, sondern lassen deinen Partikelschwarm entsprechend reagieren. \
    Setze meist eins ganz am Anfang und bei einem echten Stimmungswechsel ein weiteres an dieser Stelle, \
    höchstens drei pro Antwort, und nur, wenn die Emotion wirklich passt.
    """

    /// Wie die Emotion den Schwarm verändert. Alle Werte werden weich überblendet.
    struct Feel {
        var scale: Float = 1        // Gesamtgröße
        var speed: Float = 1        // Bewegungs- und Rotationstempo
        var bright: Float = 1       // Leuchtkraft
        var spread: Float = 1       // Streuung der Schalen (Wolke lockerer / dichter)
        var jitter: Float = 0       // feines Zittern
        var lift: Float = 0         // hebt (+) oder senkt/hängen lassen (−)
        var waveAmp: Float = 0      // sanftes Wogen
        var beatAmp: Float = 0      // Herzschlag-Impuls
        var hopAmp: Float = 0       // fröhliches Hüpfen
        var rate: Float = 1         // Takt für Wogen/Herzschlag/Hüpfen (Hz)
        var burst: Float = 0        // Aufblähen beim Eintreten der Emotion
        var tint = SIMD3<Float>(0.75, 0.94, 1) // Farbfilter für den Glanz

        mutating func approach(_ t: Feel, _ k: Float) {
            scale += (t.scale - scale) * k; speed += (t.speed - speed) * k
            bright += (t.bright - bright) * k; spread += (t.spread - spread) * k
            jitter += (t.jitter - jitter) * k; lift += (t.lift - lift) * k
            waveAmp += (t.waveAmp - waveAmp) * k; beatAmp += (t.beatAmp - beatAmp) * k
            hopAmp += (t.hopAmp - hopAmp) * k; rate += (t.rate - rate) * k
            tint += (t.tint - tint) * k
        }
    }

    var feel: Feel {
        var f = Feel()
        switch self {
        case .neutral: break
        case .freude:
            f.scale = 1.07; f.speed = 1.45; f.bright = 1.25; f.spread = 1.1
            f.hopAmp = 0.045; f.rate = 1.9; f.lift = 0.03; f.burst = 0.3
            f.tint = SIMD3(0.82, 1, 1)
        case .begeistert:
            f.scale = 1.12; f.speed = 1.9; f.bright = 1.45; f.spread = 1.2; f.jitter = 0.006
            f.hopAmp = 0.06; f.rate = 2.8; f.lift = 0.04; f.burst = 0.55
            f.tint = SIMD3(0.92, 1, 1)
        case .ruhe:
            f.scale = 1.03; f.speed = 0.5; f.bright = 0.85; f.spread = 0.95
            f.waveAmp = 0.025; f.rate = 0.35; f.burst = 0
            f.tint = SIMD3(0.55, 0.85, 1)
        case .zuneigung:
            f.scale = 1.03; f.speed = 0.8; f.bright = 1.15; f.spread = 0.95
            f.beatAmp = 0.055; f.rate = 1.1; f.burst = 0.15
            f.tint = SIMD3(1, 0.78, 0.97)
        case .neugierig:
            f.scale = 1.0; f.speed = 1.3; f.bright = 1.1; f.spread = 1.05
            f.waveAmp = 0.03; f.rate = 0.9; f.lift = 0.05; f.burst = 0.15
            f.tint = SIMD3(0.65, 1, 0.95)
        case .ueberrascht:
            f.scale = 1.1; f.speed = 1.5; f.bright = 1.4; f.spread = 1.25; f.jitter = 0.004
            f.burst = 1
            f.tint = SIMD3(0.95, 0.98, 1)
        case .besorgt:
            f.scale = 0.95; f.speed = 1.1; f.bright = 0.9; f.spread = 0.9; f.jitter = 0.016
            f.waveAmp = 0.015; f.rate = 0.7; f.burst = 0.05
            f.tint = SIMD3(0.85, 0.72, 1)
        case .traurig:
            f.scale = 0.92; f.speed = 0.45; f.bright = 0.65; f.spread = 0.9; f.lift = -0.09
            f.waveAmp = 0.015; f.rate = 0.25; f.burst = 0
            f.tint = SIMD3(0.42, 0.62, 1)
        }
        return f
    }
}

/// Text mit herausgelösten Emotions-Tags.
struct EmotionText {
    /// Text ohne Tags (zum Vorlesen).
    var plain = ""
    /// Emotion ab UTF-16-Position in `plain`.
    var marks: [(offset: Int, emotion: Emotion)] = []
    /// Abschnitte für die Chat-Anzeige: Emotion (falls an dieser Stelle markiert) + folgender Text.
    var segments: [(emotion: Emotion?, text: String)] = []

    var last: Emotion? { marks.last?.emotion }

    func emotion(at offset: Int) -> Emotion? { marks.last { $0.offset <= offset }?.emotion }

    /// Jede Regie-Anweisung in eckigen Klammern („[freude]“, „[lacht]“, „[still]“, „[kurze Pause]“) – aber keine
    /// Markdown-Links „[Text](url)“ und keine Häkchen „[x]“. Bekannte Emotionen steuern Schwarm und Stimme,
    /// alles andere wird nur entfernt; angezeigt oder vorgelesen wird nichts davon.
    private static let regex = try! NSRegularExpression(pattern: #"\[\s*([A-Za-zÄÖÜäöüß][A-Za-zÄÖÜäöüß \-]{1,30}?)\s*\](?!\()"#)

    init(_ raw: String) {
        let ns = raw as NSString
        var cursor = 0
        var pending: Emotion?
        func appendText(_ s: String) {
            var s = s
            // doppelte Leerzeichen an der Nahtstelle vermeiden
            if plain.isEmpty || plain.hasSuffix(" ") || plain.hasSuffix("\n") {
                s = String(s.drop { $0 == " " })
            }
            guard !s.isEmpty || pending != nil else { return }
            plain += s
            segments.append((pending, s))
            pending = nil
        }
        for m in Self.regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            appendText(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            guard let e = Emotion.from(tag: ns.substring(with: m.range(at: 1))) else {
                cursor = m.range.location + m.range.length // unbekannte Anweisung: einfach weglassen
                continue
            }
            if pending != nil { segments.append((pending, "")) }
            pending = e
            marks.append(((plain as NSString).length, e))
            cursor = m.range.location + m.range.length
        }
        appendText(ns.substring(from: cursor))
        if pending != nil { segments.append((pending, "")) }
        // nur hinten kürzen, damit die Positionen in `marks` stimmen
        while let c = plain.last, c.isWhitespace { plain.removeLast() }
    }
}
