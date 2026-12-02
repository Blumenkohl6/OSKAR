#!/bin/sh
# Lädt die Offline-Stimme „Thorsten“ (Piper, via sherpa-onnx) und die nötigen Frameworks nach Vendor/.
# Einmal ausführen vor dem ersten Build. Die Dateien sind groß und daher nicht im Git.
set -e
cd "$(dirname "$0")/.."
V=1.13.8  # 2.x unterstützt kein eSpeak mehr (für deutsche Piper-Stimmen nötig)
BASE=https://github.com/k2-fsa/sherpa-onnx/releases/download
mkdir -p Vendor && cd Vendor
for p in ios macos; do
  f=sherpa-onnx-v$V-$p-shared-onnxruntime-static.xcframework.zip
  [ -d "sherpa-onnx-$p.xcframework" ] && continue
  curl -fL -o "$f" "$BASE/xcframework/$f"
  rm -rf tmp-$p && mkdir tmp-$p && unzip -q "$f" -d tmp-$p && rm "$f"
  mv "$(find tmp-$p -maxdepth 3 -name '*.xcframework' | head -1)" "sherpa-onnx-$p.xcframework"
  rm -rf tmp-$p
done
if [ ! -d Thorsten ]; then
  curl -fL -o thorsten.tar.bz2 "$BASE/tts-models/vits-piper-de_DE-thorsten-high.tar.bz2"
  tar xjf thorsten.tar.bz2 && rm thorsten.tar.bz2
  mv vits-piper-de_DE-thorsten-high Thorsten
fi
[ -f SherpaOnnx.swift ] || curl -fL -o SherpaOnnx.swift "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v$V/swift-api-examples/SherpaOnnx.swift"
echo "Fertig: $(pwd)"
# Im App-Target das C-Modul importieren (Original importiert nur im Swift-Package)
sed -i '' 's/^#if SWIFT_PACKAGE$/#if canImport(SherpaOnnxC)/' "$(dirname "$0")/../Vendor/SherpaOnnx.swift"
