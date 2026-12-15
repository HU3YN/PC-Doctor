"""benchmark.json as a markdown table, ready for docs/results.md.

    python summary.py                 # reads out/benchmark.json, writes out/benchmark.md

One row per engine, device and thread count; one column per batch size, each
cell the median time per call with the p95 in brackets, in milliseconds.
Engines that could not run are listed under the table with the reason, so a
GPU that was not used is never mistaken for one that was.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _ms(value: float) -> str:
    return f"{value:.3f}" if value < 10 else f"{value:.1f}"


def markdown(report: dict) -> str:
    machine = report.get("machine", {})
    software = report.get("software", {})
    results = report.get("results", [])
    timed = [r for r in results if "error" not in r]
    failed = [r for r in results if "error" in r]
    batches = sorted({r["batch"] for r in timed})

    gpu = machine.get("gpu_model") or "no GPU found"
    lines = [
        f"### Model speed, {report.get('date', 'date unknown')}",
        "",
        f"- **Machine:** {machine.get('cpu_model', 'unknown CPU')} "
        f"({machine.get('logical_cores', '?')} logical cores), "
        f"{machine.get('ram_gb', '?')} GB RAM, {gpu}, {machine.get('os', '?')}",
        f"- **Software:** Python {software.get('python', '?')}, "
        f"PyTorch {software.get('torch', '?')}"
        + (f" (CUDA {software['torch_cuda']})" if software.get("torch_cuda") else "")
        + f", ONNX Runtime {software.get('onnxruntime', '?')}",
        f"- **GPU timed:** {'yes' if report.get('gpu_tested') else 'no'}",
        f"- **Repeats per cell:** {timed[0]['repeats'] if timed else '?'}",
        "",
        "Median time per call in ms, p95 in brackets.",
        "",
        "| Engine | Device | Threads | " + " | ".join(f"Batch {b}" for b in batches) + " |",
        "|---|---|---|" + "---|" * len(batches),
    ]
    rows: dict[tuple, dict[int, dict]] = {}
    for r in timed:
        rows.setdefault((r["engine"], r["device"], r["threads"]), {})[r["batch"]] = r
    for (engine, device, threads), cells in rows.items():
        values = [
            f"{_ms(cells[b]['median_ms'])} ({_ms(cells[b]['p95_ms'])})" if b in cells else "-"
            for b in batches
        ]
        lines.append(f"| {engine} | {device} | {threads} | " + " | ".join(values) + " |")
    if failed:
        lines += ["", "Did not run, or stopped:", ""]
        for r in failed:
            # An engine can time the small batches and then fail (out of
            # memory, wrong answers): its row then has cells, and saying it
            # "did not run" would be wrong. Name where it stopped.
            key = (r["engine"], r["device"], r["threads"])
            where = f"{r['engine']} on {r['device']}, {r['threads']} thread(s)"
            if key in rows and r.get("batch") is not None:
                where += f", from batch {r['batch']} on (smaller batches are in the table)"
            lines.append(f"- {where}: {r['error']}")
        loading = software.get("onnxruntime_cuda_libraries")
        if loading and any(r["device"] == "CUDAExecutionProvider" for r in failed):
            lines.append(f"- ONNX Runtime's CUDA libraries: {loading}")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--report", type=Path, default=HERE / "out" / "benchmark.json")
    parser.add_argument("--out", type=Path, help="default: benchmark.md next to the report")
    args = parser.parse_args(argv)
    report = json.loads(args.report.read_text(encoding="utf-8"))
    text = markdown(report)
    out = args.out or args.report.with_name("benchmark.md")
    out.write_text(text, encoding="utf-8")
    print(text)
    print(f"wrote {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
