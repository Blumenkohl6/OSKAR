# Englisches Lippenlesen auf dem Gerät (Auto-AVSR → Core ML)

Erzeugt die Modelle für „Freies Lippenlesen → Englisch – auf dem Gerät“. Sie werden nicht eingecheckt
(~250 MB, Gewichte nur für Forschung/private Nutzung, da auf LRS3 trainiert).

## Einmalig einrichten

```bash
git clone https://github.com/mpc001/auto_avsr Vendor/AutoAVSR
# Gewichte des visuellen LRS3-Modells (siehe Auto-AVSR-README) nach Vendor/AutoAVSR/weights/pytorch_model.pt legen
python3 -m venv .venv-avsr && .venv-avsr/bin/pip install torch coremltools sentencepiece numpy opencv-python-headless
.venv-avsr/bin/python Tools/avsr/convert.py
```

Ergebnis in `OSKAR/Resources/LipReading/`: `AVSREncoder.mlpackage` (variable Länge, 8-Bit-Gewichte),
`AVSRDecoder.mlpackage` (Strahlbreite 10, max. 48 Tokens) und `avsr_vocab.txt`. Xcode bündelt sie automatisch.

## Prüfen

```bash
.venv-avsr/bin/python Tools/avsr/reference_decode.py <video.mp4>
```
dekodiert mit genau der Suche, die `EnglishLipReader` in Swift nutzt (Attention 0,9 + CTC-Präfix 0,1).

Messwerte (iPhone, warm): 2,5–4,6 s pro Satz bis 8 s Video.
