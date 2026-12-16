"""Shared data types: findings, severities and fault categories."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from enum import StrEnum
from typing import Any


class Severity(StrEnum):
    """How much a finding matters.

    critical: hardware is failing, data is at risk, or the PC is unstable.
    warning:  a real problem that hurts performance or reliability.
    info:     worth knowing; often explains the numbers rather than a fault.
    """

    CRITICAL = "critical"
    WARNING = "warning"
    INFO = "info"

    @property
    def rank(self) -> int:
        return {"critical": 3, "warning": 2, "info": 1}[self.value]


# Fault categories. The work log uses the same list so that a logged repair
# and an automatic finding can be matched to each other.
CATEGORIES: dict[str, str] = {
    "thermal": "Thermal / cooling",
    "power": "Power / PSU",
    "memory": "Memory (RAM)",
    "storage": "Storage (SSD / HDD)",
    "gpu": "Graphics card",
    "cpu": "Processor",
    "motherboard": "Motherboard / BIOS",
    "driver": "Driver",
    "os": "Windows / software",
    "performance": "Performance",
    "network": "Network",
    "peripheral": "Peripheral / display",
    "no_fault_found": "No fault found",
    "other": "Other",
}


@dataclass
class Finding:
    """One thing the rules engine found, written for a person to read."""

    code: str  # stable id, e.g. "thermal.cpu_hot"
    category: str  # key of CATEGORIES
    severity: Severity
    title: str  # one line
    summary: str  # plain English, the way a technician would explain it
    next_checks: list[str] = field(default_factory=list)  # what to do next, in order
    evidence: dict[str, Any] = field(default_factory=dict)  # the numbers behind it
    # Stop codes / event ids involved, e.g. ["0x124", "WHEA-18"]. Used to find
    # earlier work-log cases with the same code.
    error_codes: list[str] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        d = asdict(self)
        d["severity"] = self.severity.value
        return d


@dataclass(frozen=True)
class Thresholds:
    """Every number the rules compare against, in one place.

    These are starting values from common technician practice and component
    limits. They are meant to be tuned against the labeled fault set (Phase 2);
    docs/rules.md explains each one.
    """

    # --- frame times
    spike_ratio: float = 2.0  # a spike is a frame > this x the recent median...
    spike_min_extra_ms: float = 8.0  # ...and at least this much longer than it
    spike_window_frames: int = 30  # "recent" = this many previous frames
    hitch_ms: float = 100.0  # a spike this long is a hitch you clearly feel
    stutter_spikes_per_min_warn: float = 4.0
    stutter_low_ratio_warn: float = 0.45  # 1% low below this share of the average
    # One burst of hitches, then smooth play, is not a stuttering run: a level,
    # round or mission loading in does that once (the owner's label for two
    # GTA V runs, 2026-12-08). All hitches within this span...
    burst_max_span_s: float = 60.0
    # ...followed by at least this much smooth play, judged on its own...
    burst_min_after_s: float = 120.0
    # ...with this much either side of the burst left out of that judgement.
    burst_pad_s: float = 2.0
    min_frames_for_stats: int = 300
    # A frame longer than this is a "long gap" (alt-tab, loading screen, pause
    # menu or a real freeze): reported on its own and left out of the stutter
    # numbers, so a few of them cannot hide how smooth the rest was.
    long_gap_ms: float = 1000.0
    # Frames ending this long before the capture did = the game stopped presenting.
    frames_stop_early_s: float = 15.0
    # This share of the game's frames presented through the desktop compositor
    # ("Composed: ..." in PresentMon) = windowed / borderless without flip.
    composed_share: float = 0.8
    # --- bottleneck
    gpu_limited_load_pct: float = 95.0
    # Below this median GPU load, with no frame times, nothing was being played:
    # the capture caught an idle PC and the performance checks say nothing.
    idle_gpu_load_pct: float = 15.0
    cpu_limited_gpu_load_below_pct: float = 85.0
    cpu_limited_core_load_pct: float = 85.0
    # --- temperatures (deg C)
    cpu_temp_warn_c: float = 90.0
    cpu_temp_crit_c: float = 100.0
    cpu_temp_sustained_c: float = 85.0
    cpu_temp_sustained_share: float = 0.25  # share of the run above the line
    # The CPU temperature lines are judged on the level the CPU held for this
    # many seconds in a row, not on its single hottest reading: a 1-second
    # sample at 100 °C (a boost burst or a sensor blip) made a normal PC
    # "critical" (review 2026-12-15). A time, not a percentile, so a short heat
    # soak in a long capture still counts and a short capture is not stricter.
    cpu_temp_held_s: float = 10.0
    gpu_temp_warn_c: float = 87.0
    gpu_temp_crit_c: float = 95.0
    gpu_hotspot_warn_c: float = 100.0
    gpu_hotspot_crit_c: float = 110.0
    # AMD Radeon cards: AMD has described hot spot (junction) readings up to
    # about 110 °C as normal operation, so they warn only above this...
    gpu_hotspot_amd_warn_c: float = 110.0
    # ...and on any card, a hot spot this far above the core temperature (held
    # for cpu_temp_held_s) points at dried paste or a poorly seated cooler.
    gpu_hotspot_gap_warn_c: float = 25.0
    ssd_temp_warn_c: float = 70.0
    hdd_temp_warn_c: float = 55.0
    # --- throttling
    throttle_hot_c: float = 90.0
    throttle_cool_c: float = 85.0
    throttle_clock_drop: float = 0.15  # clock at least 15% lower when hot
    throttle_min_samples: int = 5
    throttle_min_load_pct: float = 50.0
    gpu_throttle_hot_c: float = 84.0
    gpu_throttle_cool_c: float = 78.0
    gpu_throttle_min_load_pct: float = 90.0
    # A CPU clock column where one value covers this share of the readings is
    # a label, not a measurement: on AMD Ryzen, LibreHardwareMonitor's "Cores
    # (Average)" can sit at one P-state value for the whole run (the owner's
    # 9800X3D read 5225 MHz throughout 3 of 9 real captures and at nearly
    # every reading in the rest). The throttling check then uses the Windows
    # performance counter instead.
    cpu_clock_flat_share: float = 0.9
    # --- memory / vram
    ram_used_warn_pct: float = 95.0
    vram_used_warn_pct: float = 97.0
    # --- storage
    ssd_wear_warn_pct: float = 80.0
    ssd_wear_crit_pct: float = 95.0
    low_space_free_share: float = 0.10
    low_space_system_free_gb: float = 15.0
    low_space_min_volume_gb: float = 8.0  # ignore recovery / EFI partitions
    # A drive other than Windows' under the share line warns only when it also
    # has less than this left; a 4 TB data drive with 300 GB free is a note,
    # not a fault (review 2026-12-15).
    low_space_data_floor_gb: float = 50.0
    # --- events
    unexpected_shutdowns_crit: int = 3
    bluescreens_crit: int = 3
    whea_corrected_warn: int = 1
    display_driver_resets_warn: int = 1
    # Kernel-Processor-Power event 37 ("speed ... limited by system firmware")
    # says how long the limit lasted. Short limits are logged on healthy PCs
    # too (review 2026-12-15: one event of "0 seconds" warned), so it warns
    # only when the firmware held one processor back this long in total over
    # the event window...
    firmware_limit_warn_s: float = 600.0
    # ...or when the capture measured the CPU below this share of its rated
    # speed for most of the run (median of the Windows performance counter).
    firmware_limit_perf_pct: float = 90.0
    # --- system
    gpu_driver_old_months: int = 18
    battery_wear_warn_pct: float = 40.0  # capacity lost versus design
    battery_wear_note_pct: float = 30.0  # lost this much: a note to plan a replacement
    # Laptop battery report (collector battery_report, rules/battery.py).
    battery_wear_fast_pts_per_month: float = 3.0  # health points lost per 30 days
    battery_wear_fast_min_days: float = 28.0  # history at least this long to judge a trend
    battery_typical_rated_cycles: int = 500  # what many laptop batteries are rated for
    battery_calibration_jump_pts: float = 5.0  # full charge rising this many points of design
    battery_short_runtime_s: float = 9000.0  # Windows' estimate on a full charge
    battery_healthy_pct: float = 80.0  # health at or above this counts as a good battery
    uptime_note_days: float = 7.0  # Windows running this long without a restart
    restore_point_old_days: float = 30.0  # newest restore point this old: make a new one
    # Programs that are on and start at sign-in, not counting Windows' own
    # (rules/startup.py): a note from this many.
    startup_items_note: int = 15
    # A screen counts as running slow when a higher rate is offered that is at
    # least this many times, and this many Hz, above the current one (so 59 vs
    # 60 never fires).
    refresh_gap_ratio: float = 1.2
    refresh_gap_min_hz: float = 20.0
