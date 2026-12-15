"""End to end on a tiny budget: train -> evaluate -> export ONNX -> benchmark.

Small enough to run in seconds on a CPU. It proves the scripts fit together,
not that the model is any good.
"""

from __future__ import annotations

import getpass
import json
import socket

import pytest
from pcdoctor_analysis import synth

import benchmark
import evaluate
import export_onnx
import train
from dataset import DataConfig


@pytest.fixture(scope="module")
def trained(tmp_path_factory):
    out = tmp_path_factory.mktemp("out")
    config = DataConfig(n_series=45, seed=3, n_frames=1024)
    card = train.train(
        config, epochs=1, batch_size=32, width=8, seed=3, out_dir=out, log=lambda *_: None
    )
    return out, card


def test_train_writes_weights_and_card(trained):
    out, card = trained
    assert (out / "model.pt").is_file()
    on_disk = json.loads((out / "model_card.json").read_text())
    assert on_disk == json.loads(json.dumps(card))
    assert card["data"] == "synthetic" and card["seed"] == 3
    assert "SYNTHETIC" in card["IMPORTANT"]
    for part in ("train", "val", "test"):
        assert card["sizes"][part]["windows"] > 0
    assert {"precision", "recall", "caught"} <= set(card["metrics_synthetic"]["test"])
    assert card["created"].endswith("Z")


def test_train_is_repeatable(trained, tmp_path):
    out, card = trained
    config = DataConfig.from_dict(card["data_config"])
    again = train.train(
        config, epochs=1, batch_size=32, width=8, seed=3, out_dir=tmp_path, log=lambda *_: None
    )
    assert again["metrics_synthetic"] == card["metrics_synthetic"]
    # The README promises the same weights, not only the same scores.
    import torch

    first = torch.load(out / "model.pt", weights_only=True)["state_dict"]
    second = torch.load(tmp_path / "model.pt", weights_only=True)["state_dict"]
    assert first.keys() == second.keys()
    assert all(torch.equal(first[k], second[k]) for k in first)


def test_evaluate_scores_model_and_rule_on_the_same_windows(trained, tmp_path):
    out, _ = trained
    lines = []
    assert evaluate.main(["--out", str(out), "--cases", str(tmp_path)], log=lines.append) == 0
    report = json.loads((out / "eval.json").read_text())
    syn = report["synthetic"]
    assert syn["PLUMBING_CHECK_ONLY"] is True
    assert syn["model"]["windows"] == syn["rule"]["windows"] > 0
    assert syn["model"]["stutter_windows"] == syn["rule"]["stutter_windows"]
    assert report["real"] == {"cases": 0}
    assert any("PLUMBING CHECK" in line for line in lines)


def test_evaluate_real_only_with_a_fake_case(trained, tmp_path):
    out, _ = trained
    for name, sample, label in [
        ("stutter", synth.stutter_vram(), {"expected": ["performance.stutter"]}),
        ("smooth", synth.healthy(), {"must_not": ["performance.stutter"]}),
    ]:
        folder = sample.write(tmp_path / name)
        (folder / "label.json").write_text(json.dumps(label))
    lines = []
    assert (
        evaluate.main(
            ["--out", str(out), "--cases", str(tmp_path), "--real-only"], log=lines.append
        )
        == 0
    )
    report = json.loads((out / "eval_real.json").read_text())
    assert "synthetic" not in report
    real = report["real"]
    assert real["cases"] == 2
    rows = {r["case"]: r for r in real["per_case"]["rows"]}
    # The analyzer's own sample cases: the rule must get them right on the whole capture.
    assert rows["real-stutter"]["rule"] is True and rows["real-smooth"]["rule"] is False


def test_export_onnx_matches_pytorch(trained):
    out, _ = trained
    assert export_onnx.main(["--out", str(out)], log=lambda *_: None) == 0
    check = json.loads((out / "onnx_check.json").read_text())
    assert check["match"] and check["max_abs_diff"] <= 1e-4


def test_benchmark_names_hardware_only(trained):
    out, _ = trained
    report = benchmark.run(out, batch_sizes=(1, 4), repeats=2, threads=[1, 2], log=lambda *_: None)
    assert {r["engine"] for r in report["results"]} == {"pytorch", "onnxruntime"}
    # Both engines are timed doing the same work, copies included.
    assert "copied" in report["timing_includes"]
    for r in report["results"]:
        assert r["median_ms"] > 0 and r["p95_ms"] >= r["median_ms"]
    assert set(report["machine"]) == {
        "cpu_model",
        "logical_cores",
        "physical_cores",
        "ram_gb",
        "gpu_model",
        "os",
        "arch",
    }
    text = (out / "benchmark.json").read_text()
    for private in (socket.gethostname(), getpass.getuser()):
        if len(private) >= 3:
            assert private not in text


def test_a_cpu_fallback_is_never_timed_as_gpu(trained):
    # This build has no CUDA provider. Asked for it, ONNX Runtime warns and
    # runs on the CPU; the benchmark must refuse to time that as GPU.
    out, _ = trained
    data = benchmark.to_windows(
        benchmark.make_synthetic(2, seed=7, n_frames=benchmark.WINDOW * 2), benchmark.WINDOW
    ).frames
    with pytest.raises(benchmark.EngineUnavailable):
        benchmark.bench_onnx(out / "model.onnx", data, 1, "CUDAExecutionProvider", 2, 1)


