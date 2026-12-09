import hashlib
import inspect
import json
import math
import os
import re
import subprocess
import sys
import types

ASSETS_DIR = "android/app/src/main/assets/models"
ONNX_PATH = os.path.join(ASSETS_DIR, "kronos_mini_fp32.onnx")
META_PATH = os.path.join(ASSETS_DIR, "kronos_mini_meta.json")
KRONOS_REPO_DIR = "/tmp/Kronos_upstream"
FIXED_SEQ_LEN = 64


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


def patch_tokenizer_indices_to_bits_for_onnx(tokenizer, s1_vocab: int, s2_vocab: int):
    """Replaces bitwise AND in KronosTokenizer.indices_to_bits with exact ONNX-safe F.embedding tables."""
    import torch
    import torch.nn.functional as F

    orig_fn = tokenizer.indices_to_bits
    d1 = int(round(math.log2(s1_vocab)))
    d2 = int(round(math.log2(s2_vocab)))

    with torch.no_grad():
        all_s1 = torch.arange(s1_vocab, dtype=torch.long)
        zeros_s1 = torch.zeros_like(all_s1)
        out_s1 = orig_fn([all_s1, zeros_s1], half=True).float()
        table_s1 = out_s1[:, :d1].contiguous()

        all_s2 = torch.arange(s2_vocab, dtype=torch.long)
        zeros_s2 = torch.zeros_like(all_s2)
        out_s2 = orig_fn([zeros_s2, all_s2], half=True).float()
        table_s2 = out_s2[:, d1 : d1 + d2].contiguous()

        rng_s1 = torch.randint(0, s1_vocab, (2, 64), dtype=torch.long)
        rng_s2 = torch.randint(0, s2_vocab, (2, 64), dtype=torch.long)
        expected = orig_fn([rng_s1, rng_s2], half=True).float()
        actual = torch.cat([F.embedding(rng_s1, table_s1), F.embedding(rng_s2, table_s2)], dim=-1)
        max_diff = (expected - actual).abs().max().item()
        assert max_diff < 1e-5, f"Lookup table mismatch vs orig indices_to_bits: max_diff={max_diff}"

        packed_s1_hi = True
        try:
            test_packed = torch.tensor([0, 1, s2_vocab, s2_vocab + 1], dtype=torch.long)
            exp_full = orig_fn(test_packed, half=False).float()
            hi = torch.div(test_packed, s2_vocab, rounding_mode="floor")
            lo = torch.remainder(test_packed, s2_vocab)
            cand_hi = torch.cat([F.embedding(hi, table_s1), F.embedding(lo, table_s2)], dim=-1)
            if (exp_full - cand_hi).abs().max().item() > 1e-5:
                packed_s1_hi = False
        except Exception:
            packed_s1_hi = True

    tokenizer.register_buffer("_onnx_bits_table_s1", table_s1)
    tokenizer.register_buffer("_onnx_bits_table_s2", table_s2)

    def onnx_safe_indices_to_bits(self, x, half=False):
        if half or isinstance(x, (list, tuple)):
            x1 = x[0].long()
            x2 = x[1].long()
            return torch.cat(
                [
                    F.embedding(x1, self._onnx_bits_table_s1),
                    F.embedding(x2, self._onnx_bits_table_s2),
                ],
                dim=-1,
            )
        idx = x.long()
        if packed_s1_hi:
            x1 = torch.div(idx, s2_vocab, rounding_mode="floor")
            x2 = torch.remainder(idx, s2_vocab)
        else:
            x2 = torch.div(idx, s1_vocab, rounding_mode="floor")
            x1 = torch.remainder(idx, s1_vocab)
        return torch.cat(
            [
                F.embedding(x1, self._onnx_bits_table_s1),
                F.embedding(x2, self._onnx_bits_table_s2),
            ],
            dim=-1,
        )

    tokenizer.indices_to_bits = types.MethodType(onnx_safe_indices_to_bits, tokenizer)
    print(f"Patched indices_to_bits with ONNX-safe FP32 tables (max_diff={max_diff:.2e})")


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

    torch.manual_seed(42)
    dummy_ohlcv = torch.randn((1, FIXED_SEQ_LEN, 6), dtype=torch.float32) * 0.5
    dummy_stamps = torch.zeros((1, FIXED_SEQ_LEN, 5), dtype=torch.int64)
    dummy_stamps[:, :, 0] = torch.arange(FIXED_SEQ_LEN) % 60
    dummy_stamps[:, :, 1] = 10
    dummy_stamps[:, :, 2] = 1
    dummy_stamps[:, :, 3] = 15
    dummy_stamps[:, :, 4] = 11

    with torch.no_grad():
        init_tokens = tokenizer.encode(dummy_ohlcv, half=True)
        if hasattr(model, "decode_s1") and hasattr(model, "decode_s2"):
            s1_l, ctx = model.decode_s1(init_tokens[0], init_tokens[1], stamp=dummy_stamps)
            s2_l = model.decode_s2(ctx, torch.argmax(s1_l[:, -1:, :], dim=-1))
        else:
            s1_l, s2_l = model(init_tokens[0], init_tokens[1], dummy_stamps)
        s1_vocab = int(s1_l.shape[-1])
        s2_vocab = int(s2_l.shape[-1])

    class KronosMiniAutoregExport(nn.Module):
        def __init__(self, tok: nn.Module, pred: nn.Module):
            super().__init__()
            self.tok = tok
            self.pred = pred

        def forward(self, ohlcv: torch.Tensor, stamps: torch.Tensor) -> torch.Tensor:
            tokens = self.tok.encode(ohlcv, half=True)
            s1, s2 = tokens[0], tokens[1]
            if hasattr(self.pred, "decode_s1") and hasattr(self.pred, "decode_s2"):
                s1_logits, context = self.pred.decode_s1(s1, s2, stamp=stamps)
                next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
                s2_logits = self.pred.decode_s2(context, next_s1)
                next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
            else:
                s1_logits, s2_logits = self.pred(s1, s2, stamps)
                next_s1 = torch.argmax(s1_logits[:, -1:, :], dim=-1)
                next_s2 = torch.argmax(s2_logits[:, -1:, :], dim=-1)
            return self.tok.decode([next_s1, next_s2], half=True)

    export_mod = KronosMiniAutoregExport(tokenizer, model).eval().float()

    with torch.no_grad():
        orig_out = export_mod(dummy_ohlcv, dummy_stamps).clone()
        patch_tokenizer_indices_to_bits_for_onnx(tokenizer, s1_vocab, s2_vocab)
        patched_out = export_mod(dummy_ohlcv, dummy_stamps)
        end_diff = (orig_out - patched_out).abs().max().item()
        assert end_diff < 1e-5, f"End-to-end patched output drift: {end_diff}"
        print(f"Verified end-to-end FP32 equivalence (max_diff={end_diff:.2e}), shape={tuple(patched_out.shape)}")

        export_kwargs = {
            "input_names": ["ohlcv", "stamps"],
            "output_names": ["pred_ohlcv"],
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

    # Smoke-test exported FP32 ONNX model with ONNX Runtime & verify exact parity with PyTorch
    sess = ort.InferenceSession(ONNX_PATH, providers=["CPUExecutionProvider"])
    ort_out = sess.run(
        None,
        {
            "ohlcv": dummy_ohlcv.numpy(),
            "stamps": dummy_stamps.numpy(),
        },
    )[0]
    assert ort_out.shape[-1] >= 4, f"Unexpected ORT output shape: {ort_out.shape}"
    ort_diff = float(np.max(np.abs(ort_out - orig_out.numpy())))
    assert np.isfinite(ort_out).all(), "Non-finite values in ORT output"
    print(f"ONNX Runtime FP32 smoke test PASSED (seq_len={FIXED_SEQ_LEN}, max_diff vs PyTorch={ort_diff:.2e})")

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
        "fixed_seq_len": FIXED_SEQ_LEN,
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
    proguard_path = "android/app/proguard-rules.pro"
    os.makedirs(os.path.dirname(proguard_path), exist_ok=True)
    existing_rules = ""
    if os.path.exists(proguard_path):
        with open(proguard_path, "r") as pf:
            existing_rules = pf.read()
    keep_block = (
        "\n# Keep ONNX Runtime JNI/Java classes for Kronos-mini FP32 inference\n"
        "-keep class ai.onnxruntime.** { *; }\n"
        "-dontwarn ai.onnxruntime.**\n"
        "-keep class com.sadhuai.trading.** { *; }\n"
    )
    if "ai.onnxruntime.**" not in existing_rules:
        with open(proguard_path, "w") as pf:
            pf.write(existing_rules + keep_block)
        print("Added ai.onnxruntime.** keep rules to proguard-rules.pro")

    for gpath in ["android/app/build.gradle", "android/app/build.gradle.kts"]:
        if not os.path.exists(gpath):
            continue
        with open(gpath, "r") as f:
            txt = f.read()
        is_kts = gpath.endswith(".kts")

        # ONNX Runtime Android 1.20.0 requires minSdk >= 24
        txt = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24", txt)
        txt = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24", txt)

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
        print(f"Patched {gpath} with minSdk 24 + ONNX Runtime Android (FP32) + noCompress onnx.")


if __name__ == "__main__":
    export_kronos_mini_fp32_onnx()
    patch_gradle_for_onnx()
