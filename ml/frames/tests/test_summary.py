"""summary.py: benchmark.json -> a markdown table for docs/results.md."""

from __future__ import annotations

import json

import summary

REPORT = {
    "date": "2026-12-13T10:00:00Z",
    "machine": {
        "cpu_model": "AMD Ryzen 7 9800X3D 8-Core Processor",
        "logical_cores": 16,
        "ram_gb": 31.6,
        "gpu_model": "NVIDIA GeForce RTX 5080",
        "os": "Windows",
    },
    "software": {
        "python": "3.13.1",
        "torch": "2.9.0+cu128",
        "torch_cuda": "12.8",
        "onnxruntime": "1.23.0",
    },
    "gpu_tested": True,
    "results": [
        {
            "engine": "pytorch",
            "device": "cpu",
            "threads": 1,
            "batch": 1,
            "median_ms": 0.125,
            "p95_ms": 0.17,
            "repeats": 200,
        },
        {
            "engine": "pytorch",
            "device": "cpu",
            "threads": 1,
            "batch": 256,
            "median_ms": 46.97,
            "p95_ms": 49.9,
            "repeats": 200,
        },
        {
            "engine": "pytorch",
            "device": "cuda",
            "threads": 1,
            "batch": 1,
            "median_ms": 0.3,
            "p95_ms": 0.4,
            "repeats": 200,
        },
        {
            "engine": "onnxruntime",
            "device": "CUDAExecutionProvider",
            "threads": 1,
            "error": "EngineUnavailable: x",
        },
    ],
}


def test_markdown_has_a_row_per_engine_and_a_column_per_batch():
    text = summary.markdown(REPORT)
    assert "| Engine | Device | Threads | Batch 1 | Batch 256 |" in text
    assert "| pytorch | cpu | 1 | 0.125 (0.170) | 47.0 (49.9) |" in text
    assert "| pytorch | cuda | 1 | 0.300 (0.400) | - |" in text
    assert "RTX 5080" in text and "CUDA 12.8" in text and "GPU timed:** yes" in text
    # The engine that did not run is named with its reason, never as a row.
    assert "- onnxruntime on CUDAExecutionProvider, 1 thread(s): EngineUnavailable: x" in text
    assert "| onnxruntime | CUDAExecutionProvider" not in text
    with_note = dict(
        REPORT,
        software=dict(REPORT["software"], onnxruntime_cuda_libraries="preload_dlls failed: x"),
    )
    assert "- ONNX Runtime's CUDA libraries: preload_dlls failed: x" in summary.markdown(with_note)


def test_main_writes_the_markdown_next_to_the_report(tmp_path, capsys):
    report = tmp_path / "benchmark.json"
    report.write_text(json.dumps(REPORT), encoding="utf-8")
    assert summary.main(["--report", str(report)]) == 0
    assert (tmp_path / "benchmark.md").read_text(encoding="utf-8") == summary.markdown(REPORT)
    assert "wrote" in capsys.readouterr().out


def test_an_engine_that_stopped_part_way_is_not_said_never_to_have_run():
    # PyTorch on CUDA timed batch 1, then failed at batch 256: its row has a
    # cell, and the note names the batch it stopped at.
    report = dict(
        REPORT,
        results=[
            *REPORT["results"],
            {
                "engine": "pytorch",
                "device": "cuda",
                "threads": 1,
                "batch": 256,
                "error": "OutOfMemoryError: y",
            },
        ],
    )
    text = summary.markdown(report)
    assert "| pytorch | cuda | 1 | 0.300 (0.400) | - |" in text
    assert "- pytorch on cuda, 1 thread(s), from batch 256 on" in text
    assert "OutOfMemoryError: y" in text
    # An engine with no timed cell gets no "from batch" note.
    assert "CUDAExecutionProvider, 1 thread(s): EngineUnavailable" in text
