"""Prüft die Core-ML-Modelle mit genau der Suche, die OSKAR in Swift nutzt (CTC-Präfix + Attention-Strahl).
Aufruf: Vendor/MultiVSR/.venv/bin/python Tools/avsr/reference_decode.py <video.mp4>"""
import os, sys, time
import numpy as np, cv2, coremltools as ct

D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "OSKAR", "Resources", "LipReading")
T, B, L = 200, 10, 48
vocab = [l.rstrip("\n") for l in open(os.path.join(D, "avsr_vocab.txt"), encoding="utf8")]
V = len(vocab); EOS = V - 1; BLANK = 0

def frames_from(path):
    cap = cv2.VideoCapture(path); fr = []
    while True:
        ok, img = cap.read()
        if not ok: break
        h, w = img.shape[:2]
        m = img[int(h*0.55):int(h*0.95), int(w*0.25):int(w*0.75)]
        fr.append(cv2.cvtColor(cv2.resize(m, (96, 96)), cv2.COLOR_BGR2GRAY)[4:92, 4:92])
    return np.stack(fr)

def lae(a, b):
    return np.logaddexp(a, b)

class CTCPrefix:
    def __init__(self, x):  # x (n, V) log-probs
        self.x = x; n = len(x)
        r = np.full((n, 2), -np.inf); r[:, 1] = np.cumsum(x[:, BLANK])
        self.init = (r, 0.0)
    def extend(self, y, state, c):
        r, prev = state; x = self.x; n = len(x)
        rs = lae(r[:, 0], r[:, 1])
        if c == EOS: return rs[-1] - prev, None
        out = len(y) - 1
        rn = np.full((n, 2), -np.inf)
        if out == 0: rn[0, 0] = x[0, c]
        phi = r[:, 1].copy() if c == y[-1] else rs
        start = max(out, 1); psi = rn[start - 1, 0]
        for t in range(start, n):
            rn[t, 0] = lae(rn[t-1, 0], phi[t-1]) + x[t, c]
            rn[t, 1] = lae(rn[t-1, 0], rn[t-1, 1]) + x[t, BLANK]
            psi = lae(psi, phi[t-1] + x[t, c])
        return psi - prev, (rn, psi)

def decode(frames, enc_model, dec_model, beam=10, wdec=0.9, wctc=0.1):
    n = min(len(frames), T)
    x = np.zeros((1, T, 1, 88, 88), np.float32)
    x[0, :n, 0] = (frames[:n] / 255.0 - 0.421) / 0.165
    mask = np.zeros((1, T), np.float32); mask[0, :n] = 1
    t0 = time.time(); o = enc_model.predict({"frames": x, "mask": mask}); t1 = time.time()
    mem, ctc = o["encoded"], o["ctc"][0, :n].astype(np.float64)
    scorer = CTCPrefix(ctc)
    hyps = [([EOS], 0.0, scorer.init)]; ended = []
    memB = np.repeat(mem, B, 0); maskB = np.repeat(mask, B, 0)
    for i in range(min(n, L - 1)):
        toks = np.full((B, L), EOS, np.int32)
        for k, h in enumerate(hyps): toks[k, :len(h[0])] = h[0]
        lp = dec_model.predict({"tokens": toks, "memory": memB, "mask": maskB})["logp"].astype(np.float64)
        cands = []
        for k, (y, s, st) in enumerate(hyps):
            d = lp[k, len(y) - 1]
            for c in np.argsort(-d)[: int(1.5 * beam)]:
                if c == BLANK: continue
                cs, nst = scorer.extend(y, st, int(c))
                cands.append((s + wdec * d[c] + wctc * cs, y + [int(c)], nst))
        cands.sort(key=lambda c: -c[0])
        hyps = []
        for s, y, st in cands[:beam]:
            if y[-1] == EOS: ended.append((s, y))
            else: hyps.append((y, s, st))
        if not hyps or (ended and max(e[0] for e in ended) >= max(h[1] for h in hyps)): break
    best = max(ended, default=(0, [EOS, EOS]), key=lambda e: e[0])
    return "".join(vocab[t] for t in best[1][1:-1] if t != EOS).replace("▁", " ").strip(), t1 - t0, time.time() - t1

if __name__ == "__main__":
    enc = ct.models.MLModel(os.path.join(D, "AVSREncoder.mlpackage"))
    dec = ct.models.MLModel(os.path.join(D, "AVSRDecoder.mlpackage"))
    for p in sys.argv[1:]:
        print(os.path.basename(p), decode(frames_from(p), enc, dec))
