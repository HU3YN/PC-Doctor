"""Input generators shared by the fuzz tests.

Everything here builds *hostile* versions of the files PC Doctor accepts from
strangers: run zips, PresentMon and sensor CSV files, the JSON files in a run
folder, and text read off a photo.

Two ideas do most of the work:

* Start from a valid file (made by workers/pcdoctor_analysis/synth.py) and
  break it a little. A file that is 95% right gets much deeper into the code
  than random bytes, which are rejected at the first check.
* Build zip files by hand, byte by byte, so that every field an attacker
  controls (name, flags, declared size, checksum, compression method) can be
  set to a lie. Python's own zipfile module refuses to write most lies.
"""

from __future__ import annotations

import copy
import json
import math
import struct
import zlib
from dataclasses import dataclass
from functools import cache, lru_cache
from typing import Any

from hypothesis import strategies as st
from pcdoctor_analysis import synth

# The same allow-list as api/pcdoctor_api/services/ingest.py. Kept as its own
# copy on purpose: if someone widens the list in the code by accident, the
# fuzz tests still check against what the documentation promises
# (docs/privacy.md, "What is uploaded").
RUN_FILES = frozenset(
    {
        "manifest.json",
        "specs.json",
        "events.json",
        "events_all.json",
        "disks.json",
        "presentmon.csv",
        "sensors.csv",
        "sensors_raw.json",
        "collector.log",
    }
)
JSON_FILES = ("manifest.json", "specs.json", "events.json", "disks.json")


# --------------------------------------------------------------- seed corpus


@lru_cache(maxsize=1)
def seed_runs() -> tuple[dict[str, str], ...]:
    """The files of every synthetic sample run. Made-up data, no real PC."""
    return tuple(dict(sample.files) for sample in synth.build_all())


@lru_cache(maxsize=1)
def seed_documents() -> dict[str, tuple[Any, ...]]:
    """Every seed JSON file, parsed, grouped by file name."""
    out: dict[str, list[Any]] = {name: [] for name in JSON_FILES}
    for files in seed_runs():
        for name in JSON_FILES:
            if name in files:
                out[name].append(json.loads(files[name]))
    return {name: tuple(docs) for name, docs in out.items()}


@cache
def seed_csv(name: str) -> tuple[str, ...]:
    """The first lines of every seed CSV of one kind (short, so tests stay fast)."""
    found = []
    for files in seed_runs():
        if name in files:
            found.append("".join(files[name].splitlines(keepends=True)[:40]))
    return tuple(found)


# --------------------------------------------------------------------- JSON

# Values that tend to break code which expected "a number" or "a short string".
HOSTILE_SCALARS: tuple[Any, ...] = (
    None,
    True,
    False,
    0,
    -1,
    1,
    2**31,
    2**63,
    2**70,
    -(2**70),
    10**400,  # too big for a float
    0.0,
    -0.0,
    1e308,
    -1e308,
    5e-324,
    1e-320,
    0.1,
    "",
    " ",
    "0",
    "-1",
    "1e999",
    "NaN",
    "null",
    "\x00",
    "a\x00b",
    "\ud800",  # half of a surrogate pair: cannot be encoded as UTF-8
    "\u202e",  # right-to-left override
    "x" * 5000,
    "<script>alert(1)</script>",
    "../../etc/passwd",
    "2026-13-45T99:99:99Z",
    "0001-01-01T00:00:00+23:59",
    "9999-12-31T23:59:59-23:59",
    "0xFFFFFFFFFFFFFFFFFFFF",
    "%s%s%s%n",
    "${jndi:ldap://x}",
)

hostile_scalar = st.one_of(
    st.sampled_from(HOSTILE_SCALARS),
    st.integers(),
    st.floats(allow_nan=False, allow_infinity=False),
    st.text(max_size=40),
)

json_value = st.recursive(
    hostile_scalar,
    lambda children: st.one_of(
        st.lists(children, max_size=5),
        st.dictionaries(st.text(max_size=12), children, max_size=5),
    ),
    max_leaves=25,
)


def _paths(value: Any, prefix: tuple = ()) -> list[tuple]:
    """Every position inside a JSON document, as a path of keys and indexes."""
    found = [prefix]
    if isinstance(value, dict):
        for key, child in value.items():
            found.extend(_paths(child, (*prefix, key)))
    elif isinstance(value, list):
        for index, child in enumerate(value[:8]):  # the first few items are enough
            found.extend(_paths(child, (*prefix, index)))
    return found


def _replace(value: Any, path: tuple, new: Any) -> Any:
    """A copy of ``value`` with the item at ``path`` replaced by ``new``."""
    if not path:
        return new
    head, rest = path[0], path[1:]
    if isinstance(value, dict):
        return {
            k: (_replace(v, rest, new) if k == head else v) for k, v in value.items()
        }
    return [(_replace(v, rest, new) if i == head else v) for i, v in enumerate(value)]


@st.composite
def mutated_document(draw: st.DrawFn, name: str) -> Any:
    """A seed JSON document with a few values swapped for hostile ones."""
    document = draw(st.sampled_from(seed_documents()[name]))
    for _ in range(draw(st.integers(1, 6))):
        paths = _paths(document)
        path = draw(st.sampled_from(paths))
        document = _replace(document, path, draw(st.one_of(hostile_scalar, json_value)))
    return document


# Numbers that JSON text can carry in Python (json.dumps writes NaN/Infinity)
# and that rule code doing arithmetic or int() on them can trip over.
SPECIAL_NUMBERS = st.sampled_from(
    [math.nan, math.inf, -math.inf, 1e308, -1e308, 0, -1, 2**63, 10**400, 0.5]
)
# "Not what the field should hold": wrong types, empty, unicode, nested junk.
junk = st.one_of(
    hostile_scalar,
    SPECIAL_NUMBERS,
    st.sampled_from(["", " ", "\u00e9\u4e2d\U0001f600", "\u202e", [], {}, [[]], [{}]]),
    json_value,
)


def _field(valid: st.SearchStrategy[Any]) -> st.SearchStrategy[Any]:
    """Mostly plausible values, often hostile ones, the field sometimes absent."""
    return st.one_of(valid, valid, junk)


_hz = _field(st.one_of(st.none(), st.integers(0, 500), st.floats(0, 500)))
_text = _field(st.one_of(st.none(), st.text(max_size=50)))
_pct = _field(st.one_of(st.none(), st.floats(0, 100), st.integers(0, 100)))
_flag = _field(st.one_of(st.none(), st.booleans()))
_count = _field(st.one_of(st.none(), st.integers(0, 10_000)))

