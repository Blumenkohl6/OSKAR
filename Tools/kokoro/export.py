import json, sys, torch, onnx
from kokoro import KModel
from kokoro.model import KModelForONNX
M, O = sys.argv[1], sys.argv[2]
with open(f"{M}/config.json") as f: config = json.load(f)
with torch.no_grad():
    model = KModel(repo_id="x", model=f"{M}/model.pth", config=config, disable_complex=True).to("cpu").eval()
    x = torch.LongTensor([[0, *torch.randint(1, 100, (48,)).tolist(), 0]])
    torch.onnx.export(KModelForONNX(model), (x, torch.rand(1, 256), torch.rand(1)), f"{O}/model.onnx",
        input_names=["tokens", "style", "speed"], output_names=["audio"],
        dynamic_axes={"tokens": {1: "sequence_length"}, "audio": {0: "audio_length"}}, opset_version=14, dynamo=False)
style = torch.load(f"{M}/voices/thorsten.pt", weights_only=True, map_location="cpu")
print("style", tuple(style.shape), style.dtype)
open(f"{O}/voices.bin", "wb").write(style.numpy().astype("float32").tobytes())
with open(f"{O}/tokens.txt", "w", encoding="utf-8") as f:
    for k, i in config["vocab"].items(): f.write(f"{k} {i}\n")
m = onnx.load(f"{O}/model.onnx")
while len(m.metadata_props): m.metadata_props.pop()
for k, v in {"model_type": "kokoro", "language": "German", "has_espeak": 1, "sample_rate": 24000, "version": 2, "voice": "de",
             "style_dim": ",".join(map(str, style.shape)), "n_speakers": 1, "id2speaker": "0->thorsten", "speaker2id": "thorsten->0",
             "speaker_names": "thorsten", "model_url": "https://huggingface.co/Thorsten-Voice/Kokoro", "maintainer": "OSKAR (lokal konvertiert)",
             "comment": "Thorsten-Voice/Kokoro epoch 5, Apache-2.0"}.items():
    p = m.metadata_props.add(); p.key = k; p.value = str(v)
onnx.save(m, f"{O}/model.onnx")
print("ok")
