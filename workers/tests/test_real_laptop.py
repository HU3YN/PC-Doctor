"""Lessons from a real thin laptop (HP Spectre x360 13t, Core i7-1065G7,
soldered LPDDR4, SK hynix NVMe; 2026-12-18). Reduced copies of the fields
the rules read; nothing that identifies the owner."""

from __future__ import annotations

import copy
from typing import Any

from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import battery, disktest, events, performance, safety, system

from .conftest import make_frames, make_run, make_sensors

T = Thresholds()

# Win32_PhysicalMemory as the collector wrote it on that laptop.
LPDDR4 = {
    "slot": "Bottom - on board",
    "capacity_bytes": 8 * 1024**3,
    "speed_mhz": 4267,
    "configured_speed_mhz": 3733,
    "manufacturer": "Micron",
    "part_number": "MT53E1G32D4NQ_046",
    "type": "LPDDR4",
    "form_factor": None,
    "bank": "BANK 0",
}
LAPTOP_SPECS: dict[str, Any] = {
    "system": {
        "manufacturer": "HP",
        "model": "HP Spectre x360 Convertible 13t-aw000",
        "type": "laptop",
    },
    "memory": {
        "total_bytes": 16 * 1024**3,
        "slots_total": 2,
        "modules": [LPDDR4, {**LPDDR4, "bank": "BANK 2"}],
    },
    "battery_report": {
        "design_capacity_mwh": 60768,
        "full_charge_capacity_mwh": 58212,
        "cycle_count": 114,
        "recent_usage": {"entries": 321, "on_battery": 300, "on_ac": 21},
    },
}


def limit_event(seconds: int, time: str) -> dict[str, Any]:
    return {
        "time": time,
        "provider": "Microsoft-Windows-Kernel-Processor-Power",
        "id": 37,
        "level": "Warning",
        "message": "The speed of processor 7 in group 0 is being limited by system firmware. "
        f"The processor has been in this reduced performance state for {seconds} seconds "
        "since the last report.",
        "data": {},
    }


# The laptop's 11 events: long totals are the time asleep between reports.
LIMIT_EVENTS = [
    limit_event(s, f"2026-12-{d:02d}T08:00:00Z")
    for d, s in enumerate([330850, 71, 327963, 495571, 71, 448084, 259384, 71, 71, 71, 71], start=1)
]


def laptop_specs(**changes: Any) -> dict[str, Any]:
    specs = copy.deepcopy(LAPTOP_SPECS)
    specs.update(changes)
    return specs


# ---------------------------------------------------------- memory.slow_speed


def test_soldered_lpddr_memory_gets_no_xmp_advice():
    run = make_run(specs=laptop_specs())
    assert system.soldered_memory(run)
    assert system.slow_speed(run, T) == []


def test_soldered_memory_is_found_by_type_slot_or_missing_sticks():
    sodimm = {**LPDDR4, "type": "DDR4", "slot": "DIMM 1", "form_factor": "SODIMM"}
    desktop = {"system": {"type": "desktop"}}
    # DDR4 called "onboard" on a mini PC: still soldered.
    onboard = make_run(specs={**desktop, "memory": {"modules": [{**sodimm, "slot": "Onboard"}]}})
    assert system.soldered_memory(onboard)
    # A laptop listing no stick at all: nothing to plug in.
    bare = make_run(specs=laptop_specs(memory={"modules": [{**sodimm, "form_factor": None}]}))
    assert system.soldered_memory(bare)
    # Plug-in sticks: not soldered.
    assert not system.soldered_memory(make_run(specs=laptop_specs(memory={"modules": [sodimm]})))
    dimm = {**sodimm, "form_factor": "DIMM", "speed_mhz": 3600, "configured_speed_mhz": 2133}
    desk = make_run(specs={**desktop, "memory": {"modules": [dimm, dimm]}})
    assert not system.soldered_memory(desk)
    # A desktop below its rating still gets the XMP note, unchanged.
    assert "turn on XMP" in system.slow_speed(desk, T)[0].next_checks[0]


