"""SFace (OpenCV-Modellzoo, Apache-2.0) → Core ML für OSKARs Gesichtserkennung.

    python3 -m venv .venv && .venv/bin/pip install onnx onnxruntime onnx2torch coremltools torch numpy
    curl -L -o face_recognition_sface_2021dec.onnx \
      https://github.com/opencv/opencv_zoo/raw/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx
    .venv/bin/python convert.py face_recognition_sface_2021dec.onnx ../../OSKAR/Resources/FaceID/SFace.mlpackage

Eingabe: ausgerichtetes Gesicht 112×112, RGB, Werte 0…255 (wie cv2.dnn.blobFromImage(img, 1, (112,112), 0, swapRB=True)).
Ausgabe: 128 Merkmale; gleiche Person ⇔ Kosinus-Ähnlichkeit hoch (OpenCV-Grenze 0,363).
"""
import sys
import numpy as np
import onnx
import onnxruntime as ort
import torch
import coremltools as ct
from onnx2torch import convert

src, dst = sys.argv[1], sys.argv[2]
model = onnx.load(src)
inp = model.graph.input[0]
print("Eingang:", inp.name, [d.dim_value for d in inp.type.tensor_type.shape.dim], "Ausgang:", model.graph.output[0].name)

net = convert(model).eval()
x = torch.rand(1, 3, 112, 112) * 255
traced = torch.jit.trace(net, x)
ml = ct.convert(
    traced,
    inputs=[ct.TensorType(name="data", shape=(1, 3, 112, 112), dtype=np.float32)],
    outputs=[ct.TensorType(name="feature", dtype=np.float32)],
    minimum_deployment_target=ct.target.macOS14,
    compute_precision=ct.precision.FLOAT16,
)
ml.short_description = "SFace Gesichtsmerkmale (OpenCV-Modellzoo, Apache-2.0)"
ml.save(dst)

# Abgleich mit dem Original
sess = ort.InferenceSession(src)
worst = 1.0
for _ in range(5):
    a = (np.random.rand(1, 3, 112, 112) * 255).astype(np.float32)
    ref = sess.run(None, {inp.name: a})[0].ravel()
    got = np.array(ml.predict({"data": a})["feature"]).ravel()
    cos = float(ref @ got / np.linalg.norm(ref) / np.linalg.norm(got))
    worst = min(worst, cos)
print(f"Übereinstimmung mit ONNX (Kosinus, schlechtester von 5): {worst:.5f}")
