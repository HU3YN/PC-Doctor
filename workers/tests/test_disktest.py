"""storage.slow_disk and storage.disk_test_errors: the PC Doctor disk test."""

from __future__ import annotations

import json
from typing import Any

from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import all_rules, disktest, run_rules

T = Thresholds()
GIB = 1024**3


def result(mb: float, iops: float = 0, median: float = 0.1, p99: float = 0.5, **extra: Any):
    entry = {
        "block_bytes": 4096,
        "queue_depth": 1,
        "seconds": 10.0,
        "ios": 50_000,
        "bytes": 50_000 * 4096,
        "mb_per_s": mb,
        "iops": iops,
        "latency_median_ms": median,
        "latency_p99_ms": p99,
        "latency_max_ms": p99 * 2,
        "completed": True,
    }
    entry.update(extra)
    return entry


def disk_run(media: Any = "SSD", bus: Any = "NVMe", **fields: Any) -> RunData:
    test: dict[str, Any] = {
        "drive_letter": "C",
        "file_bytes": GIB,
        "seconds_per_test": 10,
        "unbuffered": True,
        "media_type": media,
        "bus_type": bus,
        "disk_name": "Samsung SSD 980 1TB",
        "disk_number": 0,
        "results": {
            "seq_read": result(3100, 2950, 0.33, 0.6),
            "seq_write": result(1900, 1810, 0.5, 1.1),
            "rand_read_qd1": result(62, 15_100, 0.064, 0.12),
            "rand_write_qd1": result(150, 36_000, 0.026, 0.08),
            "rand_read_qd32": result(900, 220_000, 0.14, 0.4),
            "rand_write_qd32": result(600, 150_000, 0.2, 0.9),
        },
        "verify_errors": 0,
        "first_verify_error_offset": None,
        "io_error": None,
        "stop_reason": None,
        "cleaned_up": True,
    }
    results = fields.pop("results", None)
    if results:
        test["results"].update(results)
    test.update(fields)
    return RunData(manifest={"schema_version": 1, "mode": "disk_test", "disk_test": test})


def test_both_rules_are_registered():
    codes = {entry.code for entry in all_rules()}
    assert {"storage.slow_disk", "storage.disk_test_errors"} <= codes


def test_no_disk_test_means_not_checked():
    for manifest in ({}, {"disk_test": None}, {"disk_test": [1]}, {"disk_test": "x"}):
        run = RunData(manifest=manifest)
        assert disktest.slow_disk(run, T) is None
        assert disktest.disk_test_errors(run, T) is None
    # A test with no usable numbers: not checked either.
    short = RunData(manifest={"disk_test": {"results": {"seq_read": result(5, seconds=0.2)}}})
    assert disktest.slow_disk(short, T) is None


def test_drive_kinds():
    assert disktest.drive_kind("SSD", "NVMe") == "nvme"
    assert disktest.drive_kind("Unspecified", "NVMe") == "nvme"
    assert disktest.drive_kind("SSD", "SATA") == "sata_ssd"
    assert disktest.drive_kind("HDD", "SATA") == "hdd"
    assert disktest.drive_kind("HDD", "SAS") == "hdd"
    for media, bus in (
        ("SSD", "USB"),
        ("HDD", "USB"),
        ("Unspecified", "SATA"),
        ("SSD", "RAID"),
        (None, None),
        ("SSD", "Spaces"),
        ("", "SD"),
    ):
        assert disktest.drive_kind(media, bus) is None


def test_a_normal_nvme_drive_is_a_note_with_the_numbers():
    (found,) = disktest.slow_disk(disk_run(), T)
    assert found.severity is Severity.INFO
    assert found.title == "Disk test of C: (Samsung SSD 980 1TB): normal speed for an NVMe SSD"
    assert "sequential read 3100 MB/s" in found.summary
    assert "random 4 KiB read (QD1) 62 MB/s (15100 IOPS, 0.06 ms each)" in found.summary
    assert found.evidence["kind"] == "nvme"
    assert found.evidence["results"]["seq_read"]["mb_per_s"] == 3100
    assert disktest.disk_test_errors(disk_run(), T) == []


def test_a_slow_nvme_drive_is_a_warning_with_nvme_advice():
    run = disk_run(
        results={"seq_read": result(420, 400), "rand_read_qd1": result(8, 2000, 1.8, 120)}
    )
    (found,) = disktest.slow_disk(run, T)
    assert found.severity is Severity.WARNING
    assert found.title == "C: (Samsung SSD 980 1TB) is far slower than a working NVMe SSD"
    assert "sequential reads at 420 MB/s" in found.summary
    assert "1.80 ms" in found.summary and "over 120 ms" in found.summary
    assert any("M.2 slot" in step for step in found.next_checks)
    assert len(found.evidence["slow"]) == 3