def test_laptop_with_sodimm_below_rating_gets_a_note_without_xmp():
    sodimm = {
        **LPDDR4,
        "type": "DDR4",
        "slot": "DIMM 1",
        "form_factor": "SODIMM",
        "speed_mhz": 3200,
        "configured_speed_mhz": 2666,
    }
    run = make_run(specs=laptop_specs(memory={"modules": [sodimm, sodimm]}))
    (finding,) = system.slow_speed(run, T)
    assert finding.severity is Severity.INFO
    text = finding.summary + " ".join(finding.next_checks)
    assert "no XMP setting" in finding.summary
    assert "turn on XMP" not in text and "BIOS" not in text


def test_stutter_and_cpu_limited_steps_do_not_tell_a_laptop_to_enable_xmp():
    sensors = make_sensors(gpu_load_pct=[50.0] * 30, cpu_core_max_load_pct=[99.0] * 30)
    run = make_run(specs=laptop_specs(), sensors=sensors)
    (limited,) = performance.cpu_limited(run, T)
    assert not any("XMP" in c for c in limited.next_checks)
    assert limited.next_checks[0].startswith("Close background programs")
    sodimm = {**LPDDR4, "type": "DDR4", "slot": "DIMM 1", "form_factor": "SODIMM"}
    run = make_run(specs=laptop_specs(memory={"modules": [sodimm]}), sensors=sensors)
    (limited,) = performance.cpu_limited(run, T)
    assert "no XMP to turn on" in limited.next_checks[0]
    # A desktop keeps the advice.
    desk = make_run(specs={"system": {"type": "desktop"}}, sensors=sensors)
    assert "turn on XMP" in performance.cpu_limited(desk, T)[0].next_checks[0]


def test_stutter_step_drops_xmp_on_a_laptop():
    # Two 125 ms hitches over a minute apart: stutter (see test_stutter_edges).
    smooth = [7.8125] * (10 * 128) + [125.0] + [7.8125] * (70 * 128) + [125.0]
    frames = make_frames(smooth + [7.8125] * (125 * 128))
    desktop = make_run(specs={"system": {"type": "desktop"}}, frames=frames)
    laptop = make_run(specs=laptop_specs(), frames=frames)
    (on_desktop,) = performance.stutter(desktop, T)
    assert any("XMP" in c for c in on_desktop.next_checks)
    (on_laptop,) = performance.stutter(laptop, T)
    assert not any("XMP" in c for c in on_laptop.next_checks)
    assert performance._NO_XMP_ON in on_laptop.next_checks


# -------------------------------------------------- cpu.firmware_speed_limit


def test_firmware_limit_on_a_thin_laptop_on_battery_is_a_note():
    run = make_run(specs=laptop_specs(), events=LIMIT_EVENTS)
    (finding,) = events.firmware_speed_limit(run, T)
    assert finding.severity is Severity.INFO
    assert "routine power management" in finding.summary
    assert "300 of the last 321" in finding.summary
    assert "plugged into its own charger" in finding.summary
    assert finding.evidence["laptop"] is True


def test_battery_alone_makes_it_a_laptop():
    specs = laptop_specs(system={"type": "unknown"})
    run = make_run(specs=specs, events=LIMIT_EVENTS)
    assert events.firmware_speed_limit(run, T)[0].severity is Severity.INFO


