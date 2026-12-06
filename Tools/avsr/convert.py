"""Exportiert Auto-AVSR (englisches Lippenlesen, Apache-2.0-Code; Gewichte auf LRS3 trainiert → privat/Forschung)
nach Core ML für OSKAR.

Aufruf (aus dem Projektordner):
  Vendor/MultiVSR/.venv/bin/python Tools/avsr/convert.py
Erwartet Vendor/AutoAVSR (git clone mpc001/auto_avsr) mit weights/pytorch_model.pt.
Schreibt OSKAR/Resources/LipReading/{AVSREncoder,AVSRDecoder}.mlpackage und avsr_vocab.txt.
"""
import math, os, sys
import numpy as np, torch
import coremltools as ct
from coremltools.converters.mil.frontend.torch import ops as _ops
from coremltools.converters.mil import Builder as _mb

_orig_cast = _ops._cast
def _cast(context, node, dtype, dtype_name):
    # coremltools-Fehler: Konstante (1,)-Arrays lassen sich nicht direkt in int() umwandeln
    x = _ops._get_inputs(context, node, expected=1)[0]
    if x.can_be_folded_to_const() and isinstance(x.val, np.ndarray):
        context.add(_mb.const(val=dtype(x.val.reshape(-1)[0]), name=node.name)); return
    _orig_cast(context, node, dtype, dtype_name)
_ops._cast = _cast

PROJECT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
ROOT = os.path.join(PROJECT, "Vendor", "AutoAVSR")
OUT = os.path.join(PROJECT, "OSKAR", "Resources", "LipReading")
sys.path.insert(0, ROOT)
os.chdir(ROOT)

from espnet.nets.pytorch_backend.e2e_asr_conformer import E2E
from espnet.nets.pytorch_backend.transformer import attention as att

T = 200   # max. 8 s bei 25 Bildern/s (kürzere Videos werden aufgefüllt und maskiert)
B = 10    # Strahlbreite der Suche
L = 48    # max. Tokens pro Satz

# Maskierung FP16-sicher (finfo.min würde in FP16 zu -inf/NaN)
def forward_attention(self, value, scores, mask, rtn_attn=False):
    n_batch = value.size(0)
    if mask is not None:
        m = mask.unsqueeze(1).eq(0)
        scores = scores.masked_fill(m, -1e4)
    attn = torch.softmax(scores, dim=-1)
    x = torch.matmul(attn, value)
    x = x.transpose(1, 2).contiguous().view(n_batch, -1, self.h * self.d_k)
    return self.linear_out(x)
att.MultiHeadedAttention.forward_attention = forward_attention

def rel_shift(self, x):  # gleichwertig zum Original (geprüft), aber mit Gather → variable Länge in Core ML
    t = x.size(2)
    i = torch.arange(t)
    idx = i[None, :] - i[:, None] + t - 1
    return torch.gather(x, -1, idx.expand(x.size(0), x.size(1), t, t))
att.RelPositionMultiHeadedAttention.rel_shift = rel_shift

units = [l.split()[0] for l in open("spm/unigram/unigram5000_units.txt", encoding="utf8")]
tokens = ["<blank>"] + units + ["<eos>"]
V = len(tokens)
model = E2E(V, "video").eval()
sd = torch.load("weights/pytorch_model.pt", map_location="cpu")
sd = sd.get("state_dict", sd)
sd = {k[6:] if k.startswith("model.") else k: v for k, v in sd.items()}
model.load_state_dict(sd)


class Encoder(torch.nn.Module):
    def __init__(self, m):
        super().__init__(); self.m = m
    def forward(self, frames):                 # frames (1,T,1,88,88) normalisiert, T variabel (ohne Auffüllen!)
        x = self.m.frontend(frames)
        x = self.m.proj_encoder(x)
        x, _ = self.m.encoder(x, None)
        return x, torch.log_softmax(self.m.ctc.ctc_lo(x), dim=-1)


class Decoder(torch.nn.Module):
    def __init__(self, m):
        super().__init__(); self.d = m.decoder
        self.register_buffer("causal", torch.tril(torch.ones(L, L, dtype=torch.bool)).unsqueeze(0))
    def forward(self, tokens, memory, mask):    # tokens (B,L) int32, memory (B,T,768), mask (B,T)
        x = self.d.embed(tokens.long())
        tm, mm = self.causal, (mask > 0.5).unsqueeze(1)
        for layer in self.d.decoders:
            x, tm, memory, mm = layer(x, tm, memory, mm)
        x = self.d.after_norm(x)
        return torch.log_softmax(self.d.output_layer(x), dim=-1)


def convert(module, inputs, ct_inputs, outputs, name, quantize=True):
    with torch.no_grad():
        traced = torch.jit.trace(module, inputs)
    ml = ct.convert(traced, inputs=ct_inputs, outputs=outputs, convert_to="mlprogram",
                    minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
    from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
    if quantize: ml = linear_quantize_weights(ml, OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric")))
    ml.short_description = "Auto-AVSR (Ma et al. 2023), englisches Lippenlesen – nur privat/Forschung (LRS3)."
    path = os.path.join(OUT, name + ".mlpackage")
    ml.save(path); print("gespeichert", path)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "avsr_vocab.txt"), "w", encoding="utf8") as f:
        f.write("\n".join(tokens) + "\n")
    enc = Encoder(model).eval()
    # Auffüllen + Maske verfälscht die Ausgabe (Faltungen sehen die Nullbilder) → variable Länge
    convert(enc, (torch.randn(1, 100, 1, 88, 88),),
            [ct.TensorType("frames", shape=(1, ct.RangeDim(lower_bound=8, upper_bound=T, default=100), 1, 88, 88))],
            [ct.TensorType("encoded"), ct.TensorType("ctc")], "AVSREncoder")
    dec = Decoder(model).eval()
    convert(dec, (torch.zeros(B, L, dtype=torch.int32), torch.randn(B, T, 768), torch.ones(B, T)),
            [ct.TensorType("tokens", shape=(B, L), dtype=np.int32), ct.TensorType("memory", shape=(B, T, 768)),
             ct.TensorType("mask", shape=(B, T))],
            [ct.TensorType("logp")], "AVSRDecoder")
