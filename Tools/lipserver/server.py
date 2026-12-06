#!/usr/bin/env python3
"""OSKAR-Lippenleser: kleiner lokaler HTTP-Dienst um MultiVSR (Oxford VGG, 13 Sprachen inkl. Deutsch).

SilentSpeechKit schickt Gesichtsausschnitte (RGB, 96x96) und bekommt den gelesenen Text zurück.
Läuft auf dem Mac (Apple-Chip über MPS, sonst CPU). Start:

    Vendor/MultiVSR/.venv/bin/python Tools/lipserver/server.py [--port 8765] [--beam 5]

POST /read  Body: 4 Byte Anzahl Bilder (uint32 LE), 4 Byte fps (float32 LE), dann Anzahl*96*96*3 Byte RGB
            Optional Query ?lang=de (Standard) oder ?lang=auto
            Antwort: {"text": "...", "lang": "de", "seconds": 1.2}
GET  /health → {"ok": true, "device": "mps"}

Hinweis Lizenz: MultiVSR veröffentlicht keine Lizenz – nur für private Tests verwenden.
"""
import argparse, json, os, struct, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "Vendor", "MultiVSR"))
ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, default=8765)
ap.add_argument("--host", default="0.0.0.0")
ap.add_argument("--beam", type=int, default=5)
opts = ap.parse_args()

# MultiVSR liest beim Import seine eigenen Argumente – sauber vorbelegen
sys.argv = [sys.argv[0], "--device", "cpu", "--fp16", "false", "--beam_size", str(opts.beam)]
sys.path.insert(0, ROOT)
os.chdir(ROOT)

import numpy as np, torch, threading
from models import build_model, build_visual_encoder
from dataloader import tokenizer
from search import beam_search

device = "mps" if torch.backends.mps.is_available() else "cpu"
lock = threading.Lock()

def load():
    model = build_model().eval()
    s = torch.load(os.path.join(ROOT, "weights", "model.pth"), map_location="cpu")["state_dict"]
    model.load_state_dict({(k[7:] if k.startswith("module.") else k): v for k, v in s.items()})
    enc = build_visual_encoder().eval()
    s = torch.load(os.path.join(ROOT, "weights", "feature_extractor.pth"), map_location="cpu")["state_dict"]
    enc.load_state_dict({k.replace("module.face_encoder.", ""): v for k, v in s.items() if "face_encoder" in k})
    return model.to(device), enc.to(device)

t0 = time.time()
model, encoder = load()
print(f"MultiVSR geladen ({device}) in {time.time()-t0:.1f}s", flush=True)

def resample(frames, fps):
    """Auf 25 fps bringen (Modell ist darauf trainiert)."""
    n = frames.shape[0]
    if abs(fps - 25) < 0.5 or n < 2:
        return frames
    dur = n / fps
    idx = np.clip(np.round(np.arange(0, dur, 1 / 25) * fps).astype(int), 0, n - 1)
    return frames[idx]

@torch.no_grad()
def read_lips(frames, lang="de"):
    faces = torch.from_numpy(frames).float().div(255.)            # T,H,W,C
    faces = faces.permute(3, 0, 1, 2).unsqueeze(0).to(device)       # 1,C,T,H,W
    out_text, detected = [], lang
    chunk = 14 * 25
    for i in range(0, faces.size(2), chunk):
        feats = encoder(faces[:, :, i:i + chunk])
        mask = torch.ones(1, 1, feats.shape[1]).long().to(device)
        enc_out, mask = model.encode(feats, mask)
        start = [50258]
        if lang and lang != "auto":
            start.append(tokenizer.encode(f"<|{lang}|>")[0])
        outs, _ = beam_search(model=model, bos_index=start, eos_index=tokenizer.eot, max_output_length=100,
                              pad_index=0, encoder_output=enc_out, src_mask=mask, size=opts.beam, n_best=opts.beam)
        pred = tokenizer.decode(outs[0][0].cpu().numpy().tolist()[:-1]).strip().lower()
        pred = pred.replace("<|transcribe|><|notimestamps|>", " ")
        if i == 0:
            detected = pred[2:4]
        out_text.append(pred[7:].strip())
    return " ".join(out_text).strip(), detected

class Handler(BaseHTTPRequestHandler):
    def _json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/health"):
            return self._json(200, {"ok": True, "device": device})
        if self.path in ("/", "/index.html"):
            # Statusseite für den Browser – der eigentliche Dienst ist POST /read
            html = ("<!doctype html><meta charset=utf-8><title>OSKAR-Lippenleser</title>"
                    "<body style='font:16px -apple-system,sans-serif;background:#000;color:#cde;padding:40px'>"
                    f"<h1>OSKAR-Lippenleser läuft</h1><p>Modell: MultiVSR · Rechner: {device}</p>"
                    "<p>Diese Adresse in OSKAR unter Einstellungen → Lautlos sprechen eintragen. "
                    "Für den Browser gibt es hier sonst nichts zu sehen.</p></body>").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            return self.wfile.write(html)
        if self.path == "/favicon.ico":
            self.send_response(204); self.end_headers(); return
        self._json(404, {"error": "unbekannt"})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path != "/read":
            return self._json(404, {"error": "unbekannt"})
        lang = parse_qs(u.query).get("lang", ["de"])[0]
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if len(data) < 8:
            return self._json(400, {"error": "zu kurz"})
        n, fps = struct.unpack("<If", data[:8])
        need = n * 96 * 96 * 3
        if n < 10 or len(data) - 8 < need:
            return self._json(400, {"error": f"erwarte {n} Bilder 96x96 RGB"})
        frames = np.frombuffer(data[8:8 + need], dtype=np.uint8).reshape(n, 96, 96, 3)
        frames = resample(frames, fps)
        t = time.time()
        with lock:
            text, detected = read_lips(frames, lang)
        secs = round(time.time() - t, 2)
        print(f"{len(frames)} Bilder → „{text}“ ({detected}, {secs}s)", flush=True)
        self._json(200, {"text": text, "lang": detected, "seconds": secs})

    def log_message(self, *a):
        pass

if __name__ == "__main__":
    print(f"Lippenleser bereit auf http://{opts.host}:{opts.port}", flush=True)
    ThreadingHTTPServer((opts.host, opts.port), Handler).serve_forever()