BANKS = (
    "P0 CHANNEL A",
    "P0 CHANNEL B",
    "P1 CHANNEL C",
    "BANK 0",
    "BANK 1",
    "BANK 2",
    "ChannelA-DIMM0",
    "Channel B",
    "A",
    "Unknown",
    "Not Specified",
    "To Be Filled By O.E.M.",
    "0",
    "x" * 41,
)
_bank = _field(st.one_of(st.none(), st.sampled_from(BANKS), st.text(max_size=45)))
_bus = _field(
    st.one_of(
        st.none(),
        st.sampled_from(["USB", "SD", "NVMe", "SATA", "SAS", "RAID", "Unknown"]),
        st.sampled_from(["usb", " Usb ", "nvme", "sd\x00", "MMC", "17"]),
        st.text(max_size=20),
    )
)
_disk_number = _field(st.one_of(st.none(), st.integers(-3, 40)))
_device_class = _field(
    st.one_of(
        st.none(),
        st.sampled_from(
            ["Display", "DiskDrive", "Net", "USB", "Processor", "", "display "]
        ),
        st.text(max_size=20),
    )
)
_problem_code = _field(
    st.one_of(
        st.none(), st.integers(-5, 60), st.sampled_from([0, 10, 22, 24, 28, 43, 45])
    )
)
_hours = _field(
    st.one_of(
        st.none(),
        st.floats(-10, 100_000),
        st.integers(0, 10**9),
        st.sampled_from([167.9, 168.0]),
    )
)


@st.composite
def _device_problem(draw: st.DrawFn) -> Any:
    return {
        "name": draw(_text),
        "class": draw(_device_class),
        "problem_code": draw(_problem_code),
    }


@st.composite
def _page_file(draw: st.DrawFn) -> Any:
    return {
        "automatic": draw(_flag),
        "files": draw(_field(st.one_of(st.none(), st.integers(-2, 20)))),
        "total_mb": draw(_count),
    }


def _words(*words: str) -> st.SearchStrategy[Any]:
    """One of the words the collector writes, or something close to it."""
    return _field(
        st.one_of(
            st.none(),
            st.sampled_from(words),
            st.sampled_from([w.upper() for w in words] + [" on", "", "Off"]),
            st.text(max_size=12),
        )
    )


_drive_letter = _field(
    st.one_of(
        st.sampled_from(["C:", "D:", "c:", "Z:", "C", "C:\\", "CD:", "\u00e9:", ""]),
        st.text(max_size=4),
    )
)


@st.composite
def _safety_drive(draw: st.DrawFn) -> Any:
    return {
        "drive": draw(_drive_letter),
        "system": draw(_flag),
        "encrypted": draw(_flag),
        "protection": draw(_words("on", "off", "suspended", "locked")),
        "conversion": draw(
            _words("encrypted", "decrypted", "encrypting", "decrypting")
        ),
        "percent_encrypted": draw(_field(st.one_of(st.none(), st.integers(-5, 300)))),
    }


@st.composite
def safety(draw: st.DrawFn) -> Any:
    """specs.json safety (collector 1.0.9): the repair safety facts."""
    return {
        "elevated": draw(_flag),
        "bitlocker": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {
                        "source": _words("wmi", "shell"),
                        "drives": st.one_of(
                            st.lists(_safety_drive(), max_size=30), junk
                        ),
                    }
                ),
                junk,
            )
        ),
        "tpm": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {"present": _flag, "ready": _flag, "version": _words("2.0", "1.2")}
                ),
                junk,
            )
        ),
        "firmware": draw(_words("uefi", "legacy")),
        "secure_boot": draw(_flag),
        "activation": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {
                        "status": _words(
                            "licensed",
                            "unlicensed",
                            "grace",
                            "notification",
                            "non_genuine",
                        ),
                        "license_status": _field(
                            st.one_of(st.none(), st.integers(-1, 9))
                        ),
                        "grace_days": _hours,
                        "edition": _words("Professional", "Core", "Enterprise"),
                    }
                ),
                junk,
            )
        ),
        "system_restore": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {
                        "enabled": _flag,
                        "points_read": _flag,
                        "restore_points": _field(
                            st.one_of(st.none(), st.integers(-2, 100))
                        ),
                        "newest_age_days": _hours,
                    }
                ),
                junk,
            )
        ),
        "system_drive": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {
                        "drive": _drive_letter,
                        "free_bytes": _field(
                            st.one_of(st.none(), st.integers(-1, 2**60))
                        ),
                        "size_bytes": _field(
                            st.one_of(st.none(), st.integers(-1, 2**60))
                        ),
                    }
                ),
                junk,
            )
        ),
    }


_mwh = _field(st.one_of(st.none(), st.integers(0, 600_000), st.floats(0, 600_000)))
_day_text = _field(
    st.one_of(
        st.none(),
        st.sampled_from(["2026-06-01", "2026-12-15", "2026-02-30", "1-1-1", ""]),
        st.dates().map(lambda d: d.isoformat()),
    )
)


@st.composite
def _battery_period(draw: st.DrawFn) -> Any:
    return {
        "start": draw(_day_text),
        "end": draw(_day_text),
        "design_capacity_mwh": draw(_mwh),
        "full_charge_capacity_mwh": draw(_mwh),
        "cycle_count": draw(_count),
    }


@st.composite
def _battery_estimate(draw: st.DrawFn) -> Any:
    return {
        "active_seconds_full_charge": draw(_hours),
        "active_seconds_design": draw(_hours),
        "standby_seconds_full_charge": draw(_hours),
        "standby_seconds_design": draw(_hours),
        "period_end": draw(_day_text),
    }


@st.composite
def _battery_report(draw: st.DrawFn) -> Any:
    """specs.json battery_report (collector 1.0.9, PCDoctorBattery.psm1)."""
    return {
        "source": "powercfg /batteryreport",
        "error": draw(_text),
        "report_time": draw(_text),
        "batteries": draw(
            st.one_of(
                st.lists(
                    st.fixed_dictionaries(
                        {
                            "model": _text,
                            "manufacturer": _text,
                            "chemistry": _text,
                            "design_capacity_mwh": _mwh,
                            "full_charge_capacity_mwh": _mwh,
                            "cycle_count": _count,
                        }
                    ),
                    max_size=3,
                ),
                junk,
            )
        ),
        "design_capacity_mwh": draw(_mwh),
        "full_charge_capacity_mwh": draw(_mwh),
        "cycle_count": draw(_count),
        "chemistry": draw(_text),
        "capacity_history": draw(
            st.one_of(st.lists(_battery_period(), max_size=14), junk)
        ),
        "capacity_history_first": draw(st.one_of(_battery_period(), junk)),
        "capacity_history_periods": draw(_count),
        "life_estimate": draw(st.one_of(_battery_estimate(), junk)),
        "life_estimate_since_install": draw(st.one_of(_battery_estimate(), junk)),
        "recent_usage": draw(
            st.one_of(
                st.fixed_dictionaries({"entries": _count, "on_battery": _count}), junk
            )
        ),
    }