def test_battery_null_with_a_battery_report_is_still_a_battery():
    # This HP has no root/wmi battery classes, so specs.json "battery" is
    # null in every run; only powercfg's battery report has the numbers.
    specs = laptop_specs(battery=None, system={"type": "unknown"})
    facts = battery.battery_facts(make_run(specs=specs))
    assert facts is not None and facts.from_report and facts.cycles == 114
    assert events._on_laptop(make_run(specs=specs))
    # 95.8% health: judged (an empty list, not None for "cannot tell"), no finding.
    run = make_run(specs=specs)
    assert system.battery_worn(run, T) == []
    assert not battery.battery_cycles_high(run, T)
    # The same laptop with a worn battery is judged from the report.
    specs["battery_report"]["full_charge_capacity_mwh"] = 30000
    (finding,) = system.battery_worn(make_run(specs=specs), T)
    assert finding.severity is Severity.WARNING
    assert finding.evidence["from_battery_report"] is True


def test_a_desktop_with_a_ups_battery_is_not_a_laptop():
    # A UPS on USB is a battery to Windows, with a battery report: the
    # desktop's firmware limit must still warn, not read as laptop power saving.
    specs = laptop_specs(system={"type": "desktop"})
    run = make_run(specs=specs, events=LIMIT_EVENTS)
    (finding,) = events.firmware_speed_limit(run, T)
    assert finding.severity is Severity.WARNING
    assert finding.evidence["laptop"] is False
    assert "laptop" not in finding.title.lower()


def test_firmware_limit_on_a_laptop_still_warns_with_a_slow_cpu_or_throttling():
    slow = make_sensors(cpu_perf_pct=[60.0] * 30, cpu_load_pct=[90.0] * 30)
    run = make_run(specs=laptop_specs(), events=LIMIT_EVENTS, sensors=slow)
    assert events.firmware_speed_limit(run, T)[0].severity is Severity.WARNING
    # Thermal throttling measured in the same run.
    hot = make_sensors(
        cpu_temp_c=[60.0] * 20 + [99.0] * 20,
        cpu_perf_pct=[180.0] * 20 + [95.0] * 20,
        cpu_load_pct=[100.0] * 40,
    )
    run = make_run(specs=laptop_specs(), events=LIMIT_EVENTS, sensors=hot)
    from pcdoctor_analysis.rules import thermal

    assert thermal.cpu_throttling(run, T), "test data must throttle"
    assert events.firmware_speed_limit(run, T)[0].severity is Severity.WARNING
    # The real load test: busy at 174% of base speed. A note.
    fast = make_sensors(cpu_perf_pct=[174.0] * 30, cpu_load_pct=[100.0] * 30)
    run = make_run(specs=laptop_specs(), events=LIMIT_EVENTS, sensors=fast)
    assert events.firmware_speed_limit(run, T)[0].severity is Severity.INFO


def test_firmware_limit_on_a_desktop_is_unchanged():
    run = make_run(specs={"system": {"type": "desktop"}}, events=LIMIT_EVENTS)
    (finding,) = events.firmware_speed_limit(run, T)
    assert finding.severity is Severity.WARNING
    assert finding.evidence["laptop"] is False


# ----------------------------------------------- BitLocker during a disk test

# The real disk test, run while BitLocker decrypted C: in the background.
BUSY_RESULTS = {
    "seq_read": (253.3, 242, 1.355, 46.05),
    "seq_write": (351.2, 335, 1.082, 43.804),
    "rand_read_qd1": (1.4, 346, 0.388, 34.978),
    "rand_write_qd1": (1.5, 358, 0.223, 37.702),
    "rand_read_qd32": (98.9, 24135, 0.253, 30.868),
    "rand_write_qd32": (59.4, 14508, 0.266, 27.93),
}


def busy_disk_run(**fields: Any) -> RunData:
    test = {
        "drive_letter": "C",
        "file_bytes": 1024**3,
        "media_type": "SSD",
        "bus_type": "NVMe",
        "disk_name": "SK hynix PC601 HFS001TD9TNG-L2A0A",
        "results": {
            name: {
                "seconds": 10,
                "ios": 2416,
                "mb_per_s": mb,
                "iops": iops,
                "latency_median_ms": median,
                "latency_p99_ms": p99,
            }
            for name, (mb, iops, median, p99) in BUSY_RESULTS.items()
        },
        "verify_errors": 0,
        **fields,
    }
    return RunData(
        manifest={"schema_version": 1, "mode": "disk_test", "disk_test": test},
        specs={},
        events=[],
        events_collected=False,
        event_window_days=None,
        disks={},
        frames=None,
        sensors=None,
    )


