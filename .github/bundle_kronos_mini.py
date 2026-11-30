import hashlib
import json
import os
import re
import subprocess
import sys

ASSETS_DIR = "android/app/src/main/assets/models"
ONNX_PATH = os.path.join(ASSETS_DIR, "kronos_mini_fp32.onnx")
META_PATH = os.path.join(ASSETS_DIR, "kronos_mini_meta.json")
KRONOS_REPO_DIR = "/tmp/Kronos_upstream"


def ensure_python_deps():
    pkgs = ["torch", "onnx", "safetensors", "huggingface_hub", "einops"]
    subprocess.run(
        [sys.executable, "-m", "pip", "install", "--quiet", "--upgrade", *pkgs],
        check=True,
    )


def clone_kronos_repo():
    if not os.path.exists(KRONOS_REPO_DIR):
        subprocess.run(
            [
                "git",
                "clone",
                "--depth",
                "1",
                "https://github.com/shiyu-coder/Kronos.git",
                KRONOS_REPO_DIR,
            ],
            check=True,
        )
    if KRONOS_REPO_DIR not in sys.path:
        sys.path.insert(0, KRONOS_REPO_DIR)


def export_kronos_mini_fp32_onnx():
    os.makedirs(ASSETS_DIR, exist_ok=True)
    ensure_python_deps()
    clone_kronos_repo()

    import torch
    import torch.nn as nn
    from model import Kronos, KronosTokenizer

    print("Downloading official NeoQuasar/Kronos-Tokenizer-2k & NeoQuasar/Kronos-mini (FP32)...")
    tokenizer = KronosTokenizer.from_pretrained("NeoQuasar/Kronos-Tokenizer-2k")
    model = Kronos.from_pretrained("NeoQuasar/Kronos-mini")
    tokenizer.eval().float()
    model.eval().float()

    class KronosMiniFp32Module(nn.Module):
        """End-to-end FP32 wrapper: normalized OHLCV + time features -> discrete tokens -> next-bar OHLCV."""

        def __init__(self, tok: nn.Module, pred: nn.Module):
            super().__init__()
            self.tok = tok
            self.pred = pred

        def forward(self, ohlcv: torch.Tensor, stamps: torch.Tensor) -> torch.Tensor:
            # ohlcv: [1, T, 6] float32 (z-score normalized open, high, low, close, volume, amount)
            # stamps: [1, T, 5] int64 (minute, hour, weekday, day, month)
            z = self.tok.embed(ohlcv)
            for block in self.tok.encoder:
                z = block(z)
            quantized, _, indices = self.tok.quantize(z)
            # indices can be tuple (s1, s2) or packed tensor depending on upstream revision
            if isinstance(indices, (tuple, list)):
                s1, s2 = indices[0], indices[1]
            else:
                s1 = indices[..., 0]
                s2 = indices[..., 1]

            s1_logits, s2_logits = self.pred(s1, s2, stamps)
            next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
            next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)

            # Decode predicted (next_s1, next_s2) back to continuous normalized OHLCV
            dec_in = self.tok.indices_to_bits((next_s1, next_s2))
            for block in self.tok.decoder:
                dec_in = block(dec_in)
            pred_ohlcv = self.tok.head(dec_in)
            return pred_ohlcv

    wrapper = KronosMiniFp32Module(tokenizer, model).eval().float()

    dummy_ohlcv = torch.zeros((1, 32, 6), dtype=torch.float32)
    dummy_stamps = torch.zeros((1, 32, 5), dtype=torch.int64)

    with torch.no_grad():
        # Verify forward pass before ONNX export; adapt if upstream signature differs
        try:
            _ = wrapper(dummy_ohlcv, dummy_stamps)
            export_mod = wrapper
        except Exception as inner_err:
            print(f"Adapting wrapper to upstream Kronos forward signature: {inner_err}")

            class KronosMiniPredictorExport(nn.Module):
                def __init__(self, tok: nn.Module, pred: nn.Module):
                    super().__init__()
                    self.tok = tok
                    self.pred = pred

                def forward(self, ohlcv: torch.Tensor, stamps: torch.Tensor) -> torch.Tensor:
                    tokens = self.tok.encode(ohlcv, half=False)
                    s1, s2 = tokens[0], tokens[1]
                    s1_logits, s2_logits = self.pred(s1, s2, stamps)
                    next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
                    next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
                    return self.tok.decode([next_s1, next_s2], half=False)

            export_mod = KronosMiniPredictorExport(tokenizer, model).eval().float()
            _ = export_mod(dummy_ohlcv, dummy_stamps)

        torch.onnx.export(
            export_mod,
            (dummy_ohlcv, dummy_stamps),
            ONNX_PATH,
            input_names=["ohlcv", "stamps"],
            output_names=["pred_ohlcv"],
            dynamic_axes={
                "ohlcv": {1: "seq_len"},
                "stamps": {1: "seq_len"},
            },
            opset_version=17,
            do_constant_folding=True,
        )

    sha256 = hashlib.sha256()
    with open(ONNX_PATH, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            sha256.update(chunk)

    tok_params = sum(p.numel() for p in tokenizer.parameters())
    pred_params = sum(p.numel() for p in model.parameters())
    size_mb = round(os.path.getsize(ONNX_PATH) / (1024 * 1024), 2)

    meta = {
        "model_repo": "NeoQuasar/Kronos-mini",
        "tokenizer_repo": "NeoQuasar/Kronos-Tokenizer-2k",
        "precision": "FP32",
        "quantized_fp16": False,
        "tokenizer_params": tok_params,
        "predictor_params": pred_params,
        "total_params": tok_params + pred_params,
        "onnx_file": "models/kronos_mini_fp32.onnx",
        "onnx_size_mb": size_mb,
        "sha256": sha256.hexdigest(),
    }
    with open(META_PATH, "w") as f:
        json.dump(meta, f, indent=2)
    print(f"Bundled real Kronos-mini FP32 ONNX: {size_mb} MB ({meta['total_params']} params)")


def patch_gradle_for_onnx():
    for gpath in ["android/app/build.gradle", "android/app/build.gradle.kts"]:
        if not os.path.exists(gpath):
            continue
        with open(gpath, "r") as f:
            txt = f.read()
        is_kts = gpath.endswith(".kts")
        dep_line = (
            '    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.20.0")\n'
            if is_kts
            else "    implementation 'com.microsoft.onnxruntime:onnxruntime-android:1.20.0'\n"
        )
        if "onnxruntime-android" not in txt:
            if "dependencies {" in txt:
                txt = txt.replace("dependencies {\n", "dependencies {\n" + dep_line, 1)
            else:
                txt += "\ndependencies {\n" + dep_line + "}\n"

        if "noCompress" not in txt and "android {" in txt:
            nocomp = (
                '    androidResources {\n        noCompress += listOf("onnx")\n    }\n'
                if is_kts
                else "    aaptOptions {\n        noCompress 'onnx'\n    }\n"
            )
            txt = txt.replace("android {\n", "android {\n" + nocomp, 1)

        with open(gpath, "w") as f:
            f.write(txt)
        print(f"Patched {gpath} with ONNX Runtime Android (FP32) + noCompress onnx.")


if __name__ == "__main__":
    export_kronos_mini_fp32_onnx()
    patch_gradle_for_onnx()