_startup_source = _field(
    st.one_of(
        st.none(),
        st.sampled_from(
            ["run", "run_once", "startup_folder", "task", "service", "Run", ""]
        ),
        st.text(max_size=12),
    )
)
_startup_folder = _field(
    st.one_of(
        st.none(),
        st.sampled_from(
            [
                "temp",
                "windows",
                "program_files",
                "programdata",
                "appdata",
                "user_folder",
            ]
            + ["other", "unknown", "TEMP", "C:\\Users\\x"]
        ),
    )
)
_signature = _field(
    st.one_of(st.none(), st.sampled_from(["valid", "none", "invalid", "x"]))
)
_file_name = _field(
    st.one_of(
        st.none(),
        st.sampled_from(
            ["steam.exe", "Update.exe", "jusched.exe", "STEAM.EXE", "a" * 300]
        ),
        st.text(max_size=40),
    )
)


@st.composite
def _startup_item(draw: st.DrawFn) -> Any:
    return {
        "name": draw(
            _field(
                st.one_of(
                    st.none(),
                    st.sampled_from(["Steam", "MicrosoftEdgeAutoLaunch_1", "Discord"]),
                    st.text(max_size=40),
                )
            )
        ),
        "source": draw(_startup_source),
        "scope": draw(_field(st.sampled_from(["machine", "user", "x"]))),
        "enabled": draw(_flag),
        "file": draw(_file_name),
        "folder": draw(_startup_folder),
        "found": draw(_flag),
        "publisher": draw(_text),
        "signature": draw(_signature),
        "microsoft": draw(_flag),
    }


@st.composite
def _startup(draw: st.DrawFn) -> Any:
    """specs.json startup (collector 1.0.9, PCDoctorStartup.psm1)."""
    process = st.fixed_dictionaries(
        {"name": _text, "instances": _count, "cpu_pct": _pct, "memory_mb": _hz}
    )
    return {
        "source": "registry, startup folders, scheduled tasks, services",
        "error": draw(_text),
        "items_total": draw(_count),
        "truncated": draw(_flag),
        "items": draw(st.one_of(st.lists(_startup_item(), max_size=20), junk)),
        "processes": draw(
            st.one_of(
                st.fixed_dictionaries(
                    {
                        "sample_seconds": _hz,
                        "logical_processors": _count,
                        "process_count": _count,
                        "top": st.one_of(st.lists(process, max_size=6), junk),
                    }
                ),
                junk,
            )
        ),
    }


@st.composite
def _display(draw: st.DrawFn) -> Any:
    entry = {
        "adapter": draw(_text),
        "resolution": draw(
            _field(st.sampled_from(["2560x1440", "1920x1080", "0x0", "x", "3840x2160"]))
        ),
        "refresh_hz": draw(_hz),
        "max_refresh_hz_at_resolution": draw(_hz),
        "max_refresh_hz": draw(_hz),
        "monitor": draw(_text),
        "monitor_max_refresh_hz": draw(_hz),
    }
    for key in list(entry):
        if draw(st.integers(0, 9)) == 0:
            del entry[key]
    return entry


@st.composite
def _load_at_start(draw: st.DrawFn) -> Any:
    return {
        "busy": draw(_flag),
        "gpu_load_pct": draw(_pct),
        "cpu_load_pct": draw(_pct),
        "waited_seconds": draw(_field(st.one_of(st.none(), st.floats(0, 600)))),
        "drawing_process": draw(
            _field(
                st.one_of(
                    st.none(),
                    st.sampled_from(["GTA5.exe", "dwm.exe"]),
                    st.text(max_size=30),
                )
            )
        ),
        "drawing_3d_pct": draw(_pct),
        "game_in_front": draw(_flag),
    }


@st.composite
def _process_cost(draw: st.DrawFn) -> Any:
    if draw(st.integers(0, 5)) == 0:
        return draw(st.one_of(st.none(), junk))
    return {
        "cpu_seconds": draw(_pct),
        "avg_core_pct": draw(_pct),
        "avg_total_pct": draw(_pct),
        "peak_working_set_mb": draw(_pct),
    }


@st.composite
def _overhead(draw: st.DrawFn) -> Any:
    return {
        "seconds": draw(_pct),
        "logical_processors": draw(_count),
        "collector": draw(_process_cost()),
        "presentmon": draw(_process_cost()),
        "temperature_reader": draw(_process_cost()),
        "total_avg_total_pct": draw(_pct),
    }


@st.composite
def _memory_test(draw: st.DrawFn) -> Any:
    """manifest.json "memory_test" (collector/Test-PCDoctorMemory.ps1)."""
    names = ["solid zeros", "moving inversions", "random"]
    return {
        "duration": draw(
            _field(st.sampled_from(["quick", "standard", "until_stopped"]))
        ),
        "passes_planned": draw(_count),
        "passes_completed": draw(_count),
        "finished": draw(_flag),
        "stop_reason": draw(
            _field(st.sampled_from([None, "stopped", "low_memory", "error"]))
        ),
        "patterns": draw(_field(st.just(names))),
        "bytes_tested": draw(_field(st.one_of(st.none(), st.integers(0, 2**40)))),
        "bytes_given_back": draw(_count),
        "threads": draw(_count),
        "duration_seconds": draw(_pct),
        "speed_gb_per_s": draw(_pct),
        "errors_total": draw(_field(st.one_of(st.none(), st.integers(0, 2**40)))),
        "errors_by_pattern": draw(
            _field(
                st.dictionaries(
                    st.one_of(st.sampled_from(names), st.text(max_size=60)), _count
                )
            )
        ),
        "error_bits": draw(
            _field(
                st.lists(
                    st.fixed_dictionaries({"bit": _count, "count": _count}), max_size=6
                )
            )
        ),
        "first_errors": draw(_field(st.lists(json_value, max_size=3))),
    }


_DISK_TESTS = (
    "seq_read",
    "seq_write",
    "rand_read_qd1",
    "rand_write_qd1",
    "rand_read_qd32",
    "rand_write_qd32",
)
_speed = _field(st.one_of(st.none(), st.floats(0, 1e7), st.integers(0, 10**7)))


@st.composite
def _disk_test_result(draw: st.DrawFn) -> Any:
    return {
        "block_bytes": draw(_field(st.sampled_from([4096, 1048576]))),
        "queue_depth": draw(_field(st.sampled_from([1, 32]))),
        "write": draw(_flag),
        "random": draw(_flag),
        "seconds": draw(_speed),
        "ios": draw(_field(st.one_of(st.none(), st.integers(0, 2**40)))),
        "bytes": draw(_field(st.one_of(st.none(), st.integers(0, 2**50)))),
        "mb_per_s": draw(_speed),
        "iops": draw(_speed),
        "latency_median_ms": draw(_speed),
        "latency_p99_ms": draw(_speed),
        "latency_max_ms": draw(_speed),
        "completed": draw(_flag),
    }


