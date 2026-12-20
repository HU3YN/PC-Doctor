"""memory.test_errors: the PC Doctor memory test's result in the manifest."""

from __future__ import annotations

from typing import Any

from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import memtest, run_rules

T = Thresholds()
GIB = 1024**3


def memory_run(**fields: Any) -> RunData:
    test: dict[str, Any] = {
        "duration": "quick",
        "passes_planned": 1,
        "passes_completed": 1,
        "finished": True,
        "stop_reason": None,
        "patterns": ["solid zeros", "random"],
        "bytes_tested": 24 * GIB,
        "bytes_at_end": 24 * GIB,
        "bytes_given_back": 0,
        "threads": 16,
        "duration_seconds": 312.4,
        "speed_gb_per_s": 9.8,
        "errors_total": 0,
        "errors_by_pattern": {"solid zeros": 0, "random": 0},
        "error_bits": [],
        "first_errors": [],
    }
    test.update(fields)
    return RunData(manifest={"schema_version": 1, "mode": "memory_test", "memory_test": test})


def test_no_memory_test_means_not_checked():
    assert memtest.memory_test_errors(RunData(), T) is None
    assert memtest.memory_test_errors(RunData(manifest={"memory_test": None}), T) is None
    assert memtest.memory_test_errors(RunData(manifest={"memory_test": [1]}), T) is None
    for bad in (None, "3", True, -1, 2.5):
        assert memtest.memory_test_errors(memory_run(errors_total=bad), T) is None


def test_errors_are_critical_with_the_steps_to_find_the_stick():
    run = memory_run(
        errors_total=37,
        errors_by_pattern={"solid zeros": 0, "moving inversions": 30, "random": 7},
        error_bits=[{"bit": 12, "count": 37}],
    )
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.CRITICAL
    assert found.category == "memory"
    assert found.title == "The memory test found 37 error(s)"
    assert "24.0 GB" in found.summary and "37 read(s)" in found.summary
    assert "moving inversions, random" in found.summary
    assert "same bit wrong (12)" in found.summary
    assert found.evidence["errors_by_pattern"] == {"moving inversions": 30, "random": 7}
    assert found.evidence["failing_bits"] == [12]
    steps = " ".join(found.next_checks)
    for words in ("XMP/EXPO", "one stick at a time", "first", "Reseat", "QVL", "Replace"):
        assert words in steps


def test_many_failing_bits_point_at_settings_too():
    bits = [{"bit": b, "count": 3} for b in (0, 9, 17, 33, 63)]
    (found,) = memtest.memory_test_errors(memory_run(errors_total=15, error_bits=bits), T)
    assert "5 different data bits" in found.summary
    assert found.evidence["failing_bits"] == [0, 9, 17, 33, 63]


def test_a_clean_run_is_a_note_with_its_limits():
    (found,) = memtest.memory_test_errors(memory_run(), T)
    assert found.severity is Severity.INFO
    assert found.title == "The memory test ran clean (1 pass(es), 24.0 GB)"
    assert "not proof" in found.summary and "memory Windows" in found.summary
    assert "Windows Memory Diagnostic" in found.next_checks[0]
    assert found.evidence["gb_tested"] == 24.0


def test_a_test_stopped_before_one_pass_says_so():
    run = memory_run(passes_completed=0, finished=False, stop_reason="low_memory")
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.INFO
    assert "did not finish a pass" in found.title
    assert "gave memory back" in found.summary


def test_hostile_fields_do_not_break_it():
    run = memory_run(
        errors_total=2,
        passes_completed="x",
        bytes_tested=-5,
        duration_seconds=float("nan"),
        stop_reason=["no"],
        errors_by_pattern={"a" * 500: 2, "b": True, "c": "3", "d": -1},
        error_bits=[{"bit": 99, "count": 1}, {"bit": True, "count": 1}, "junk", {"bit": 3}],
    )
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.CRITICAL
    assert found.evidence["errors_by_pattern"] == {"a" * 40: 2}
    assert found.evidence["failing_bits"] == []
    assert found.evidence["duration_seconds"] is None and found.evidence["gb_tested"] is None


def test_it_runs_with_the_other_rules_and_reads_naturally():
    findings, checks, errors = run_rules(
        memory_run(errors_total=1, error_bits=[{"bit": 0, "count": 1}])
    )
    assert errors == []
    assert [f.title for f in findings] == ["The memory test found 1 error"]
    assert "1 read came back different" in findings[0].summary
    status = {c.code: c.status for c in checks}
    assert status["memory.test_errors"] == "found"
    # A memory test run has no event log: those checks say "not checked".
    assert status["memory.diagnostic_failed"] == "no_data"
    findings, _, _ = run_rules(memory_run(passes_completed=3))
    assert findings[0].title == "The memory test ran clean (3 passes, 24.0 GB)"


