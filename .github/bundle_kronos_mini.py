import hashlib
import inspect
import json
import os
import subprocess
import sys

ASSETS_DIR = "android/app/src/main/assets/models"
ONNX_PATH = os.path.join(ASSETS_DIR, "kronos_mini_fp32.onnx")
META_PATH = os.path.join(ASSETS_DIR, "kronos_mini_meta.json")
KRONOS_REPO_DIR = "/tmp/Kronos_upstream"


def ensure_python_deps():
    subprocess.run(
        [
            sys.executable,
            "-m",
            "pip",
            "install",
            "--quiet",
            "--index-url",
            "https://download.pytorch.org/whl/cpu",
            "torch",
        ],
        check=True,
    )
    subprocess.run(
        [
            sys.executable,
            "-m",
            "pip",
            "install",
            "--quiet",
            "onnx",
            "onnxruntime",
            "safetensors",
            "huggingface_hub",
            "einops",
            "numpy",
            "pandas",
            "tqdm",
            "scipy",
        ],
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

    import numpy as np
    import onnxruntime as ort
    import torch
    import torch.nn as nn
    from model import Kronos, KronosTokenizer

    print("Downloading official NeoQuasar/Kronos-Tokenizer-2k & NeoQuasar/Kronos-mini (FP32)...")
    tokenizer = KronosTokenizer.from_pretrained("NeoQuasar/Kronos-Tokenizer-2k")
    model = Kronos.from_pretrained("NeoQuasar/Kronos-mini")
    tokenizer.eval().float()
    model.eval().float()

    dummy_ohlcv = torch.zeros((1, 32, 6), dtype=torch.float32)
    dummy_stamps = torch.zeros((1, 32, 5), dtype=torch.int64)
    dummy_stamps[:, :, 3] = 1  # day 1..31
    dummy_stamps[:, :, 4] = 1  # month 1..12

    class KronosMiniAutoregExport(nn.Module):
        def __init__(self, tok: nn.Module, pred: nn.Module, pass_stamp: bool):
            super().__init__()
            self.tok = tok
            self.pred = pred
            self.pass_stamp = pass_stamp

        def forward(self, ohlcv: torch.Tensor, stamps: torch.Tensor) -> torch.Tensor:
            tokens = self.tok.encode(ohlcv, half=True)
            s1, s2 = tokens[0], tokens[1]
            if hasattr(self.pred, "decode_s1") and hasattr(self.pred, "decode_s2"):
                if self.pass_stamp:
                    s1_logits, context = self.pred.decode_s1(s1, s2, stamp=stamps)
                else:
                    s1_logits, context = self.pred.decode_s1(s1, s2)
                next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
                s2_logits = self.pred.decode_s2(context, next_s1)
                next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
            else:
                if self.pass_stamp:
                    s1_logits, s2_logits = self.pred(s1, s2, stamps)
                else:
                    s1_logits, s2_logits = self.pred(s1, s2)
                next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
                next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
            return self.tok.decode([next_s1, next_s2], half=True)

    class KronosMiniForwardExport(nn.Module):
        def __init__(self, tok: nn.Module, pred: nn.Module, pass_stamp: bool):
            super().__init__()
            self.tok = tok
            self.pred = pred
            self.pass_stamp = pass_stamp

        def forward(self, ohlcv: torch.Tensor, stamps: torch.Tensor) -> torch.Tensor:
            tokens = self.tok.encode(ohlcv, half=True)
            s1, s2 = tokens[0], tokens[1]
            if self.pass_stamp:
                s1_logits, s2_logits = self.pred(s1, s2, stamps)
            else:
                s1_logits, s2_logits = self.pred(s1, s2)
            next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
            next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
            return self.tok.decode([next_s1, next_s2], half=True)

    export_mod = None
    last_err = None
    candidates = [
        ("autoreg decode_s1/s2 + stamp", KronosMiniAutoregExport(tokenizer, model, True)),
        ("autoreg decode_s1/s2 no-stamp", KronosMiniAutoregExport(tokenizer, model, False)),
        ("forward + stamp", KronosMiniForwardExport(tokenizer, model, True)),
        ("forward no-stamp", KronosMiniForwardExport(tokenizer, model, False)),
    ]

    with torch.no_grad():
        for name, mod in candidates:
            try:
                mod.eval().float()
                out = mod(dummy_ohlcv, dummy_stamps)
                if out is not None and out.shape[-1] >= 4:
                    print(f"Selected verified Kronos-mini wrapper: {name} -> shape {tuple(out.shape)}")
                    export_mod = mod
                    break
            except Exception as err:
                last_err = err
                print(f"Wrapper {name} skipped: {err}")

        if export_mod is None:
            raise RuntimeError(f"Could not trace NeoQuasar/Kronos-mini wrapper: {last_err}")

        export_kwargs = {
            "input_names": ["ohlcv", "stamps"],
            "output_names": ["pred_ohlcv"],
            "dynamic_axes": {
                "ohlcv": {1: "seq_len"},
                "stamps": {1: "seq_len"},
            },
            "opset_version": 17,
            "do_constant_folding": True,
        }
        if "dynamo" in inspect.signature(torch.onnx.export).parameters:
            export_kwargs["dynamo"] = False

        torch.onnx.export(
            export_mod,
            (dummy_ohlcv, dummy_stamps),
            ONNX_PATH,
            **export_kwargs,
        )

    # Smoke-test exported FP32 ONNX model directly with ONNX Runtime (verify dynamic seq_len=16 & 48)
    sess = ort.InferenceSession(ONNX_PATH, providers=["CPUExecutionProvider"])
    for seq in (16, 48):
        stamps_np = np.zeros((1, seq, 5), dtype=np.int64)
        stamps_np[:, :, 3] = 1
        stamps_np[:, :, 4] = 1
        out = sess.run(
            None,
            {
                "ohlcv": np.zeros((1, seq, 6), dtype=np.float32),
                "stamps": stamps_np,
            },
        )
        assert out[0].shape[-1] >= 4, f"Unexpected ORT output shape: {out[0].shape}"
    print("ONNX Runtime FP32 smoke test PASSED for seq_len=16 and seq_len=48.")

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