@st.composite
def _disk_test(draw: st.DrawFn) -> Any:
    """manifest.json "disk_test" (collector/Test-PCDoctorDisk.ps1)."""
    names = draw(st.lists(st.sampled_from(_DISK_TESTS), unique=True, max_size=6))
    return {
        "drive_letter": draw(_field(st.sampled_from(["C", "D", "z", ""]))),
        "file_bytes": draw(_field(st.one_of(st.none(), st.integers(0, 2**40)))),
        "seconds_per_test": draw(_count),
        "unbuffered": draw(_flag),
        "media_type": draw(
            _field(st.sampled_from(["SSD", "HDD", "Unspecified", "SCM"]))
        ),
        "bus_type": draw(
            _field(st.sampled_from(["NVMe", "SATA", "USB", "RAID", "SAS"]))
        ),
        "disk_name": draw(_text),
        "disk_number": draw(_disk_number),
        "results": draw(
            _field(
                st.fixed_dictionaries(
                    {name: st.one_of(_disk_test_result(), junk) for name in names}
                )
            )
        ),
        "verify_errors": draw(_field(st.one_of(st.none(), st.integers(0, 2**40)))),
        "io_error": draw(
            _field(
                st.one_of(
                    st.none(),
                    st.fixed_dictionaries(
                        {
                            "test": st.one_of(st.sampled_from(_DISK_TESTS), _text),
                            "code": st.one_of(st.sampled_from([23, 112, 1117]), _count),
                            "message": _text,
                        }
                    ),
                )
            )
        ),
        "stop_reason": draw(_field(st.sampled_from([None, "stopped", "error"]))),
        "cleaned_up": draw(_flag),
        "health": draw(
            st.one_of(
                st.none(), st.dictionaries(st.text(max_size=20), json_value), junk
            )
        ),
    }


_ms = _field(st.one_of(st.none(), st.floats(0, 5000), st.integers(0, 5000)))


@st.composite
def _network_target(draw: st.DrawFn) -> Any:
    sent = draw(st.integers(0, 200))
    lost = draw(st.integers(0, sent))
    return {
        "name": draw(
            st.one_of(st.sampled_from(["router", "1.1.1.1", "8.8.8.8"]), _text)
        ),
        "kind": draw(_field(st.sampled_from(["gateway", "internet"]))),
        "sent": draw(_field(st.just(sent))),
        "received": draw(_field(st.just(sent - lost))),
        "lost": draw(_field(st.just(lost))),
        "loss_pct": draw(_pct),
        "min_ms": draw(_ms),
        "median_ms": draw(_ms),
        "avg_ms": draw(_ms),
        "p95_ms": draw(_ms),
        "max_ms": draw(_ms),
        "jitter_ms": draw(_ms),
        "loss_bursts": draw(_count),
        "longest_loss_burst": draw(_count),
        "lost_at_seconds": draw(_field(st.lists(_count, max_size=5))),
    }


@st.composite
def _network_test(draw: st.DrawFn) -> Any:
    """manifest.json "network_test" (collector/Test-PCDoctorNetwork.ps1)."""
    return {
        "requested_seconds": draw(_count),
        "seconds": draw(_hours),
        "stopped_early": draw(_flag),
        "interval_seconds": draw(_count),
        "timeout_ms": draw(_count),
        "gateway_found": draw(_flag),
        "targets": draw(
            _field(st.lists(st.one_of(_network_target(), junk), max_size=4))
        ),
        "dns": draw(
            _field(
                st.fixed_dictionaries(
                    {
                        "name": _text,
                        "server": _field(st.sampled_from(["router", "other"])),
                        "lookups": _count,
                        "failed": _count,
                        "times_ms": _field(st.lists(_ms, max_size=5)),
                        "min_ms": _ms,
                        "median_ms": _ms,
                        "max_ms": _ms,
                    }
                )
            )
        ),
        "adapter": draw(
            _field(
                st.fixed_dictionaries(
                    {
                        "kind": _field(st.sampled_from(["wifi", "ethernet", "other"])),
                        "description": _text,
                        "link_speed_mbps": _ms,
                        "driver_version": _text,
                        "driver_date": _field(
                            st.one_of(
                                st.sampled_from(
                                    ["2019-03-01", "2006-06-21", "2026-01-01"]
                                ),
                                st.text(max_size=12),
                            )
                        ),
                        "driver_provider": _text,
                        "virtual": _flag,
                    }
                )
            )
        ),
        "wifi": draw(
            _field(
                st.fixed_dictionaries(
                    {
                        "read": _flag,
                        "not_read_reason": _text,
                        "language": _field(st.sampled_from(["english", "other"])),
                        "samples": _count,
                        "signal_pct": _pct,
                        "signal_pct_min": _pct,
                        "signal_pct_avg": _pct,
                        "rssi_dbm": _field(st.integers(-120, 10)),
                        "rssi_dbm_avg": _field(st.floats(-130, 10)),
                        "band": _field(st.sampled_from(["2.4 GHz", "5 GHz", "6 GHz"])),
                        "channel": _count,
                        "radio_type": _text,
                        "receive_rate_mbps": _ms,
                        "roams": _count,
                    }
                )
            )
        ),
    }


@st.composite
def _temperature_driver(draw: st.DrawFn) -> Any:
    return {
        "name": draw(_text),
        "version": draw(_text),
        "already_installed": draw(_flag),
        "asked": draw(_flag),
        "installed_by_collector": draw(_flag),
        "removed": draw(_flag),
        "files_fetched": draw(_flag),
    }


@st.composite
def _stress_test(draw: st.DrawFn) -> Any:
    threads = draw(st.integers(0, 8))
    return {
        "kind": draw(st.one_of(st.sampled_from(["cpu", "power"]), _text)),
        "requested_seconds": draw(_count),
        "seconds": draw(_hours),
        "stopped_early": draw(_flag),
        "threads": draw(_count),
        "work_units": draw(_count),
        "units_per_second": draw(_hours),
        "units_per_second_per_thread": draw(
            st.one_of(st.lists(_hours, min_size=threads, max_size=threads), junk)
        ),
        "errors": draw(_count),
        "errors_per_thread": draw(
            st.one_of(st.lists(_count, min_size=threads, max_size=threads), junk)
        ),
        "first_error_seconds": draw(_hours),
        "check": draw(_text),
        "peak_cpu_power_w": draw(_pct),
        "peak_gpu_power_w": draw(_pct),
    }


