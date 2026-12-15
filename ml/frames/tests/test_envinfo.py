"""envinfo.py: what the PC offers, without overclaiming the GPU."""

from __future__ import annotations

import envinfo


def test_a_listed_cuda_engine_is_not_reported_as_working():
    line = envinfo.onnx_line("1.32.0", ["CUDAExecutionProvider", "CPUExecutionProvider"])
    assert "built in" in line and "has to load" in line
    cpu = envinfo.onnx_line("1.32.0", ["CPUExecutionProvider"])
    assert "has to load" not in cpu and "CPUExecutionProvider" in cpu


def test_describe_runs_here():
    lines = envinfo.describe()
    assert lines[0].startswith("PyTorch ") and lines[2].startswith("ONNX Runtime ")