DECRYPTING = {"protection": "suspended", "conversion": "decrypting", "percent_encrypted": 36}
DONE = {"protection": "on", "conversion": "encrypted", "percent_encrypted": 100}


def test_disk_test_during_bitlocker_decryption_is_a_note_not_slow_disk():
    # Before 1.0.9 recorded it, this warned "far slower than a working NVMe SSD".
    assert busy_disk_run().manifest["disk_test"].get("bitlocker_start") is None
    (plain,) = disktest.slow_disk(busy_disk_run(), T)
    assert plain.severity is Severity.WARNING
    for fields in (
        {"bitlocker_start": DECRYPTING, "bitlocker_end": DECRYPTING},
        {"bitlocker_start": DONE, "bitlocker_end": DECRYPTING},  # started during the test
        {"bitlocker_start": {**DECRYPTING, "conversion": "encrypting"}, "bitlocker_end": None},
    ):
        (finding,) = disktest.slow_disk(busy_disk_run(**fields), T)
        assert finding.severity is Severity.INFO, fields
        assert "BitLocker" in finding.title
        assert "not a fair measure" in finding.summary
        assert "run the disk test again" in finding.next_checks[0]
    (finding,) = disktest.slow_disk(busy_disk_run(bitlocker_start=DECRYPTING), T)
    assert "decrypting C: (36% still encrypted)" in finding.summary
    assert finding.evidence["bitlocker"] == "decrypting C: (36% still encrypted)"


def test_disk_test_with_bitlocker_idle_or_garbage_still_judges_speed():
    for state in (
        DONE,
        {"conversion": "decryption_paused", "percent_encrypted": 36},
        {"conversion": ["decrypting"]},
        "decrypting",
        None,
    ):
        run = busy_disk_run(bitlocker_start=state, bitlocker_end=state)
        assert disktest.slow_disk(run, T)[0].severity is Severity.WARNING, state
    weird = busy_disk_run(bitlocker_start={"conversion": "decrypting", "percent_encrypted": 1e400})
    (finding,) = disktest.slow_disk(weird, T)
    assert finding.severity is Severity.INFO
    assert "BitLocker was decrypting C: during the test" in finding.summary


def test_bitlocker_note_says_decrypting_instead_of_only_suspended():
    drive = {"drive": "C:", "system": True, "encrypted": True, **DECRYPTING}
    run = make_run(specs={"safety": {"bitlocker": {"source": "wmi", "drives": [drive]}}})
    (finding,) = safety.bitlocker_on(run, T)
    assert finding.title == "BitLocker is decrypting drive C:"
    assert "decrypting C: (36% still encrypted)" in finding.summary
    assert "Protection is suspended right now" not in finding.summary
    assert finding.evidence["converting"] == {"C:": "decrypting C: (36% still encrypted)"}
    # Encrypting: still "on", with the progress.
    encrypting = {**drive, "protection": "on", "conversion": "encrypting", "percent_encrypted": 40}
    run = make_run(specs={"safety": {"bitlocker": {"drives": [encrypting]}}})
    (finding,) = safety.bitlocker_on(run, T)
    assert finding.title == "BitLocker is on for drive C:"
    assert "encrypting C: (40% done)" in finding.summary
    # Fully encrypted: unchanged.
    done = {**drive, **DONE}
    run = make_run(specs={"safety": {"bitlocker": {"drives": [done]}}})
    (finding,) = safety.bitlocker_on(run, T)
    assert "Right now" not in finding.summary and "converting" not in finding.evidence