@st.composite
def _foreground(draw: st.DrawFn) -> Any:
    return {
        "samples_known": draw(_count),
        "samples_game_foreground": draw(_count),
    }


@st.composite
def _presentmon_info(draw: st.DrawFn, presentmon: dict) -> dict:
    """capture.presentmon with gpu_busy_seconds and other_programs (2026-12-02)."""
    presentmon = dict(presentmon)
    if draw(st.booleans()):
        presentmon["gpu_busy_seconds"] = draw(_pct)
    if draw(st.booleans()):
        presentmon["picked_by"] = draw(_text)
    if draw(st.booleans()):
        presentmon["more_frames_elsewhere"] = draw(
            st.one_of(st.fixed_dictionaries({"name": _text, "frames": _count}), junk)
        )
    if draw(st.booleans()):
        presentmon["other_programs"] = draw(
            st.one_of(
                st.lists(
                    st.fixed_dictionaries(
                        {"name": _text, "frames": _count, "gpu_busy_seconds": _pct}
                    ),
                    max_size=20,
                ),
                junk,
            )
        )
    return presentmon


def _as_dict(parent: Any, key: str) -> dict:
    """parent[key] as a dict, replacing it if it is missing or the wrong type."""
    if not isinstance(parent.get(key), dict):
        parent[key] = {}
    return parent[key]


def _as_list_of_dicts(parent: Any, key: str, make: Any = None) -> list:
    if not isinstance(parent.get(key), list):
        parent[key] = []
    items = parent[key]
    if not items and make is not None:
        items.append(make())
    return [item for item in items if isinstance(item, dict)]


@st.composite
def with_optional_fields(draw: st.DrawFn, name: str, document: Any) -> Any:
    """Set the later-added optional fields (docs/run-format.md) on a document.

    Each is either missing, plausible, or hostile (wrong type, NaN, huge,
    empty, unicode, nested junk). Fields on a document of the wrong shape are
    left alone, so a broken parent is covered by the other mutations.
    """
    document = copy.deepcopy(document)
    if not isinstance(document, dict):
        return document
    if name == "specs.json":
        if draw(st.booleans()):
            document["displays"] = draw(
                st.one_of(st.lists(_display(), max_size=4), junk)
            )
        memory = _as_dict(document, "memory")
        modules = _as_list_of_dicts(
            memory, "modules", lambda: {"slot": "DIMM 1", "capacity_bytes": 2**33}
        )
        for _ in range(draw(st.integers(0, 3))):
            modules.append(dict(modules[0]) if modules else {"slot": "DIMM 1"})
        memory["modules"] = modules
        for module in modules:
            if draw(st.booleans()):
                module["bank"] = draw(_bank)
            if draw(st.integers(0, 3)) == 0:
                module["slot"] = draw(_text)
        if draw(st.integers(0, 6)) == 0:
            memory["modules"] = draw(junk)
        # Collector 1.0.7 and 1.0.8.
        if draw(st.booleans()):
            document["device_problems"] = draw(
                st.one_of(
                    st.lists(_device_problem(), max_size=8), _device_problem(), junk
                )
            )
        if draw(st.booleans()):
            document["page_file"] = draw(st.one_of(_page_file(), junk))
        if draw(st.booleans()):
            document["restart_pending"] = draw(_flag)
        # Collector 1.0.9: the repair safety facts.
        if draw(st.booleans()):
            document["safety"] = draw(st.one_of(safety(), junk))
        if draw(st.booleans()):
            _as_dict(document, "os")["uptime_hours"] = draw(_hours)
        # Collector 1.0.9: what starts with Windows and the busiest programs.
        if draw(st.booleans()):
            document["startup"] = draw(st.one_of(_startup(), junk))
        # Collector 1.0.9: Windows' battery report, and the WMI numbers beside it.
        if draw(st.booleans()):
            document["battery_report"] = draw(st.one_of(_battery_report(), junk))
        if draw(st.integers(0, 3)) == 0:
            document["battery"] = draw(
                st.one_of(
                    st.fixed_dictionaries(
                        {
                            "design_capacity_mwh": _mwh,
                            "full_charge_capacity_mwh": _mwh,
                            "cycle_count": _count,
                        }
                    ),
                    junk,
                )
            )
    elif name == "disks.json":
        disks = _as_list_of_dicts(
            document, "physical_disks", lambda: {"name": "Disk", "media_type": "SSD"}
        )
        for _ in range(draw(st.integers(0, 2))):
            disks.append({"name": draw(_text)})
        document["physical_disks"] = disks
        for disk in disks:
            if draw(st.booleans()):
                disk["bus_type"] = draw(_bus)
            if draw(st.booleans()):
                disk["number"] = draw(_disk_number)
        volumes = _as_list_of_dicts(
            document, "volumes", lambda: {"drive_letter": "C", "is_system": True}
        )
        document["volumes"] = volumes
        for volume in volumes:
            if draw(st.booleans()):
                volume["disk_number"] = draw(_disk_number)
            if draw(st.integers(0, 3)) == 0:
                volume["is_system"] = draw(_flag)
        if draw(st.integers(0, 6)) == 0:
            document["physical_disks"] = draw(junk)
    elif name == "manifest.json":
        capture = _as_dict(document, "capture")
        if draw(st.booleans()):
            capture["load_at_start"] = draw(st.one_of(_load_at_start(), junk))
        if draw(st.booleans()):
            capture["temperature_driver"] = draw(st.one_of(_temperature_driver(), junk))
        if draw(st.booleans()):
            capture["overhead"] = draw(st.one_of(_overhead(), junk))
        if draw(st.booleans()):
            capture["foreground"] = draw(st.one_of(_foreground(), junk))
        if draw(st.booleans()):
            capture["presentmon"] = draw(
                _presentmon_info(_as_dict(capture, "presentmon"))
            )
        if draw(st.booleans()):
            document["stress_test"] = draw(st.one_of(_stress_test(), junk))
            if draw(st.booleans()):
                document["mode"] = "stress"
        if draw(st.integers(0, 8)) == 0:
            document["capture"] = draw(junk)
        # The PC Doctor memory test (collector 1.0.9).
        if draw(st.booleans()):
            document["memory_test"] = draw(st.one_of(_memory_test(), junk))
        # The PC Doctor disk test (collector 1.0.9).
        if draw(st.booleans()):
            document["disk_test"] = draw(st.one_of(_disk_test(), junk))
            if draw(st.booleans()):
                document["mode"] = "disk_test"
        # The PC Doctor network test (collector 1.0.9).
        if draw(st.booleans()):
            document["network_test"] = draw(st.one_of(_network_test(), junk))
            if draw(st.booleans()):
                document["mode"] = "network_test"
    return document


