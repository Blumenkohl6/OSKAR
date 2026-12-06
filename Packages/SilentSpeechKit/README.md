# SilentSpeechKit

Lautlos sprechen: erkennt angelernte Sätze an den Mundbewegungen – über die Frontkamera, komplett auf dem Gerät
(iOS 17+, macOS 14+). Keine Audioaufnahme, kein Server, keine Trainingsdaten von Dritten.

## Wie es funktioniert
1. **Mundform pro Bild** – Apples Gesichts-Landmarken (Vision) liefern die Lippenkonturen; daraus werden 7 Merkmale
   (Breite, Öffnung außen/innen, Flächen, Verhältnis, Kieferlage) relativ zum Gesichtsrahmen berechnet.
2. **Äußerung** – Kamera misst zuerst ~⅓ s die Ruhelage, startet bei Mundbewegung und endet nach ~0,5 s Stille.
3. **Vergleich** – Dynamic Time Warping gegen die angelernten Beispiele (gleicht Sprechtempo aus). Ein Satz wird nur
   akzeptiert, wenn er nah genug an seinen Beispielen liegt **und** klar vor dem Zweitbesten.

Angelernte Sätze funktionieren in jeder Sprache und mit eigenen Befehlen; für beliebigen Text siehe „Freies Lippenlesen“ unten.

## Benutzung
```swift
import SilentSpeechKit

let silent = SilentSpeech()                     // lädt gespeicherte Sätze
let p = silent.addPhrase("Nächster Song")
for _ in 0..<3 { try await silent.recordSample(for: p.id) }   // lautlos vorsprechen

if let match = try await silent.recognize() {   // einmal zuhören
    print(match.phrase.text, match.confidence)
}
```
Bausteine einzeln: `SilentSpeechListener` (Kamera → `Utterance`), `Matcher` (DTW, `classify`), `PhraseStore` (JSON).

**Info.plist:** `NSCameraUsageDescription` ist nötig.

## Tests
```bash
swift test
```

## Freies Lippenlesen

Neben angelernten Sätzen kann `SilentSpeech.read()` beliebigen Text lesen:

| Weg | Sprache | Wo | Einrichtung |
|---|---|---|---|
| `englishReader = EnglishLipReader(bundle: .main)` | Englisch | auf dem Gerät (Core ML, GPU) | Modelle mit `Tools/avsr/convert.py` erzeugen und ins App-Bundle legen |
| `server = LipReadingServer(url:)` | Deutsch u. a. | MultiVSR-Server im WLAN | `Tools/lipserver/server.py` |

`EnglishLipReader` richtet den Mund wie Auto-AVSR aus (`MouthAligner`: Augen, Nase, Mund → Durchschnittsgesicht,
88×88 Graustufen, 25 Bilder/s) und dekodiert mit Strahlsuche (Attention-Decoder + CTC-Präfix).
Angelernte Sätze mit hoher Sicherheit haben Vorrang.
