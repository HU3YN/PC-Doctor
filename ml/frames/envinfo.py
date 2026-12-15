"""What this PC offers the benchmark: PyTorch and its CUDA, the GPU, and the
engines ONNX Runtime can use. Printed before timing, so a missing GPU shows
up at once. Hardware and versions only."""

from __future__ import annotations

import onnxruntime as ort
import torch


def describe() -> list[str]:
    cuda = torch.cuda.is_available()
    gpu = torch.cuda.get_device_name(0) if cuda else "none that PyTorch can use"
    return [
        f"PyTorch {torch.__version__} (CUDA build: {torch.version.cuda or 'no'})",
        f"GPU: {gpu}",
        onnx_line(ort.__version__, ort.get_available_providers()),
    ]


def onnx_line(version: str, providers: list[str]) -> str:
    """ONNX Runtime's engines. get_available_providers lists the engines the
    package was built with, not the ones that will load: CUDA is listed even
    when its libraries are missing, and ONNX Runtime then runs on the CPU
    (the owner's PC, 2026-12-13). Say so, so the list is not read as "GPU
    ready"; benchmark.py checks which engine really ran."""
    line = f"ONNX Runtime {version}, engines built in: {', '.join(providers)}"
    if "CUDAExecutionProvider" in providers:
        line += " (CUDA still has to load its libraries; benchmark.py checks that it did)"
    return line


if __name__ == "__main__":
    print("\n".join(describe()))