def test_an_engine_that_cannot_run_is_recorded_and_the_rest_still_run(trained, monkeypatch):
    import onnxruntime as ort

    out, _ = trained
    # As on a PC where onnxruntime-gpu is installed but CUDA does not load.
    monkeypatch.setattr(
        ort,
        "get_available_providers",
        lambda: ["CUDAExecutionProvider", "CPUExecutionProvider"],
    )
    report = benchmark.run(out, batch_sizes=(1, 4), repeats=2, threads=[1], log=lambda *_: None)
    failed = [r for r in report["results"] if "error" in r]
    assert [(r["engine"], r["device"]) for r in failed] == [
        ("onnxruntime", "CUDAExecutionProvider")
    ]
    assert "EngineUnavailable" in failed[0]["error"]
    assert report["gpu_tested"] is False
    timed = [r for r in report["results"] if "error" not in r]
    assert {(r["engine"], r["device"]) for r in timed} == {
        ("pytorch", "cpu"),
        ("onnxruntime", "CPUExecutionProvider"),
    }
    assert report["software"]["onnxruntime_providers"][0] == "CUDAExecutionProvider"


def test_onnx_cuda_libraries_are_loaded_from_the_nvidia_packages(monkeypatch):
    calls = []

    class FakeOrt:
        @staticmethod
        def get_available_providers():
            return ["CUDAExecutionProvider", "CPUExecutionProvider"]

        @staticmethod
        def preload_dlls(**kwargs):
            calls.append(kwargs)

    assert "NVIDIA pip packages" in benchmark.load_onnx_cuda_libraries(FakeOrt)
    assert calls == [{"directory": ""}]

    class NoCuda(FakeOrt):
        @staticmethod
        def get_available_providers():
            return ["CPUExecutionProvider"]

    assert benchmark.load_onnx_cuda_libraries(NoCuda) is None

    class Old:
        @staticmethod
        def get_available_providers():
            return ["CUDAExecutionProvider"]

    assert "older than 1.21" in benchmark.load_onnx_cuda_libraries(Old)

    class Broken(FakeOrt):
        @staticmethod
        def preload_dlls(**kwargs):
            raise OSError("cudnn64_9.dll not found")

    assert "OSError: cudnn64_9.dll not found" in benchmark.load_onnx_cuda_libraries(Broken)


def test_model_card_states_the_label_the_code_uses(trained):
    # The card's label must name all three conditions stutter_frames applies,
    # the 100 ms floor included (it was missing until 2026-12-15).
    import numpy as np

    from dataset import stutter_frames

    _, card = trained
    text = card["label_definition"]
    assert ">= 2x" in text and ">= 8 ms longer" in text and ">= 100 ms" in text
    assert "1000 ms" in text
    # And the code really has that floor: 2x and 8 ms over, but under 100 ms.
    assert not stutter_frames(np.array([99.0]), np.array([40.0]))[0]
    assert stutter_frames(np.array([100.0]), np.array([40.0]))[0]


def test_benchmark_batches_hold_exactly_the_windows_they_say():
    # Long gaps are removed before windowing, so a series can give fewer
    # windows than 8; a batch of 1000 once held only 998.
    for n in (1, 256, 1000):
        data = benchmark.bench_inputs(n)
        assert data.shape == (n, benchmark.WINDOW)


def test_benchmark_checks_every_engines_answers(trained):
    import numpy as np

    out, _ = trained
    report = benchmark.run(out, batch_sizes=(1, 3), repeats=1, threads=[1], log=lambda *_: None)
    for r in report["results"]:
        assert "error" not in r and r["max_abs_diff"] <= benchmark.ANSWER_ATOL
        assert "logits" not in r  # the answers are checked, not written out
    ref = np.zeros(3)
    assert benchmark.check_answers(np.full(3, 0.001), ref) == pytest.approx(0.001)
    for wrong in (np.full(3, 0.5), np.array([0.0, 0.0, np.nan]), np.zeros(2)):
        with pytest.raises(benchmark.EngineUnavailable):
            benchmark.check_answers(wrong, ref)


def test_a_stale_onnx_file_is_not_timed_as_the_model(trained, tmp_path):
    # An ONNX file from other weights gives other answers: listed as not run.
    import shutil

    import torch

    import model as frame_model

    out, _ = trained
    shutil.copy(out / "model.pt", tmp_path / "model.pt")
    torch.manual_seed(99)
    export_onnx.export(frame_model.FrameCNN(width=8), tmp_path / "model.onnx")
    report = benchmark.run(tmp_path, batch_sizes=(2,), repeats=1, threads=[1], log=lambda *_: None)
    failed = [r for r in report["results"] if "error" in r]
    assert [r["engine"] for r in failed] == ["onnxruntime"]
    assert "differ from PyTorch" in failed[0]["error"]


def test_benchmark_refuses_zero_repeats():
    with pytest.raises(ValueError):
        benchmark.time_calls(lambda: None, 0)


def test_onnx_check_covers_edge_inputs_and_catches_a_different_model(trained, tmp_path):
    import numpy as np
    import torch

    import model as frame_model

    out, _ = trained
    net = frame_model.load(str(out / "model.pt"))
    export_onnx.export(net, tmp_path / "same.onnx")
    result = export_onnx.check(net, tmp_path / "same.onnx")
    assert result["match"] and isinstance(result["opset"], int)
    edges = export_onnx.edge_windows()
    assert edges.shape[0] == 4 and result["windows"] >= 4
    assert np.isfinite(frame_model.predict_logits(net, edges)).all()
    # Other weights in the file: the check must say MISMATCH.
    torch.manual_seed(5)
    export_onnx.export(frame_model.FrameCNN(width=8), tmp_path / "other.onnx")
    assert not export_onnx.check(net, tmp_path / "other.onnx")["match"]
