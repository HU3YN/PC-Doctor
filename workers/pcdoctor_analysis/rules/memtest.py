"""The PC Doctor memory test (collector/Test-PCDoctorMemory.ps1).

Its result is the manifest's optional ``memory_test`` field
(docs/run-format.md). Every value in it is checked before use: a run is
untrusted input.
"""

from __future__ import annotations

import math
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

GIB = 1024**3
# The collector does not start a test on less than this (MemMinimumTestBytes
# in collector/PCDoctorMemoryTest.psm1): below it a clean result says little.
MIN_TESTED_BYTES = 256 * 1024**2
# A Quick test runs whole passes for at least 3 minutes (collector 1.0.9 and
# later). One pass on a modern PC takes seconds (14 GB in under 10 s on a
# DDR5 desktop), so a clean run shorter than this is weak evidence.
SHORT_TEST_SECONDS = 180

NEXT_STEPS_ON_ERRORS = [
    "Turn XMP/EXPO (or any memory overclock) off in the BIOS and run the test again. "
    "If it passes, the profile is not stable on this board: try a lower speed or "
    "looser timings, or update the BIOS.",
    "Test one stick at a time, in the slot the board manual lists first, to find the "
    "bad module. Then test a good stick in each slot to rule out a bad slot.",
    "Reseat every stick (power off, unplug, press until both clips click), and look "
    "for dirt or bent pins in the slots.",
    "Check that the modules are on the motherboard's QVL (its list of tested memory), "
    "especially for four sticks or high speeds.",
    "Replace the stick that fails on its own (RAM is usually under lifetime warranty).",
]


def _count(value: Any) -> int | None:
    """A whole number from 0 to 2**63, or None. JSON true/false is not a number,
    and a 400-digit integer would overflow float arithmetic."""
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 2**63:
        return None
    return value


def _number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    try:
        value = float(value)
    except OverflowError:  # a 400-digit integer from a hostile upload
        return None
    return value if math.isfinite(value) and value >= 0 else None


def _minutes(seconds: float) -> str:
    minutes = round(seconds / 60)
    return f"{minutes} minutes" if minutes != 1 else "1 minute"


def _gb(value: int | None) -> str:
    return f"{value / GIB:.1f} GB" if value else "an unknown amount of"


