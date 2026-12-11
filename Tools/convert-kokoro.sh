#!/bin/sh
# Thorsten auf Kokoro (Thorsten-Voice/Kokoro, Apache-2.0) einmalig für OSKARs Sprach-Engine (sherpa-onnx) umwandeln.
# Ergebnis: Vendor/Thorsten/kokoro/{model.onnx,voices.bin,tokens.txt}. Danach braucht OSKAR kein Python.
# Braucht uv. Die Python-Umgebung liegt nur temporär in Tools/kokoro/.venv und kann danach gelöscht werden.
set -e
cd "$(dirname "$0")/.."
W=Tools/kokoro; M=$W/model; O=Vendor/Thorsten/kokoro
mkdir -p "$M/voices" "$O"
for f in config.json model.pth voices/thorsten.pt; do
  [ -f "$M/$f" ] || curl -fL -o "$M/$f" "https://huggingface.co/Thorsten-Voice/Kokoro/resolve/main/$f"
done
[ -d "$W/.venv" ] || uv venv -q --python 3.11 "$W/.venv"
VIRTUAL_ENV="$W/.venv" uv pip install -q torch onnx numpy \
  "git+https://github.com/semidark/misaki.git@6d252a2e02f3b030f22f56686f1a73786c16ffc8" "git+https://github.com/semidark/kokoro.git"
"$W/.venv/bin/python" -I "$W/export.py" "$M" "$O"
# eSpeak liefert das deutsche „ich“-ç zerlegt als c + Cedille; sherpa verwirft die Cedille → c auf ç abbilden.
sed -i '' 's/^c 45$/c 78/' "$O/tokens.txt"
echo "Fertig: $O"