def test_a_test_that_took_no_memory_is_not_called_clean():
    # Allocation found no room: bytes_tested 0, no pass, stop_reason low_memory.
    run = memory_run(bytes_tested=0, passes_completed=0, finished=False, stop_reason="low_memory")
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.INFO
    assert found.title == "The memory test did not test enough memory to tell"
    assert "could not take any memory" in found.summary
    assert "good evidence" not in found.summary
    # A pass over a few MB is no evidence either.
    (found,) = memtest.memory_test_errors(memory_run(bytes_tested=64 * 1024**2), T)
    assert "did not test enough" in found.title and "64 MB" in found.summary
    # Errors still count, however little was tested.
    (found,) = memtest.memory_test_errors(memory_run(bytes_tested=0, errors_total=3), T)
    assert found.severity is Severity.CRITICAL


def test_a_test_that_ended_on_its_own_error_says_so():
    run = memory_run(passes_completed=0, finished=False, stop_reason="error")
    (found,) = memtest.memory_test_errors(run, T)
    assert "error of its own" in found.summary
    assert "it was stopped" not in found.summary


def test_repeated_or_capped_bits_are_not_miscounted():
    run = memory_run(errors_total=9, error_bits=[{"bit": 5, "count": 4}, {"bit": 5, "count": 5}])
    (found,) = memtest.memory_test_errors(run, T)
    assert "same bit wrong (5)" in found.summary
    sixteen = [{"bit": b, "count": 1} for b in range(16)]
    (found,) = memtest.memory_test_errors(memory_run(errors_total=16, error_bits=sixteen), T)
    assert "16 or more different data bits" in found.summary


def test_memory_given_back_partway_is_not_called_fully_tested():
    # 24 GB at the start; another program needed 20 GB, which the test gave
    # back after a step, so only 4 GB went through every pattern. The test
    # still ended normally (no stop reason): the finding said "1 full pass
    # over 24.0 GB" and nothing about the 20 GB (bug hunt 6).
    run = memory_run(bytes_at_end=4 * GIB, bytes_given_back=20 * GIB)
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.INFO
    assert "20.0 GB" in found.summary
    assert "given back" in found.summary
    assert found.evidence["gb_given_back"] == 20.0
    # Nothing given back: the text stays as it was.
    (clean,) = memtest.memory_test_errors(memory_run(), T)
    assert "given back" not in clean.summary
    assert "gb_given_back" not in clean.evidence


def test_a_clean_test_of_a_few_seconds_is_not_called_good_evidence():
    # The owner's DDR5 desktop finished a whole old-style Quick pass over
    # 14.1 GB in 9.5 s, and the finding called that good evidence.
    run = memory_run(bytes_tested=int(14.1 * GIB), duration_seconds=9.5)
    (found,) = memtest.memory_test_errors(run, T)
    assert found.severity is Severity.INFO
    assert "in 9.5 seconds" in found.summary
    assert "not strong evidence" in found.summary
    assert "good evidence" not in found.summary
    assert "memory Windows" in found.summary
    # A Quick test of today (whole passes for at least 3 minutes) is.
    (found,) = memtest.memory_test_errors(memory_run(duration_seconds=181.2), T)
    assert "in 3 minutes" in found.summary and "good evidence" in found.summary
    assert "at least 15 minutes" in found.next_checks[1]
    # No duration (an older or odd record): the old wording, no time named.
    (found,) = memtest.memory_test_errors(memory_run(duration_seconds=None), T)
    assert "good evidence" in found.summary
    assert "minute" not in found.summary and "seconds" not in found.summary


def test_a_long_test_stopped_inside_its_first_pass_is_not_called_good_evidence():
    # One pass over a lot of RAM can take longer than the 3-minute minimum;
    # stopped after 5 minutes inside pass one, not every pattern reached all
    # of the memory (the console says "not one full pass was finished").
    run = memory_run(
        passes_completed=0, finished=False, stop_reason="stopped", duration_seconds=300
    )
    (found,) = memtest.memory_test_errors(run, T)
    assert "did not finish a pass" in found.title
    assert "in 5 minutes" in found.summary
    assert "good evidence" not in found.summary
    assert "only some evidence" in found.summary