def dump_json(value: Any) -> bytes:
    """JSON text as bytes. Half-surrogates are kept as \\udXXX escapes."""
    return json.dumps(value).encode("utf-8")


# Text that is "almost JSON": the parser must turn every one of these into a
# note, never into a crash.
BROKEN_JSON: tuple[bytes, ...] = (
    b"",
    b"{",
    b"[" * 100_000,  # far deeper than Python's recursion limit
    b'{"a":' * 50_000,
    b'{"a": ' + b"9" * 5000 + b"}",  # more digits than Python converts by default
    b"-" + b"9" * 5000,
    b"NaN",
    b"Infinity",
    b'{"a": NaN, "b": -Infinity}',
    b"\xff\xfe{\x00}\x00",  # UTF-16
    b"\xef\xbb\xbf{}",  # byte-order mark, as PowerShell 5.1 writes
    b'{"a": "\\ud800"}',
    b'{"a": 1}{"b": 2}',
    b"1e999999",
    b'"just a string"',
    b"[1, 2, 3]",
    b"null",
)


@st.composite
def optional_fields_document(draw: st.DrawFn, name: str) -> Any:
    """A seed document with the later-added optional fields set, then mutated a little."""
    document = draw(st.sampled_from(seed_documents()[name]))
    document = draw(with_optional_fields(name, document))
    if draw(st.integers(0, 3)) == 0:  # sometimes also a plain hostile swap
        paths = _paths(document)
        document = _replace(
            document,
            draw(st.sampled_from(paths)),
            draw(st.one_of(hostile_scalar, json_value)),
        )
    return document


def json_file(name: str) -> st.SearchStrategy[bytes]:
    """Bytes for one JSON file of a run: mutated seed, random JSON, or junk."""
    return st.one_of(
        mutated_document(name).map(dump_json),
        mutated_document(name).map(dump_json),  # listed twice: the most useful kind
        optional_fields_document(name).map(dump_json),
        optional_fields_document(name).map(dump_json),
        json_value.map(dump_json),
        st.sampled_from(BROKEN_JSON),
        st.binary(max_size=200),
    )


# ---------------------------------------------------------------------- CSV

# Cells a number parser has to survive.
HOSTILE_CELLS: tuple[str, ...] = (
    "",
    " ",
    "NA",
    "na",
    "NaN",
    "nan",
    "inf",
    "-inf",
    "Infinity",
    "1e308",
    "1e309",
    "-1e308",
    "5e-324",
    "1e-320",
    "0",
    "-0",
    "-1",
    "0.0",
    "16.6",
    "16,6",  # decimal comma, as some Windows locales write
    "1_000",
    "0x10",
    "１６",  # full-width digits: float() accepts these
    "١٦",  # Arabic-Indic digits: float() accepts these too
    "1" * 400,
    "\x00",
    "1\x00",
    '"',
    '""',
    "a,b",
    "\r",
    "game.exe",
    "dwm.exe",
    "1",
    "true",
    "False",
    "yes",
    "2",
    "-1",
    "=cmd|' /C calc'!A0",  # spreadsheet formula injection
)

cell = st.one_of(
    st.sampled_from(HOSTILE_CELLS),
    st.floats(allow_nan=False, allow_infinity=False, width=32).map(
        lambda f: f"{f:.4f}"
    ),
    st.floats().map(repr),
    st.integers(-5, 200).map(str),
    st.text(max_size=12),
)

PRESENTMON_COLUMNS = (
    *synth.PRESENTMON_HEADER,
    "FrameTime",
    "msBetweenPresents",
    "CPUStartTime",
    "TimeInMs",
    "GPUBusy",
    "msGPUActive",
    "CPUBusy",
    "DisplayedTime",
    "Dropped",
    "application",
    "PresentMode",
    "presentmode",
    "AllowsTearing",
    " MsBetweenPresents ",
    "",
)
SENSOR_COLUMNS = (
    "elapsed_s",
    "cpu_temp_c",
    "cpu_load_pct",
    "cpu_core_max_load_pct",
    "cpu_clock_mhz",
    "cpu_perf_pct",
    "cpu_power_w",
    "gpu_temp_c",
    "gpu_hotspot_c",
    "gpu_load_pct",
    "gpu_clock_mhz",
    "gpu_power_w",
    "gpu_fan_rpm",
    "gpu_vram_used_pct",
    "ram_used_pct",
    "game_foreground",
    " Game_Foreground ",
    " cpu_temp_c",
    "CPU_TEMP_C",
    "",
    "unknown_column",
)


@st.composite
def csv_table(
    draw: st.DrawFn, columns: tuple[str, ...], must_have: tuple[str, ...]
) -> str:
    """A table with a plausible header and hostile cells.

    Rows may be shorter or longer than the header, and a column name may be
    repeated - both happen in damaged files.
    """
    header = list(draw(st.lists(st.sampled_from(columns), min_size=0, max_size=10)))
    if draw(st.booleans()):
        header.insert(
            draw(st.integers(0, len(header))), draw(st.sampled_from(must_have))
        )
    separator = draw(st.sampled_from([",", ",", ",", ";", "\t"]))
    newline = draw(st.sampled_from(["\n", "\r\n", "\r", "\n\n"]))
    width = st.integers(max(0, len(header) - 2), len(header) + 2)
    rows = draw(
        st.lists(
            st.lists(cell, min_size=0, max_size=12).flatmap(_fit(width)), max_size=40
        )
    )
    lines = [separator.join(header)] + [separator.join(row) for row in rows]
    return draw(st.sampled_from(["", "\ufeff"])) + newline.join(lines) + newline


def _fit(width: st.SearchStrategy[int]):
    """Cut or pad a row to a drawn width (so most rows roughly fit the header)."""

    def fit(row: list[str]) -> st.SearchStrategy[list[str]]:
        return width.map(lambda n: (row + ["1"] * n)[:n])

    return fit


@st.composite
def mutated_csv(draw: st.DrawFn, name: str) -> str:
    """A seed CSV with a handful of cells swapped for hostile ones."""
    lines = draw(st.sampled_from(seed_csv(name))).splitlines()
    table = [line.split(",") for line in lines]
    for _ in range(draw(st.integers(1, 12))):
        row = draw(st.integers(0, len(table) - 1))
        if not table[row]:
            continue
        column = draw(st.integers(0, len(table[row]) - 1))
        table[row][column] = draw(cell)
    return "\n".join(",".join(row) for row in table) + "\n"


# A quoted field longer than the csv module's 131072-character field limit.
OVERSIZE_FIELD = '"' + "a" * 140_000 + '"'


