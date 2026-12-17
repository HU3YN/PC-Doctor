"""docs/rules.md must describe the rules the engine runs, with the numbers in
Thresholds: every fault type has a row (and no row is left for one that is
gone), each row names the right kind, and the threshold table states the
values model.py uses."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from pcdoctor_analysis.model import CATEGORIES, Thresholds
from pcdoctor_analysis.rules import all_rules

DOC = Path(__file__).resolve().parents[2] / "docs" / "rules.md"
T = Thresholds()

pytestmark = pytest.mark.skipif(not DOC.is_file(), reason="docs/ is not in this checkout")


def _text() -> str:
    return DOC.read_text(encoding="utf-8")


def _fault_rows() -> dict[str, str]:
    """Code -> Kind column of the "What it detects" table."""
    return dict(re.findall(r"^\| `([a-z0-9_.]+)` \| ([^|]+?) \|", _text(), re.MULTILINE))


def _threshold_rows() -> dict[str, str]:
    """Name -> Value column of the "Thresholds" table."""
    section = _text().split("## Thresholds", 1)[1]
    return {
        name.strip(): value.strip()
        for name, value in re.findall(r"^\| ([^|`]+?) \| ([^|]+) \|", section, re.MULTILINE)
    }


def test_every_fault_type_has_one_row_with_its_kind():
    rows = _fault_rows()
    codes = {r.code: r for r in all_rules()}
    assert set(rows) == set(codes), (
        f"missing from docs: {sorted(set(codes) - set(rows))}, "
        f"no longer a rule: {sorted(set(rows) - set(codes))}"
    )
    for code, kind in rows.items():
        assert kind == CATEGORIES[codes[code].category], code


def test_the_readme_count_matches():
    readme = DOC.parents[1] / "README.md"
    if not readme.is_file():
        pytest.skip("README.md is not in this checkout")
    assert f"{len(all_rules())} fault types" in readme.read_text(encoding="utf-8")


def _n(value: float) -> str:
    return f"{value:g}"


# Each row of the threshold table and what its Value column must say, built
# from Thresholds so a changed number fails here until the doc follows.
EXPECTED = {
    "Frame spike": [
        f"more than {_n(T.spike_ratio)}x",
        f"previous {T.spike_window_frames} frames",
        f"at least {_n(T.spike_min_extra_ms)} ms longer",
    ],
    "Hitch": [f"{_n(T.hitch_ms)} ms or more"],
    "Stutter warning": [
        f"{_n(T.stutter_spikes_per_min_warn)}+ spikes a minute",
        f"under {T.stutter_low_ratio_warn:.0%} of the average",
    ],
    "Long gap": ["more than 1 second"],
    "Frames stopped early": [f"{_n(T.frames_stop_early_s)}+ seconds"],
    "Composed frames": [f"{T.composed_share:.0%}+"],
    "GPU-limited": [f"{_n(T.gpu_limited_load_pct)}%+"],
    "CPU-limited": [
        f"under {_n(T.cpu_limited_gpu_load_below_pct)}%",
        f"busiest core is {_n(T.cpu_limited_core_load_pct)}%+",
    ],
    "CPU hot": [
        f"held {_n(T.cpu_temp_warn_c)} °C+ for {_n(T.cpu_temp_held_s)} seconds",
        f"{_n(T.cpu_temp_sustained_c)} °C+ for a quarter of the run",
        f"held at {_n(T.cpu_temp_crit_c)} °C+",
    ],
    "CPU throttling": [
        f"{T.throttle_clock_drop:.0%}+ lower at {_n(T.throttle_hot_c)} °C+",
        f"below {_n(T.throttle_cool_c)} °C",
    ],
    "GPU hot": [
        f"core {_n(T.gpu_temp_warn_c)} °C+ (critical {_n(T.gpu_temp_crit_c)} °C+)",
        f"hot spot {_n(T.gpu_hotspot_warn_c)} °C+ (critical {_n(T.gpu_hotspot_crit_c)} °C+)",
        f"only above {_n(T.gpu_hotspot_amd_warn_c)} °C",
        f"more than {_n(T.gpu_hotspot_gap_warn_c)} °C above the core",
    ],
    "Drive hot": [
        f"SSD {_n(T.ssd_temp_warn_c)} °C+",
        f"hard drive {_n(T.hdd_temp_warn_c)} °C+",
    ],
    "SSD worn": [
        f"{_n(T.ssd_wear_warn_pct)}%+",
        f"critical {_n(T.ssd_wear_crit_pct)}%+",
    ],
    "Low space": [
        f"under {T.low_space_free_share:.0%} free",
        f"under {_n(T.low_space_system_free_gb)} GB on the Windows drive",
        f"{_n(T.low_space_data_floor_gb)} GB+ left",
    ],
    "RAM / VRAM full": [f"{_n(T.ram_used_warn_pct)}% / {_n(T.vram_used_warn_pct)}%+"],
    "Firmware speed limit": [
        f"{_n(T.firmware_limit_warn_s)}+ seconds",
        f"under {_n(T.firmware_limit_perf_pct)}% of its rated speed",
    ],
    "Unexpected shutdowns": [f"{T.unexpected_shutdowns_crit}+ in 30 days is critical"],
    "Slow refresh rate": [f"{_n(T.refresh_gap_ratio)}x+ and {_n(T.refresh_gap_min_hz)} Hz+"],
    "Long time since a restart": [f"{_n(T.uptime_note_days)}+ days"],
    "Many startup programs": [f"{T.startup_items_note}+ on at sign-in"],
    "Battery worn": [
        f"{_n(T.battery_wear_warn_pct)}%+ of design capacity lost is a warning",
        f"{_n(T.battery_wear_note_pct)}%+ a note",
    ],
    "Battery wearing fast": [
        f"{_n(T.battery_wear_fast_pts_per_month)}+ points of design capacity lost per 30 days",
        f"at least {_n(T.battery_wear_fast_min_days)} days",
    ],
    "Battery cycles": [
        f"{T.battery_typical_rated_cycles}+",
        f"under {_n(T.battery_wear_note_pct)}% worn",
    ],
    "Battery gauge jump": [f"up {_n(T.battery_calibration_jump_pts)}+ points"],
    "Short run time": [
        f"under {_n(T.battery_short_runtime_s / 3600)} hours",
        f"{_n(T.battery_healthy_pct)}%+ of design",
    ],
    "Old graphics driver": [f"{T.gpu_driver_old_months}+ months"],
}


def test_the_threshold_table_states_the_values_in_use():
    rows = _threshold_rows()
    for name, phrases in EXPECTED.items():
        assert name in rows, f"no row {name!r} in the threshold table"
        for phrase in phrases:
            assert phrase in rows[name], f"{name}: {phrase!r} not in {rows[name]!r}"
    # A frame longer than long_gap_ms is a long gap: the doc says 1 second.
    assert T.long_gap_ms == 1000.0
