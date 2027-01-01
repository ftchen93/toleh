#!/usr/bin/env python3
"""Turns the small model of Beat This! ("small0") into the Core ML model that Toleh uses.

You don't need this to build Toleh: the result is in TolehKit/Sources/TolehMedia/Resources/Beats.mlmodelc, with where it is
from and its licence next to it in Beats.txt. To run it anyway, set up an environment of its own first (Python 3.11; it was
last run with torch 2.7 and coremltools 9):

    pip install torch coremltools numpy einops rotary-embedding-torch https://github.com/CPJKU/beat_this/archive/main.zip
    python scripts/beats_model.py   # The first time, it downloads the authors' weights into ~/.cache/torch

Not one of the weights is changed. They stay 32-bit: with 16 bits the graphics chip gets it wrong, and 4 MB aren't worth that.
"""
import pathlib
import subprocess
import tempfile
import warnings

warnings.filterwarnings("ignore")

import coremltools as ct
import numpy as np
import rotary_embedding_torch
import torch
from beat_this.inference import load_model

# Half a minute at a time, 50 slices a second, 128 pitches each. The same as `span` and `Picture.bands` in Listener.swift.
SPAN, BANDS = 1500, 128
OUT = pathlib.Path(__file__).resolve().parent.parent / "TolehKit/Sources/TolehMedia/Resources"


def rotate(self, t, *_, **__):
    """Does what rotary_embedding_torch does, with the sines and cosines in two fixed tables. The original can't be converted."""
    n, d = t.shape[-2], t.shape[-1]
    f = self.freqs.detach()
    w = torch.arange(n, dtype=f.dtype)[:, None] * f[None]
    w = torch.stack((w, w), -1).reshape(n, d)
    c, s = torch.tensor(w.cos().numpy())[None, None], torch.tensor(w.sin().numpy())[None, None]
    x = t.reshape(t.shape[0], t.shape[1], n, d // 2, 2)
    half = torch.stack((-x[..., 1], x[..., 0]), -1).reshape(t.shape[0], t.shape[1], n, d)
    return t * c + half * s


class Both(torch.nn.Module):
    """Beats and the starts of bars in one output."""

    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, x):
        r = self.model(x)
        return torch.stack((r["beat"], r["downbeat"]), -1)


def main():
    model = load_model("small0", "cpu")
    x = torch.rand(1, SPAN, BANDS) * 5
    with torch.no_grad():
        before = model(x)
        rotary_embedding_torch.RotaryEmbedding.rotate_queries_or_keys = rotate
        both = Both(model).eval()
        after = both(x)
        off = max(float((before["beat"] - after[..., 0]).abs().max()), float((before["downbeat"] - after[..., 1]).abs().max()))
        assert off < 1e-3, f"Rewritten, it no longer says the same: {off}"
        traced = torch.jit.trace(both, x, check_trace=False)
    c = ct.convert(
        traced,
        inputs=[ct.TensorType(name="spectrogram", shape=(1, SPAN, BANDS), dtype=np.float32)],
        outputs=[ct.TensorType(name="beats", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.macOS15,
    )
    c.author = "Francesco Foscarin, Jan Schlüter, Gerhard Widmer (Beat This!, ISMIR 2024)"
    c.license = "MIT, Copyright (c) 2024 Institute of Computational Perception, JKU Linz, Austria"
    c.short_description = "Where the beats of a song are, and which of them start a bar."
    c.version = "small0"
    with tempfile.TemporaryDirectory() as folder:
        package = f"{folder}/Beats.mlpackage"
        c.save(package)
        got = ct.models.MLModel(package, compute_units=ct.ComputeUnit.CPU_ONLY).predict({"spectrogram": x.numpy()})["beats"]
        off = float(np.abs(got - after.numpy()).max())
        assert off < 0.01, f"Converted, it no longer says the same: {off}"
        subprocess.run(["xcrun", "coremlcompiler", "compile", package, str(OUT)], check=True)
    print(f"Made {OUT / 'Beats.mlmodelc'} (at most {off:.5f} from the original)")


if __name__ == "__main__":
    main()
