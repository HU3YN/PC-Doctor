"""The PC Doctor disk test (collector/Test-PCDoctorDisk.ps1).

Its result is the manifest's optional ``disk_test`` field
(docs/run-format.md): sequential and random read and write speeds of one
drive, measured past Windows' file cache, and whether every block read back
with the data written to it. Every value is checked before use: a run is
untrusted input. The drive's health (wear, temperature, error counters) is in
disks.json of the same run and is judged by the rules in storage.py.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

GIB = 1024**3


@dataclass(frozen=True)
class Floor:
    """The least a working drive of one kind does in this test.

    Conservative on purpose: well under what even a cheap, nearly full drive
    of that kind does, so a drive below them is slow by any measure, not just
    slower than a fast one. Writes are measured with write-through (every
    write must reach the drive before the next one starts), which costs some
    drives a lot, so the write floors are lower still.
    """

    label: str
    usual: str  # what a healthy drive of this kind usually does, in words
    seq_read_mb_s: float
    seq_write_mb_s: float
    qd1_read_median_ms: float  # random 4 KiB read, one at a time
    qd1_read_p99_ms: float  # one read in a hundred slower than this is a stall


FLOORS: dict[str, Floor] = {
    # NVMe drives read 1,500-7,000 MB/s; even a DRAM-less PCIe 3.0 x2 drive
    # does over 1,200. A 4 KiB read takes about 0.05-0.15 ms.
    "nvme": Floor("NVMe SSD", "1,500 to 7,000 MB/s", 800, 150, 1.0, 50),
    # SATA SSDs read 450-560 MB/s (the SATA 3 limit); 250 is about what one
    # on a SATA 2 port or in IDE mode does. A 4 KiB read takes 0.1-0.3 ms.
    "sata_ssd": Floor("SATA SSD", "about 450 to 550 MB/s", 250, 80, 2.0, 50),
    # Hard disks read 100-250 MB/s at the outer edge of the platter, about
    # half that at the inner edge, where a nearly full drive puts the test
    # file. An old 5,400 rpm laptop disk reads 80-100 MB/s at the outer edge
    # and 40-50 at the inner edge, and with every write sent straight to the
    # platter writes there at 20-30. A random read takes 5-20 ms (seek plus
    # a turn).
    "hdd": Floor("hard disk", "about 50 to 250 MB/s", 30, 12, 40, 500),
}

# Windows error codes that mean the drive (or its cable, port or USB adapter)
# failed the request, rather than the file system or the test itself:
# not ready, CRC data error, sector not found, write fault, read fault,
# general failure, semaphore timeout (a USB drive that stopped answering),
# device hardware error, I/O device error, device not connected, file corrupt.
HARDWARE_ERROR_CODES = frozenset({21, 23, 27, 29, 30, 31, 121, 483, 1117, 1167, 1392})

TEST_LABELS = {
    "seq_read": "sequential read",
    "seq_write": "sequential write",
    "rand_read_qd1": "random 4 KiB read (QD1)",
    "rand_write_qd1": "random 4 KiB write (QD1)",
    "rand_read_qd32": "random 4 KiB read (QD32)",
    "rand_write_qd32": "random 4 KiB write (QD32)",
}
# A test this short, or with this few requests, gives a number too noisy to judge.
MIN_SECONDS = 1.5
MIN_IOS = 20


def _count(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 2**63:
        return None
    return value


def _number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    try:
        value = float(value)
    except OverflowError:
        return None
    return value if math.isfinite(value) and value >= 0 else None


def _text(value: Any, limit: int = 100) -> str | None:
    return value.strip()[:limit] or None if isinstance(value, str) else None


def _a(label: str) -> str:
    """ "a SATA SSD", "an NVMe SSD"."""
    return f"an {label}" if label.startswith("NVMe") else f"a {label}"


def _test(run: RunData) -> dict[str, Any] | None:
    test = run.manifest.get("disk_test")
    return test if isinstance(test, dict) else None


def drive_kind(media: str | None, bus: str | None) -> str | None:
    """ "nvme", "sata_ssd", "hdd", or None for a kind with no floors (USB, SD
    card, RAID, Storage Spaces, a virtual disk, or unknown)."""
    media = (media or "").lower()
    bus = (bus or "").lower()
    if bus == "nvme":
        return "nvme"
    if bus in ("sata", "sas", "ata"):
        if media == "ssd":
            return "sata_ssd"
        if media == "hdd":
            return "hdd"
    return None


def _results(test: dict[str, Any]) -> dict[str, dict[str, float]]:
    """name -> the numbers of a test that ran long enough to judge."""
    raw = test.get("results")
    found: dict[str, dict[str, float]] = {}
    if not isinstance(raw, dict):
        return found
    for name in TEST_LABELS:
        entry = raw.get(name)
        if not isinstance(entry, dict):
            continue
        seconds = _number(entry.get("seconds"))
        ios = _count(entry.get("ios"))
        if seconds is None or seconds < MIN_SECONDS or ios is None or ios < MIN_IOS:
            continue
        numbers = {
            key: value
            for key in ("mb_per_s", "iops", "latency_median_ms", "latency_p99_ms")
            if (value := _number(entry.get(key))) is not None
        }
        if numbers:
            found[name] = numbers
    return found


def _drive_name(test: dict[str, Any]) -> str:
    letter = _text(test.get("drive_letter"), 1)
    name = _text(test.get("disk_name"))
    where = f"{letter.upper()}:" if letter and letter.isalpha() else "The drive"
    return f"{where} ({name})" if name else where


def _numbers_line(results: dict[str, dict[str, float]]) -> str:
    parts = []
    for name, label in TEST_LABELS.items():
        numbers = results.get(name)
        if not numbers or "mb_per_s" not in numbers:
            continue
        text = f"{label} {numbers['mb_per_s']:.0f} MB/s"
        if name.startswith("rand_") and "iops" in numbers:
            text += f" ({numbers['iops']:.0f} IOPS"
            if name.endswith("qd1") and "latency_median_ms" in numbers:
                text += f", {numbers['latency_median_ms']:.2f} ms each"
            text += ")"
        parts.append(text)
    return "; ".join(parts)


def _evidence(test: dict[str, Any], results: dict[str, dict[str, float]]) -> dict[str, Any]:
    file_bytes = _count(test.get("file_bytes"))
    return {
        "drive_letter": _text(test.get("drive_letter"), 1),
        "disk_name": _text(test.get("disk_name")),
        "media_type": _text(test.get("media_type"), 20),
        "bus_type": _text(test.get("bus_type"), 20),
        "file_gb": round(file_bytes / GIB, 2) if file_bytes else None,
        "results": {name: dict(numbers) for name, numbers in results.items()},
    }


def bitlocker_busy(test: dict[str, Any]) -> str | None:
    """ "decrypting C: (36% still encrypted)" when BitLocker was encrypting or
    decrypting the tested drive at the start or the end of the test
    (collector 1.0.9, ``bitlocker_start`` / ``bitlocker_end``), else None."""
    from .safety import conversion_text  # late: keeps the rules' registration order

    letter = _text(test.get("drive_letter"), 1)
    where = f"{letter.upper()}:" if letter and letter.isalpha() else "the drive"
    for key in ("bitlocker_start", "bitlocker_end"):
        state = test.get(key)
        if isinstance(state, dict):
            text = conversion_text(state.get("conversion"), state.get("percent_encrypted"), where)
            if text:
                return text
    return None


@rule(
    "storage.slow_disk",
    "storage",
    "PC Doctor disk test speed",
    "The PC Doctor disk test measured a drive far slower than any working drive of its "
    "kind (NVMe SSD, SATA SSD or hard disk): a failing drive, a wrong port, cable or BIOS "
    "setting, or a drive that overheats.",
    "a PC Doctor disk test run",
)
def slow_disk(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = _test(run)
    if test is None:
        return None
    results = _results(test)
    if not results:
        return None
    media = _text(test.get("media_type"), 20)
    bus = _text(test.get("bus_type"), 20)
    kind = drive_kind(media, bus)
    drive = _drive_name(test)
    evidence = _evidence(test, results)
    numbers = _numbers_line(results)
    if kind is None:
        what = " ".join(part for part in (media, bus) if part) or "unknown"
        return [
            Finding(
                code="storage.slow_disk",
                category="storage",
                severity=Severity.INFO,
                title=f"Disk test of {drive}",
                summary=(
                    f"PC Doctor's disk test measured {drive}: {numbers}. The speed is not "
                    f"judged for this kind of drive ({what}): USB drives, memory cards, RAID "
                    "and virtual disks vary too much for one floor."
                ),
                next_checks=[
                    "Compare with the same test on a known good drive of the same model.",
                ],
                evidence=evidence,
            )
        ]
    floor = FLOORS[kind]
    evidence["kind"] = kind
    evidence["floors"] = {
        "seq_read_mb_s": floor.seq_read_mb_s,
        "seq_write_mb_s": floor.seq_write_mb_s,
        "qd1_read_median_ms": floor.qd1_read_median_ms,
        "qd1_read_p99_ms": floor.qd1_read_p99_ms,
    }
    slow: list[str] = []
    seq_read = results.get("seq_read", {}).get("mb_per_s")
    if seq_read is not None and seq_read < floor.seq_read_mb_s:
        slow.append(
            f"sequential reads at {seq_read:.0f} MB/s (a working {floor.label} does at least "
            f"{floor.seq_read_mb_s:.0f}, usually {floor.usual})"
        )
    seq_write = results.get("seq_write", {}).get("mb_per_s")
    if seq_write is not None and seq_write < floor.seq_write_mb_s:
        slow.append(
            f"sequential writes at {seq_write:.0f} MB/s (at least {floor.seq_write_mb_s:.0f} "
            "expected, even with every write sent straight to the drive)"
        )
    qd1 = results.get("rand_read_qd1", {})
    median = qd1.get("latency_median_ms")
    if median is not None and median > floor.qd1_read_median_ms:
        slow.append(
            f"a typical random 4 KiB read took {median:.2f} ms (over "
            f"{floor.qd1_read_median_ms:g} ms is far from normal for {_a(floor.label)})"
        )
    p99 = qd1.get("latency_p99_ms")
    if p99 is not None and p99 > floor.qd1_read_p99_ms:
        slow.append(
            f"one read in a hundred took over {p99:.0f} ms (stalls: a drive retrying "
            "reads, or a controller struggling)"
        )
    if not slow:
        return [
            Finding(
                code="storage.slow_disk",
                category="storage",
                severity=Severity.INFO,
                title=f"Disk test of {drive}: normal speed for {_a(floor.label)}",
                summary=(
                    f"PC Doctor's disk test measured {drive}: {numbers}. Nothing is far below "
                    f"what a working {floor.label} does. Speed alone does not prove a drive is "
                    "healthy: the health checks of this run read its wear and error counters."
                ),
                next_checks=[],
                evidence=evidence,
            )
        ]
    evidence["slow"] = slow
    busy = bitlocker_busy(test)
    if busy:
        # Real HP Spectre, 2026-12-18: BitLocker started decrypting C: just
        # before the test; a healthy NVMe drive measured 253 MB/s and 30-46 ms
        # stalls. The drive was busy, not slow.
        evidence["bitlocker"] = busy
        return [
            Finding(
                code="storage.slow_disk",
                category="storage",
                severity=Severity.INFO,
                title=f"Disk test of {drive} ran while BitLocker was busy",
                summary=(
                    f"PC Doctor's disk test measured {drive}: " + "; ".join(slow) + ". "
                    f"But BitLocker was {busy} during the test, which reads and rewrites the "
                    "whole drive in the background. The speeds are not a fair measure of the "
                    "drive."
                ),
                next_checks=[
                    "Let BitLocker finish (Control Panel > BitLocker Drive Encryption shows "
                    "the progress; keep the PC on and plugged in), then run the disk test "
                    "again.",
                ],
                evidence=evidence,
            )
        ]
    checks = [
        "Look at this run's other storage findings first: a drive with wear, reallocated "
        "sectors or uncorrectable errors that is also slow is failing. Back up first.",
        "Run the test again with every other program closed (and after Windows updates "
        "finish), to rule out something else using the drive.",
    ]
    if kind == "nvme":
        checks += [
            "Check the drive's temperature under load: an NVMe drive without a heatsink can "
            "slow itself down to a fraction of its speed when hot.",
            "Check which M.2 slot it is in: some slots share lanes or run at PCIe x1/x2 or an "
            "older PCIe version (the motherboard manual says which).",
            "Update the drive's firmware with its maker's tool.",
        ]
    elif kind == "sata_ssd":
        checks += [
            "Check that it is on a SATA 3 (6 Gb/s) port of the motherboard, not a SATA 2 port "
            "or an add-on controller, and that the BIOS has the SATA mode on AHCI.",
            "Try another SATA cable and port.",
            "A nearly full SSD slows down: keep at least 10-15% free. Update the firmware.",
        ]
    else:
        checks += [
            "Try another SATA cable and port; a bad cable makes the disk retry.",
            "A hard disk this slow is often failing (slow reads come from retries on weak "
            "sectors): back up and plan to replace it, ideally with an SSD.",
        ]
    return [
        Finding(
            code="storage.slow_disk",
            category="storage",
            severity=Severity.WARNING,
            title=f"{drive} is far slower than {_a('working ' + floor.label)}",
            summary=(
                f"PC Doctor's disk test measured {drive}: "
                + "; ".join(slow)
                + ". That is far below the slowest working drive of this kind, so the PC "
                "will feel slow to start, open programs and load games."
            ),
            next_checks=checks,
            evidence=evidence,
        )
    ]


@rule(
    "storage.disk_test_errors",
    "storage",
    "PC Doctor disk test errors",
    "During the PC Doctor disk test the drive refused a read or write with a hardware "
    "error, or returned data different from what was written to it.",
    "a PC Doctor disk test run",
)
def disk_test_errors(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = _test(run)
    if test is None:
        return None
    verify = _count(test.get("verify_errors"))
    raw_error = test.get("io_error")
    io_error = raw_error if isinstance(raw_error, dict) else None
    if verify is None and io_error is None:
        return None
    verify = verify or 0
    code = _count(io_error.get("code")) if io_error else None
    message = _text(io_error.get("message"), 300) if io_error else None
    during = _text(io_error.get("test"), 30) if io_error else None
    hardware = code in HARDWARE_ERROR_CODES
    drive = _drive_name(test)
    evidence: dict[str, Any] = {
        "drive_letter": _text(test.get("drive_letter"), 1),
        "disk_name": _text(test.get("disk_name")),
        "verify_errors": verify,
        "error_code": code,
        "error_message": message,
        "error_during": TEST_LABELS.get(during or "", during),
    }
    if verify > 0 or hardware:
        reasons = []
        if verify > 0:
            reasons.append(f"{verify} block(s) read back with data that was not written there")
        if hardware:
            reasons.append(
                f"Windows reported a hardware error during the "
                f"{TEST_LABELS.get(during or '', 'test')}: {message or f'error {code}'}"
            )
        return [
            Finding(
                code="storage.disk_test_errors",
                category="storage",
                severity=Severity.CRITICAL,
                title=f"The disk test found errors on {drive}",
                summary=(
                    f"PC Doctor's disk test on {drive}: " + "; ".join(reasons) + ". A working "
                    "drive never does that. Files on it can be damaged or lost, and Windows "
                    "can crash or fail to start."
                ),
                next_checks=[
                    "Back up the data on this drive now, before any more testing.",
                    "Try another cable and port (for a USB drive, another USB port and no hub); "
                    "test again. Errors that stay with the drive mean the drive is failing.",
                    "Check this run's other storage findings (wear, uncorrectable errors) and "
                    "the drive maker's own diagnostic tool.",
                    "Replace the drive if the errors come back.",
                ],
                evidence=evidence,
                error_codes=[f"WIN32-{code}"] if hardware else [],
            )
        ]
    if io_error is not None:
        return [
            Finding(
                code="storage.disk_test_errors",
                category="storage",
                severity=Severity.INFO,
                title="The disk test stopped before the end",
                summary=(
                    f"PC Doctor's disk test on {drive} stopped: {message or 'an error'}. That "
                    "is not an error of the drive itself, so only the tests that finished are "
                    "in the result."
                ),
                next_checks=["Run the disk test again."],
                evidence=evidence,
            )
        ]
    return []
