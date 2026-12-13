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
        f"ONNX Runtime {ort.__version__}, engines: {', '.join(ort.get_available_providers())}",
    ]


if __name__ == "__main__":
    print("\n".join(describe()))