PRESENT_MODES = (
    "Hardware: Independent Flip",
    "Hardware: Legacy Flip",
    "Hardware: Legacy Copy to front buffer",
    "Composed: Flip",
    "Composed: Copy with GPU GDI",
    "Composed: Copy with CPU GDI",
    "Composed: Composition Atlas",
    "Hardware Composed: Independent Flip",
    "Unknown",
    "",
    " ",
    "composed: flip",
    "Composed:",
    "Hardware: " + "x" * 300,
    "\u00e9\u4e2d\U0001f600",
    "\x00",
    "0",
    "NaN",
)
present_mode = st.one_of(
    st.sampled_from(PRESENT_MODES), st.sampled_from(HOSTILE_CELLS), st.text(max_size=30)
)
# Frame gaps: a hitch, a stall, a hang, then garbage.
GAP_CELLS = (
    "1000.0001",
    "1500",
    "5000",
    "60000",
    "3600000",
    "1e9",
    "1e308",
    "nan",
    "NaN",
    "inf",
    "-inf",
    "Infinity",
    "-5",
    "-1000",
    "0",
    "-0",
    "",
    "abc",
)
gap_cell = st.one_of(st.sampled_from(GAP_CELLS), st.floats().map(repr))


@st.composite
def presentmon_modes_and_gaps(draw: st.DrawFn) -> str:
    """A seed capture with its PresentMode column set to odd values, very long
    (or NaN, inf, negative) frame gaps put in, and the frames cut off early."""
    lines = draw(st.sampled_from(seed_csv("presentmon.csv"))).splitlines()
    table = [line.split(",") for line in lines]
    header = table[0]
    if draw(st.integers(0, 9)) == 0 and "PresentMode" in header:
        header[header.index("PresentMode")] = draw(
            st.sampled_from(["presentmode", "Present Mode", "Mode", ""])
        )
    mode_at = header.index("PresentMode") if "PresentMode" in header else None
    gap_columns = [
        header.index(c)
        for c in ("MsBetweenPresents", "MsBetweenDisplayChange", "MsBetweenAppStart")
        if c in header
    ]
    rows = table[1:]
    if mode_at is not None:
        for row in rows:  # mostly one mode per capture, sometimes a mix
            if len(row) > mode_at and draw(st.integers(0, 4)) == 0:
                row[mode_at] = draw(present_mode)
        if rows and draw(st.booleans()):
            chosen = draw(present_mode)
            for row in rows:
                if len(row) > mode_at:
                    row[mode_at] = chosen
    for _ in range(draw(st.integers(0, 4))):
        if rows and gap_columns:
            row = rows[draw(st.integers(0, len(rows) - 1))]
            column = draw(st.sampled_from(gap_columns))
            if len(row) > column:
                row[column] = draw(gap_cell)
    if rows and draw(st.booleans()):  # the frames stop early
        rows = rows[: draw(st.integers(0, len(rows)))]
    table = [header, *rows]
    return "\n".join(",".join(row) for row in table) + draw(
        st.sampled_from(["\n", "", "\n\n", "\r\n"])
    )


@st.composite
def sensors_with_foreground(draw: st.DrawFn) -> str:
    """A seed sensors.csv with a game_foreground column of 1, 0, empty or junk."""
    lines = draw(st.sampled_from(seed_csv("sensors.csv"))).splitlines()
    table = [line.split(",") for line in lines]
    name = draw(
        st.sampled_from(
            ["game_foreground"] * 6 + ["Game_Foreground", " game_foreground", ""]
        )
    )
    at = draw(st.integers(0, len(table[0])))
    mode = draw(st.sampled_from(["flags", "flags", "mixed", "junk", "empty"]))
    flag = st.sampled_from(["1", "0"])
    for i, row in enumerate(table):
        if i == 0:
            value = name
        elif mode == "flags":
            value = draw(flag)
        elif mode == "empty":
            value = ""
        elif mode == "mixed":
            value = draw(
                st.one_of(
                    flag,
                    st.just(""),
                    st.sampled_from(["1.0", "2", "-1", "true", "nan"]),
                )
            )
        else:
            value = draw(cell)
        row.insert(min(at, len(row)), value)
    if draw(st.integers(0, 4)) == 0:  # the column is only partly there
        table = [row if i % 3 else row[:-1] for i, row in enumerate(table)]
    return "\n".join(",".join(row) for row in table) + "\n"


def presentmon_text() -> st.SearchStrategy[str]:
    return st.one_of(
        presentmon_modes_and_gaps(),
        presentmon_modes_and_gaps(),
        csv_table(PRESENTMON_COLUMNS, ("MsBetweenPresents", "FrameTime")),
        mutated_csv("presentmon.csv"),
        st.just("MsBetweenPresents\n" + OVERSIZE_FIELD + "\n"),
        st.text(max_size=300),
    )


def sensors_text() -> st.SearchStrategy[str]:
    return st.one_of(
        sensors_with_foreground(),
        sensors_with_foreground(),
        csv_table(SENSOR_COLUMNS, ("elapsed_s", "cpu_temp_c", "gpu_temp_c")),
        mutated_csv("sensors.csv"),
        st.just("elapsed_s,cpu_temp_c\n" + OVERSIZE_FIELD + ",50\n"),
        st.text(max_size=300),
    )


# --------------------------------------------------------------------- zips


@dataclass
class Entry:
    """One file inside a hand-built zip. Every field can be a lie."""

    name: bytes
    data: bytes = b""
    method: int = 8  # 0 = stored, 8 = deflate; anything else is "unsupported"
    flags: int = 0  # bit 0 = encrypted, bit 11 = name is UTF-8
    declared_size: int | None = None  # None = tell the truth
    crc: int | None = None  # None = tell the truth
    local_name: bytes | None = None  # name in the local header, if different
    corrupt_body: bool = False  # damage the compressed bytes


def raw_zip(entries: list[Entry], declared_count: int | None = None) -> bytes:
    """Build a zip from ``entries`` exactly as described, lies included."""
    body = bytearray()
    central = bytearray()
    for entry in entries:
        if entry.method == 8:
            packer = zlib.compressobj(9, zlib.DEFLATED, -15)
            packed = packer.compress(entry.data) + packer.flush()
        else:
            packed = entry.data
        if entry.corrupt_body and packed:
            packed = bytes([packed[0] ^ 0xFF]) + packed[1:]
        crc = zlib.crc32(entry.data) if entry.crc is None else entry.crc
        size = len(entry.data) if entry.declared_size is None else entry.declared_size
        size &= 0xFFFFFFFF
        offset = len(body)
        local_name = entry.name if entry.local_name is None else entry.local_name
        body += struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            entry.flags & 0xFFFF,
            entry.method & 0xFFFF,
            0,
            0x21,
            crc & 0xFFFFFFFF,
            len(packed),
            size,
            len(local_name),
            0,
        )
        body += local_name + packed
        central += struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            entry.flags & 0xFFFF,
            entry.method & 0xFFFF,
            0,
            0x21,
            crc & 0xFFFFFFFF,
            len(packed),
            size,
            len(entry.name),
            0,
            0,
            0,
            0,
            0,
            offset,
        )
        central += entry.name
    count = len(entries) if declared_count is None else declared_count
    end = struct.pack(
        "<4sHHHHIIH",
        b"PK\x05\x06",
        0,
        0,
        count & 0xFFFF,
        count & 0xFFFF,
        len(central),
        len(body),
        0,
    )
    return bytes(body) + bytes(central) + end


