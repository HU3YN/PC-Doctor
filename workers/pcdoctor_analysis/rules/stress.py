"""The CPU load test from the monitor (collector/Watch-PCDoctor.ps1).

Every work unit of the load test computes a fixed sequence of floating-point
and integer steps whose answer is known (worked out once when the test
starts) and compares the result bit for bit. A healthy CPU gets the same
answer every time; a wrong one means the CPU, or what it depends on (an
overclock or undervolt, memory, power delivery, heat), is not stable under
full load. The result is in manifest.json as ``stress_test``
(docs/run-format.md).
"""

from __future__ import annotations

import math
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

MAX_THREADS = 1024  # a list longer than this is not from the collector
# The kernels of load test version 2 (collector 1.0.9 from 2026-12-19):
# vector (Vector<T>, AVX2 on most PCs), vector4 (SSE) or scalar code.
LOADS = ("vector", "vector4", "scalar")


def _number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        number = float(value)
    except OverflowError:  # a 400-digit integer from a hostile upload
        return None
    return number if math.isfinite(number) else None


def _count(value: Any) -> int | None:
    number = _number(value)
    if number is None or number < 0 or number != int(number) or number > 1e15:
        return None
    return int(number)


def read_stress_test(run: RunData) -> dict[str, Any] | None:
    """The load test's figures, checked, or None when the run has none or the
    field is not the shape the collector writes (then nothing is judged)."""
    test = run.manifest.get("stress_test") if run.manifest else None
    if not isinstance(test, dict):
        return None
    errors = _count(test.get("errors"))
    seconds = _number(test.get("seconds"))
    if errors is None or seconds is None or seconds <= 0:
        return None
    threads = _count(test.get("threads"))
    if threads is not None and not 0 < threads <= MAX_THREADS:
        threads = None
    # The per-thread list only counts when it is the collector's shape: one
    # whole count per thread, adding up to the total. Anything else would
    # put "errors on 5 of 2 threads" (or errors on a clean run) in the text.
    per_thread_raw = test.get("errors_per_thread")
    per_thread: list[int] | None = None
    if isinstance(per_thread_raw, list) and 0 < len(per_thread_raw) <= MAX_THREADS:
        counts = [_count(v) for v in per_thread_raw]
        if (
            all(c is not None for c in counts)
            and sum(counts) == errors  # type: ignore[arg-type]
            and (threads is None or len(counts) == threads)
        ):
            per_thread = counts  # type: ignore[assignment]
    first = _number(test.get("first_error_seconds"))
    if first is not None and (first < 0 or errors == 0):
        first = None
    score = _number(test.get("units_per_second"))
    kind = test.get("kind")
    # Load test version 1 wrote no load_version; version 2 is a much heavier
    # load, so scores of different versions are not comparable.
    if "load_version" in test:
        version = _count(test.get("load_version"))
        if version is not None and not 0 < version < 1000:
            version = None
    else:
        version = 1
    load = test.get("load")
    lanes = _count(test.get("load_lanes"))
    return {
        "kind": kind if kind in ("cpu", "power") else "cpu",
        "seconds": seconds,
        "errors": errors,
        "threads": threads,
        "threads_with_errors": (
            sum(1 for c in per_thread if c > 0) if per_thread is not None else None
        ),
        "first_error_seconds": first,
        "units_per_second": score if score is not None and score > 0 else None,
        "stopped_early": test.get("stopped_early") is True,
        "peak_cpu_power_w": _number(test.get("peak_cpu_power_w")),
        "peak_gpu_power_w": _number(test.get("peak_gpu_power_w")),
        "load_version": version,
        "load": load if load in LOADS else None,
        "load_lanes": lanes if lanes is not None and 0 < lanes <= 64 else None,
    }


def _duration(seconds: float) -> str:
    if seconds < 90:
        return f"{seconds:.0f} seconds"
    return f"{seconds / 60:.0f} minutes"


@rule(
    "cpu.stress_errors",
    "cpu",
    "CPU load test errors",
    "The CPU load test got a wrong answer from a calculation with a known result: the CPU, "
    "its overclock or undervolt, memory or power is unstable under full load. A clean test "
    "is a note with the score.",
    "a CPU load test or power test from the monitor in the PC Doctor window",
)
def stress_errors(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = read_stress_test(run)
    if test is None:
        return None
    name = "power test" if test["kind"] == "power" else "CPU load test"
    title_name = "Power test" if test["kind"] == "power" else "CPU load test"
    length = _duration(test["seconds"])
    evidence = {k: v for k, v in test.items() if v is not None}
    score = test["units_per_second"]
    version = test["load_version"]
    version_text = f" (load test version {version})" if version is not None else ""
    score_text = (
        f" Score: {score:,.0f} work units per second{version_text}." if score is not None else ""
    )
    if test["errors"] == 0:
        early = (
            " It was stopped early, so it proves less than a full run."
            if (test["stopped_early"])
            else ""
        )
        return [
            Finding(
                code="cpu.stress_errors",
                category="cpu",
                severity=Severity.INFO,
                title=f"{title_name}: no calculation errors in {length}",
                summary=(
                    f"Every thread of the {name} checked each result against the known answer "
                    f"for {length} and found no mistakes.{score_text}{early} Read the heat and "
                    "throttling checks for the same run alongside this one: a CPU can calculate "
                    "correctly and still run too hot."
                ),
                next_checks=[
                    "Compare the score with the same PC after a repair (or a similar PC): a "
                    "much lower score at the same settings points at heat or power limits. "
                    "Only compare scores of the same load test version.",
                ],
                evidence=evidence,
            )
        ]
    first = test["first_error_seconds"]
    when = f", the first after {first:.0f} seconds" if first is not None else ""
    threads = test["threads_with_errors"]
    spread = f" on {threads} of {test['threads']} threads" if threads and test["threads"] else ""
    return [
        Finding(
            code="cpu.stress_errors",
            category="cpu",
            severity=Severity.CRITICAL,
            title=f"{title_name} found {test['errors']} calculation error(s)",
            summary=(
                f"The {name} got {test['errors']} wrong answer(s){spread}{when} from a "
                "calculation whose answer is known. A healthy PC never does this, at any "
                "temperature: the CPU is not stable under full load. The usual causes are an "
                "overclock or undervolt (including XMP/EXPO memory settings or motherboard "
                "'enhancement' options), memory errors, a weak or failing power supply or VRM, "
                "or heat. It explains random crashes, blue screens and corrupted files."
            ),
            next_checks=[
                "Load the BIOS defaults (or remove the overclock, undervolt and any Curve "
                "Optimizer or PBO changes), then run the test again.",
                "If it still fails, turn XMP/EXPO off and test once more; if that fixes it, "
                "the memory or its settings are the problem.",
                "Check the cooling: look at the CPU temperature in this run and reseat the "
                "cooler or replace the paste if it ran near its limit.",
                "Test the RAM (Windows Memory Diagnostic or MemTest86) one stick at a time.",
                "Check the power: a different known-good power supply, all CPU power cables "
                "seated; on an Intel 13th or 14th Gen CPU, update the BIOS first.",
            ],
            evidence=evidence,
        )
    ]