@rule(
    "memory.test_errors",
    "memory",
    "PC Doctor memory test",
    "The PC Doctor memory test read back values different from what it wrote: bad RAM, "
    "a bad slot, or memory settings the PC cannot run (XMP/EXPO, an overclock).",
    "a PC Doctor memory test run",
)
def memory_test_errors(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = run.manifest.get("memory_test")
    if not isinstance(test, dict):
        return None
    errors = _count(test.get("errors_total"))
    if errors is None:
        return None
    passes = _count(test.get("passes_completed")) or 0
    tested = _count(test.get("bytes_tested"))
    seconds = _number(test.get("duration_seconds"))
    stop = test.get("stop_reason") if isinstance(test.get("stop_reason"), str) else None
    by_pattern_raw = test.get("errors_by_pattern")
    by_pattern = {
        str(name)[:40]: number
        for name, raw in (by_pattern_raw.items() if isinstance(by_pattern_raw, dict) else [])
        if (number := _count(raw))
    }
    bits: list[int] = []
    for entry in test.get("error_bits") if isinstance(test.get("error_bits"), list) else []:
        if isinstance(entry, dict) and _count(entry.get("bit")) is not None:
            bit = entry["bit"]
            if bit < 64 and bit not in bits and _count(entry.get("count")):
                bits.append(bit)
    evidence: dict[str, Any] = {
        "errors_total": errors,
        "passes_completed": passes,
        "gb_tested": round(tested / GIB, 1) if tested else None,
        "duration_seconds": seconds,
        "stop_reason": stop,
    }
    if errors > 0:
        evidence["errors_by_pattern"] = dict(
            sorted(by_pattern.items(), key=lambda item: -item[1])[:10]
        )
        evidence["failing_bits"] = sorted(bits)[:16]
        if len(bits) in (1, 2):
            where = (
                f" Every failed read had the same {'bit' if len(bits) == 1 else 'two bits'} "
                f"wrong ({', '.join(str(b) for b in sorted(bits))}), which usually points at "
                "one chip on one stick or one contact, more than at settings."
            )
        elif len(bits) > 2:
            where = (
                f" {len(bits)}{' or more' if len(bits) >= 16 else ''} different data "
                "bits failed, which points as much at memory "
                "settings (XMP/EXPO, an overclock, voltage) as at one bad stick."
            )
        else:
            where = ""
        patterns = ", ".join(list(evidence["errors_by_pattern"])[:4])
        return [
            Finding(
                code="memory.test_errors",
                category="memory",
                severity=Severity.CRITICAL,
                title=f"The memory test found {errors} error(s)",
                summary=(
                    f"PC Doctor's memory test wrote known patterns to {_gb(tested)} of RAM "
                    f"and {errors} read(s) came back different"
                    + (f" (in: {patterns})" if patterns else "")
                    + ". Healthy memory never does that. It is strong evidence of a bad "
                    "stick or slot, or of memory settings this PC cannot run, such as an "
                    "XMP/EXPO profile. Crashes, corrupt files and failed installs follow "
                    "from it." + where
                ),
                next_checks=list(NEXT_STEPS_ON_ERRORS),
                evidence=evidence,
            )
        ]
    if tested is not None and tested < MIN_TESTED_BYTES:
        # Nothing (or almost nothing) was tested: no memory could be taken, or
        # the run is not what the collector writes. Not a clean result.
        return [
            Finding(
                code="memory.test_errors",
                category="memory",
                severity=Severity.INFO,
                title="The memory test did not test enough memory to tell",
                summary=(
                    "PC Doctor's memory test "
                    + (
                        "could not take any memory to test"
                        if tested == 0
                        else f"tested only {tested // 1024**2} MB"
                    )
                    + ", so it says nothing about the RAM either way. Usually other "
                    "programs were using the memory."
                ),
                next_checks=[
                    "Close other programs (browsers, games, launchers) and run the memory "
                    "test again.",
                    "Or run Windows Memory Diagnostic at the next restart (the Memory test "
                    "button in the PC Doctor window, or mdsched.exe), which tests all the RAM.",
                ],
                evidence=evidence,
            )
        ]
    covered = f"{_gb(tested)} of RAM" if tested else "the free RAM"
    if passes >= 1:
        title = f"The memory test ran clean ({passes} pass(es), {_gb(tested)})"
        lead = f"PC Doctor's memory test found no errors in {passes} full pass(es) over {covered}"
    else:
        title = "The memory test found no errors, but did not finish a pass"
        lead = (
            f"PC Doctor's memory test found no errors over {covered}, but it was stopped "
            "before one full pass"
        )
        if stop == "error":
            lead = lead.replace("it was stopped before", "it ended before")
    if stop == "low_memory":
        lead += " (it gave memory back when other programs needed it)"
    elif stop == "error":
        lead += " (it stopped on an error of its own, so the rest was not tested)"
    # Memory given back partway (another program needed it) may have missed
    # steps; only what was kept to the end certainly went through them all.
    given_back = _count(test.get("bytes_given_back"))
    if given_back and tested and given_back <= tested and stop != "low_memory":
        evidence["gb_given_back"] = round(given_back / GIB, 1)
        kept = _gb(tested - given_back) if tested > given_back else "none"
        lead += (
            f". {_gb(given_back)} of it was given back partway because other programs "
            f"needed it, so that part may have missed some steps; {kept} stayed in the "
            "test from start to end"
        )
    if seconds is not None and seconds < SHORT_TEST_SECONDS:
        lead += f", in {seconds:g} seconds"
        weight = (
            ". A test that short is some evidence the RAM is sound, not strong evidence: "
            "one pass on a modern PC takes only seconds, and many faults show only after "
            "minutes of testing. A test inside Windows also cannot reach the memory "
            "Windows and running programs were using."
        )
    elif passes < 1:
        # A long test stopped inside its first pass (a PC with a lot of RAM):
        # not every pattern reached all of the memory.
        if seconds is not None:
            lead += f", in {_minutes(seconds)}"
        weight = (
            ". Without one full pass that is only some evidence the RAM is sound: not every "
            "pattern reached all of the memory. A test inside Windows also cannot reach the "
            "memory Windows and running programs were using."
        )
    else:
        if seconds is not None:
            lead += f", in {_minutes(seconds)}"
        weight = (
            ". That is good evidence the RAM is sound, not proof: a test inside "
            "Windows cannot reach the memory Windows and running programs were using, "
            "and some faults only show when the PC is warm or after many passes."
        )
    return [
        Finding(
            code="memory.test_errors",
            category="memory",
            severity=Severity.INFO,
            title=title,
            summary=lead + weight,
            next_checks=[
                "For the memory Windows uses, run Windows Memory Diagnostic at the next "
                "restart (the Memory test button in the PC Doctor window, or mdsched.exe); "
                "the next Check this PC reads its result.",
                "If crashes go on, run the Standard test (at least 15 minutes), or leave it "
                "running for an hour with the case closed and the PC warm.",
            ],
            evidence=evidence,
        )
    ]
