import hashlib
import inspect
import json
import math
import os
import subprocess
import sys
import types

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

        # Verify exact equivalence on 128 random (s1, s2) token pairs before patching
        rng_s1 = torch.randint(0, s1_vocab, (2, 64), dtype=torch.long)
        rng_s2 = torch.randint(0, s2_vocab, (2, 64), dtype=torch.long)
        expected = orig_fn([rng_s1, rng_s2], half=True).float()
        actual = torch.cat([F.embedding(rng_s1, table_s1), F.embedding(rng_s2, table_s2)], dim=-1)
        max_diff = (expected - actual).abs().max().item()
        assert max_diff < 1e-5, f"Lookup table mismatch vs orig indices_to_bits: max_diff={max_diff}"

        # Detect packing order for half=False calls as well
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
    print(f"Patched indices_to_bits with ONNX-safe FP32 tables: s1={tuple(table_s1.shape)}, s2={tuple(table_s2.shape)} (max_diff={max_diff:.2e})")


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
    dummy_stamps[:, :, 3] = 1
    dummy_stamps[:, :, 4] = 1

    # Detect exact s1/s2 vocab sizes from model forward pass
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
        print(f"Verified end-to-end FP32 numerical equivalence (max_diff={end_diff:.2e}), shape={tuple(patched_out.shape)}")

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