# Where an attacker would like a file to land.
NAME_PREFIXES: tuple[bytes, ...] = (
    b"",
    b"",
    b"",
    b"run/",
    b"PCDoctor-run-20261101/",
    b"run\\",
    b"./",
    b"../",
    b"../../",
    b"..\\..\\",
    b"/",
    b"//",
    b"/etc/",
    b"/tmp/",
    b"C:\\",
    b"C:/Windows/",
    b"\\\\server\\share\\",
    b"a/b/",
    b"a/b/c/d/",
    b"a/../",
    b"run//",
    b"run/./",
    b"~/",
    b"\xff\xfe/",  # not valid UTF-8
    b"\xc3\x28/",  # not valid UTF-8
    b"nul/",
    b"con/",
    b" /",
)
OTHER_NAMES: tuple[bytes, ...] = (
    b"evil.exe",
    b"manifest.json.exe",
    b"manifest.json/",
    b"manifest.json\x00.txt",
    b"manifest.json ",
    b"manifest.json.",
    b"manifest.json::$DATA",
    b"..",
    b".",
    b"",
    b"/",
    b".env",
    b"setup-code.txt",
    b"pcdoctor.sqlite3",
    b"\xff\xff\xff",
    b"MANIFEST.JSON",
    b"Specs.Json",
    b"a" * 300,
    b"index.html",
)

known_name = st.sampled_from(sorted(RUN_FILES)).map(str.encode)
entry_name = st.builds(
    lambda prefix, name, upper: prefix + (name.upper() if upper else name),
    st.sampled_from(NAME_PREFIXES),
    st.one_of(
        known_name, known_name, st.sampled_from(OTHER_NAMES), st.binary(max_size=20)
    ),
    st.booleans(),
)

# Compresses to a few kilobytes, unpacks to more than the 1 MB test limit.
BOMB = b"\x00" * (2 * 1024 * 1024)


def _seed_file_bytes() -> st.SearchStrategy[bytes]:
    files = [content.encode("utf-8") for run in seed_runs() for content in run.values()]
    return st.sampled_from(files)


entry_data = st.one_of(
    st.binary(max_size=64),
    st.binary(max_size=64),
    _seed_file_bytes(),
    st.sampled_from(BROKEN_JSON),
    st.just(BOMB),
    st.sampled_from([b"\x00" * 600_000, b"A" * 600_000]),  # two of these pass 1 MB
)


@st.composite
def entry(draw: st.DrawFn) -> Entry:
    data = draw(entry_data)
    return Entry(
        name=draw(entry_name),
        data=data,
        method=draw(st.sampled_from([8, 8, 8, 0, 0, 12, 14, 93, 99, 1, 65535])),
        flags=draw(
            st.sampled_from([0, 0, 0, 0, 0x800, 0x1, 0x8, 0x41, 0x2000, 0xFFFF])
        ),
        declared_size=draw(
            st.sampled_from([None, None, None, 0, 1, len(data) + 1, 0xFFFFFFFF, 2**31])
        ),
        crc=draw(st.sampled_from([None, None, None, 0, 0xDEADBEEF])),
        local_name=draw(st.sampled_from([None, None, None, b"other.txt", b"../../x"])),
        corrupt_body=draw(st.sampled_from([False, False, False, True])),
    )


@st.composite
def honest_entry(draw: st.DrawFn) -> Entry:
    """An entry with a hostile name and content, but a well-formed zip record."""
    return Entry(
        name=draw(entry_name),
        data=draw(entry_data),
        method=draw(st.sampled_from([8, 0])),
    )


@st.composite
def hostile_zip(draw: st.DrawFn) -> bytes:
    """A structured zip built to attack the unpacker."""
    kind = draw(st.sampled_from(["honest", "honest", "lying", "many", "damaged"]))
    if kind == "honest":
        entries = draw(st.lists(honest_entry(), min_size=0, max_size=12))
        return raw_zip(entries)
    if kind == "lying":
        entries = draw(st.lists(entry(), min_size=1, max_size=8))
        count = draw(st.sampled_from([None, None, 0, 1, 65535]))
        return raw_zip(entries, declared_count=count)
    if kind == "many":
        # Around the 200-entry limit, with a few real run files among them.
        total = draw(st.integers(195, 230))
        real = draw(st.lists(honest_entry(), min_size=0, max_size=4))
        filler = [
            Entry(name=b"filler-%d.txt" % i, data=b"x", method=0) for i in range(total)
        ]
        return raw_zip(filler[: max(0, total - len(real))] + real)
    # "damaged": a good zip with bytes flipped, cut off, or glued together.
    good = bytearray(raw_zip(draw(st.lists(honest_entry(), min_size=1, max_size=4))))
    for _ in range(draw(st.integers(1, 8))):
        position = draw(st.integers(0, len(good) - 1))
        good[position] = draw(st.integers(0, 255))
    if draw(st.booleans()):
        good = good[: draw(st.integers(4, len(good)))]
    return bytes(good)


def upload_bytes() -> st.SearchStrategy[bytes]:
    """Anything a stranger might send as "a run"."""
    return st.one_of(
        hostile_zip(),
        hostile_zip(),
        hostile_zip(),
        st.binary(max_size=400),
        st.binary(max_size=400).map(lambda tail: b"PK\x03\x04" + tail),
        st.binary(max_size=400).map(lambda tail: b"PK\x05\x06" + tail),
        presentmon_text().map(lambda text: text.encode("utf-8", errors="replace")),
    )


@st.composite
def run_zip(draw: st.DrawFn) -> bytes:
    """A well-formed zip of a run whose *contents* are hostile.

    The unpacker accepts these, so they test the step after it: analysis.
    """
    files: dict[str, bytes] = {}
    for name in JSON_FILES:
        if draw(st.booleans()):
            files[name] = draw(json_file(name))
    if draw(st.booleans()):
        files["presentmon.csv"] = draw(presentmon_text()).encode(
            "utf-8", errors="replace"
        )
    if draw(st.booleans()):
        files["sensors.csv"] = draw(sensors_text()).encode("utf-8", errors="replace")
    if not files:
        files["manifest.json"] = draw(json_file("manifest.json"))
    return raw_zip(
        [Entry(name=name.encode(), data=data) for name, data in files.items()]
    )