def test_sata_ssd_and_hard_disk_floors():
    sata = disk_run("SSD", "SATA", results={"seq_read": result(240), "seq_write": result(200)})
    (found,) = disktest.slow_disk(sata, T)
    assert found.severity is Severity.WARNING
    assert "SATA 3" in " ".join(found.next_checks)
    fine_sata = disk_run(
        "SSD",
        "SATA",
        results={
            "seq_read": result(530),
            "seq_write": result(480),
            "rand_read_qd1": result(40, 9000, 0.11, 0.3),
        },
    )
    assert disktest.slow_disk(fine_sata, T)[0].severity is Severity.INFO

    hdd_ok = disk_run(
        "HDD",
        "SATA",
        results={
            "seq_read": result(160),
            "seq_write": result(140),
            "rand_read_qd1": result(0.5, 120, 8.2, 25),
        },
    )
    assert disktest.slow_disk(hdd_ok, T)[0].severity is Severity.INFO
    hdd_slow = disk_run(
        "HDD",
        "SATA",
        results={
            "seq_read": result(20),
            "seq_write": result(140),
            "rand_read_qd1": result(0.5, 120, 8.2, 25),
        },
    )
    (found,) = disktest.slow_disk(hdd_slow, T)
    assert found.severity is Severity.WARNING
    assert "hard disk" in found.title
    assert "failing" in " ".join(found.next_checks)


def test_an_old_laptop_hard_disk_near_its_inner_edge_is_not_called_slow():
    # A nearly full 2.5" 5,400 rpm laptop disk puts the test file near the
    # inner edge of the platter, where an old 320-500 GB model reads 40-50 MB/s
    # (its outer edge does 80-100). With every write sent straight to the
    # platter, writes there run at about 20-30 MB/s. That is a working disk.
    run = disk_run(
        "HDD",
        "SATA",
        disk_name="WDC WD5000LPVX-22V0TT0",
        results={
            "seq_read": result(42),
            "seq_write": result(21),
            "rand_read_qd1": result(0.3, 70, 13.5, 60),
        },
    )
    (found,) = disktest.slow_disk(run, T)
    assert found.severity is Severity.INFO, found.summary


def test_usb_and_unknown_drives_are_not_judged():
    run = disk_run("SSD", "USB", results={"seq_read": result(30)})
    (found,) = disktest.slow_disk(run, T)
    assert found.severity is Severity.INFO
    assert "not judged" in found.summary and "SSD USB" in found.summary


def test_short_or_broken_tests_are_not_judged():
    run = disk_run(
        results={
            "seq_read": result(10, seconds=0.5),  # too short
            "seq_write": result(10, ios=3),  # too few requests
            "rand_read_qd1": {"mb_per_s": float("nan"), "seconds": 10, "ios": 100},
            "rand_write_qd1": "junk",
            "rand_read_qd32": result(True, seconds=10),  # a bool is not a number
            "rand_write_qd32": result(-5),
        }
    )
    found = disktest.slow_disk(run, T)
    assert found is None or found[0].severity is Severity.INFO


def test_wrong_data_is_critical():
    run = disk_run(verify_errors=4, first_verify_error_offset=12288)
    (found,) = disktest.disk_test_errors(run, T)
    assert found.severity is Severity.CRITICAL
    assert "4 block(s) read back" in found.summary
    assert found.next_checks[0].startswith("Back up")
    assert found.error_codes == []


def test_a_hardware_error_is_critical_and_another_error_is_a_note():
    crc = {"test": "seq_read", "code": 23, "message": "A read failed: Data error (CRC)."}
    (found,) = disktest.disk_test_errors(disk_run(io_error=crc, stop_reason="error"), T)
    assert found.severity is Severity.CRITICAL
    assert "sequential read" in found.summary and "Data error" in found.summary
    assert found.error_codes == ["WIN32-23"]

    full = {"test": "seq_write", "code": 112, "message": "There is not enough space on the disk."}
    (note,) = disktest.disk_test_errors(disk_run(io_error=full), T)
    assert note.severity is Severity.INFO

    for junk in ({"code": "23"}, {"code": True}, {"code": -1}, {"code": 2**70}):
        (other,) = disktest.disk_test_errors(disk_run(io_error=junk), T)
        assert other.severity is Severity.INFO


def test_hostile_values_never_crash_the_rules():
    hostile: list[Any] = [None, True, "", "x" * 10_000, -1, 10**400, float("inf"), [], {}, [{}]]
    for value in hostile:
        for field in (
            "results",
            "media_type",
            "bus_type",
            "drive_letter",
            "disk_name",
            "verify_errors",
            "io_error",
            "file_bytes",
        ):
            run = disk_run()
            run.manifest["disk_test"][field] = value
            findings, checks, errors = run_rules(run, T)
            assert errors == []
            for finding in findings:
                json.dumps(finding.to_dict(), allow_nan=False)
