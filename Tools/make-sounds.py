#!/usr/bin/env python3
"""Erzeugt OSKARs Wecktöne als WAV (danach mit afconvert nach .caf). Selbst synthetisiert, frei nutzbar."""
import math, struct, wave, sys, os, random

SR = 22050
out = sys.argv[1]

def write(name, samples):
    peak = max(1e-9, max(abs(s) for s in samples))
    data = b"".join(struct.pack("<h", int(max(-1, min(1, s / peak * 0.9)) * 32767)) for s in samples)
    with wave.open(os.path.join(out, name + ".wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(data)

def silence(sec): return [0.0] * int(SR * sec)

def bell(freq, dur, decay=3.0, harm=((1, 1), (2.01, 0.35), (3.02, 0.12), (4.2, 0.06))):
    n = int(SR * dur)
    return [sum(a * math.sin(2 * math.pi * freq * h * i / SR) for h, a in harm) * math.exp(-decay * i / SR) *
            min(1, i / (SR * 0.004)) for i in range(n)]

def mix(base, add, at):
    start = int(at * SR)
    if len(base) < start + len(add): base += [0.0] * (start + len(add) - len(base))
    for i, s in enumerate(add): base[start + i] += s
    return base

def tone(freq, dur, shape="sine"):
    n = int(SR * dur); env = lambda i: min(1, i / (SR * 0.005), (n - i) / (SR * 0.01))
    if shape == "square":
        return [(1 if math.sin(2 * math.pi * freq * i / SR) > 0 else -1) * 0.5 * env(i) for i in range(n)]
    return [math.sin(2 * math.pi * freq * i / SR) * env(i) for i in range(n)]

# Sanfter Morgen: ruhiges Glockenspiel, pentatonisch auf- und absteigend
s = silence(0.1)
notes = [523.25, 659.25, 783.99, 880.0, 1046.5, 880.0, 783.99, 659.25]
for k, f in enumerate(notes * 2):
    s = mix(s, [x * 0.6 for x in bell(f, 2.2, 2.4)], 0.1 + k * 0.55)
write("sanft", s[: SR * 10])

# Morgenlicht: aufsteigende Akkorde, die langsam lauter werden
s = silence(0.1)
chords = [(392, 494, 587), (440, 554, 659), (494, 622, 740), (523, 659, 784)]
for k in range(8):
    c = chords[k % 4]; vol = 0.35 + 0.65 * k / 7
    for j, f in enumerate(c):
        s = mix(s, [x * vol * 0.5 for x in bell(f * (1 if k < 4 else 2), 2.0, 2.0)], 0.1 + k * 1.15 + j * 0.08)
write("morgenlicht", s[: SR * 10])

# Klassisch: Digitalwecker, Doppelpiepen
s = []
for _ in range(10):
    s += tone(1000, 0.09, "square") + silence(0.07) + tone(1000, 0.09, "square") + silence(0.75)
write("klassisch", s)

# Dringend: schnelle, hohe Dreierfolgen
s = []
for _ in range(16):
    for f in (1760, 2093, 1760):
        s += tone(f, 0.07, "square") + silence(0.03)
    s += silence(0.32)
write("dringend", s)

# Puls: warmer, tiefer Marimba-Puls
s = silence(0.05)
pattern = [196, 0, 246.9, 196, 0, 293.7, 246.9, 0]
for k in range(32):
    f = pattern[k % 8]
    if f: s = mix(s, bell(f, 0.6, 7, ((1, 1), (4, 0.25), (10, 0.05))), 0.05 + k * 0.3)
write("puls", s[: SR * 10])
