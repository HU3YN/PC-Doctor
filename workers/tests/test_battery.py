"""The laptop battery rules (rules/battery.py and power.battery_worn) on the
battery_report the collector writes from Windows' battery report."""

from __future__ import annotations

import copy

from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import all_rules, battery, run_rules, system

from .conftest import make_run

T = Thresholds()


def one(findings):
    assert findings is not None and len(findings) == 1, findings
    return findings[0]


def _history(fulls, design=57000, start_day=1):
    """Weekly periods from 2026-06-<start_day>, as the collector keeps them."""
    from datetime import date, timedelta

    first = date(2026, 6, start_day)
    return [
        {
            "start": (first + timedelta(days=7 * i)).isoformat(),
            "end": (first + timedelta(days=7 * i + 7)).isoformat(),
            "design_capacity_mwh": design,
            "full_charge_capacity_mwh": full,
            "cycle_count": None,
        }
        for i, full in enumerate(fulls)
    ]


# What Battery.Tests.ps1's sample report becomes: 57 Wh design, 41 Wh now,
# falling from 57 Wh over six months, with one jump back up.
SAMPLE = {
    "source": "powercfg /batteryreport",
    "error": None,
    "report_time": "2026-12-15T09:30:00Z",
    "batteries": [
        {
            "model": "DELL 1VX1H93",
            "manufacturer": "SMP",
            "chemistry": "LiP",
            "design_capacity_mwh": 57000,
            "full_charge_capacity_mwh": 41000,
            "cycle_count": 412,
        }
    ],
    "design_capacity_mwh": 57000,
    "full_charge_capacity_mwh": 41000,
    "cycle_count": 412,
    "chemistry": "LiP",
    "capacity_history": _history(
        [55100, 54000, 52800, 51900, 55000, 50500, 49200, 47900, 46100, 44800, 42500, 41000],
        start_day=15,
    ),
    "capacity_history_first": _history([57000])[0],
    "capacity_history_periods": 14,
    "life_estimate": {
        "active_seconds_full_charge": 7800,
        "active_seconds_design": 10800,
        "standby_seconds_full_charge": 144000,
        "standby_seconds_design": 201600,
        "period_end": "2026-12-14",
    },
    "life_estimate_since_install": None,
    "recent_usage": {"entries": 5, "on_battery": 3, "on_ac": 2},
}


def run_with(report=None, wmi=None):
    specs = {}
    if report is not None:
        specs["battery_report"] = report
    if wmi is not None:
        specs["battery"] = wmi
    return make_run(specs=specs)


def changed(**fields):
    report = copy.deepcopy(SAMPLE)
    report.update(fields)
    return report


def test_four_new_fault_types_are_registered():
    codes = {r.code for r in all_rules()}
    assert {
        "power.battery_wear_fast",
        "power.battery_cycles_high",
        "power.battery_calibration",
        "power.battery_drain_high",
    } <= codes


def test_facts_prefer_the_report_and_fall_back_to_wmi():
    facts = battery.battery_facts(
        run_with(SAMPLE, {"design_capacity_mwh": 1, "full_charge_capacity_mwh": 1})
    )
    assert facts is not None and facts.from_report
    assert (facts.design_mwh, facts.full_mwh, facts.cycles) == (57000, 41000, 412)
    assert len(facts.history) == 13
    assert facts.runtime_now_s == 7800 and facts.runtime_design_s == 10800
    wmi = battery.battery_facts(
        run_with(wmi={"design_capacity_mwh": "80000", "full_charge_capacity_mwh": 60000})
    )
    assert wmi is not None and not wmi.from_report and wmi.history == []
    # A report with an error and no numbers: the WMI numbers are used.
    broken = {"error": "powercfg wrote no battery report", "design_capacity_mwh": None}
    assert (
        battery.battery_facts(
            run_with(broken, {"design_capacity_mwh": 50000, "full_charge_capacity_mwh": 49000})
        ).design_mwh
        == 50000
    )
    assert battery.battery_facts(run_with(broken)) is None
    assert battery.battery_facts(make_run()) is None


def test_worn_battery_says_run_time_now_and_new():
    found = one(system.battery_worn(run_with(changed(full_charge_capacity_mwh=30000)), T))
    assert found.severity is Severity.WARNING
    assert "about 2 h 10 min" in found.summary and "against 3 h when it" in found.summary
    assert "412 charge cycles." in found.summary
    assert "60-70%" in found.next_checks[0]
    assert any("charge limit" in check for check in found.next_checks)
    assert any("slow the CPU down on battery" in check for check in found.next_checks)
    assert found.evidence["battery_model"] == "DELL 1VX1H93"
    assert found.evidence["runtime_full_charge_s"] == 7800


def test_worn_battery_note_between_30_and_40_percent():
    assert system.battery_worn(run_with(SAMPLE), T) == []  # 41/57: 28% lost
    assert system.battery_worn(run_with(changed(full_charge_capacity_mwh=41100)), T) == []
    note = one(system.battery_worn(run_with(changed(full_charge_capacity_mwh=37000)), T))
    assert note.severity is Severity.INFO
    assert "Plan a replacement" in note.next_checks[0]
    many = one(
        system.battery_worn(run_with(changed(full_charge_capacity_mwh=30000, cycle_count=700)), T)
    )
    assert "rated for around 500" in many.summary


def test_wear_fast_from_the_history():
    found = one(battery.battery_wear_fast(run_with(SAMPLE), T))
    assert found.severity is Severity.WARNING
    # 100% on 2026-06-01 to the median of the last three (78.6, 74.6, 71.9).
    assert found.evidence["first_health_pct"] == 100.0
    assert found.evidence["recent_health_pct"] == 74.6
    assert found.evidence["days"] == 98
    assert 7.5 < found.evidence["points_lost_per_month"] < 8.0
    assert "60%" in found.summary
    assert "charge limit" in found.next_checks[0]


def test_wear_fast_is_quiet_on_slow_wear_and_short_history():
    slow = changed(capacity_history=_history([56000] * 11 + [55500], start_day=15))
    assert battery.battery_wear_fast(run_with(slow), T) == []
    short = changed(capacity_history=_history([57000, 50000]), capacity_history_first=None)
    assert battery.battery_wear_fast(run_with(short), T) is None  # 14 days
    assert (
        battery.battery_wear_fast(
            run_with(changed(capacity_history=[], capacity_history_first=None)), T
        )
        is None
    )
    assert (
        battery.battery_wear_fast(
            run_with(wmi={"design_capacity_mwh": 1000, "full_charge_capacity_mwh": 900}), T
        )
        is None
    )


def test_wear_fast_ignores_a_new_battery_settling_from_above_its_design():
    # A new battery read 108% of its design capacity and settled to 97% in
    # 12 weeks: that is not wear. Above 100% counts as 100%.
    settling = changed(
        capacity_history=_history(
            [61500, 60500, 59500, 58800, 58000, 57500, 57000, 56500, 56000, 55800, 55500, 55300]
        ),
        capacity_history_first=None,
        full_charge_capacity_mwh=55300,
    )
    assert battery.battery_wear_fast(run_with(settling), T) == []
    # Real wear from above 100% still counts, from 100%.
    worn = changed(
        capacity_history=_history([61500, 58000, 56000, 54000, 52000, 50000, 48000, 46000]),
        capacity_history_first=None,
    )
    found = one(battery.battery_wear_fast(run_with(worn), T))
    assert found.evidence["first_health_pct"] == 100.0
    assert "at 100% of its design capacity" in found.summary


def test_cycles_note_only_while_the_battery_is_not_flagged_worn():
    healthy = changed(full_charge_capacity_mwh=52000, cycle_count=650)
    found = one(battery.battery_cycles_high(run_with(healthy), T))
    assert found.severity is Severity.INFO
    assert "around 500 cycles" in found.summary and "some for 300" in found.summary
    assert battery.battery_cycles_high(run_with(changed(full_charge_capacity_mwh=52000)), T) == []
    assert (
        battery.battery_cycles_high(
            run_with(changed(full_charge_capacity_mwh=30000, cycle_count=900)), T
        )
        == []
    )
    assert battery.battery_cycles_high(run_with(changed(cycle_count=None)), T) is None
    wmi = {"design_capacity_mwh": 50000, "full_charge_capacity_mwh": 47000, "cycle_count": 800}
    assert one(battery.battery_cycles_high(run_with(wmi=wmi), T))


def test_calibration_hint_when_the_capacity_jumps_up():
    found = one(battery.battery_calibration(run_with(SAMPLE), T))  # 51900 -> 55000
    assert found.severity is Severity.INFO
    assert found.evidence["jump_pts"] == 5.4
    assert "2026-07-13" in found.summary
    smooth = changed(capacity_history=_history([55000, 54000, 53000, 52000], start_day=15))
    assert battery.battery_calibration(run_with(smooth), T) == []
    # A new battery with another design capacity is not a jump.
    swapped = changed(
        capacity_history=_history([40000, 39000], design=50000)
        + _history([60000, 59500], design=60000, start_day=15)
    )
    assert battery.battery_calibration(run_with(swapped), T) == []


def test_calibration_threshold():
    jump = changed(
        capacity_history=_history([50000, 49000, 52500, 52000], start_day=15),
        capacity_history_first=None,
    )
    found = one(battery.battery_calibration(run_with(jump), T))
    assert found.evidence["jump_pts"] == 6.1
    assert "Calibrate it" in found.next_checks[0]
    small = changed(
        capacity_history=_history([50000, 49000, 51500, 51000], start_day=15),
        capacity_history_first=None,
    )
    assert battery.battery_calibration(run_with(small), T) == []


def test_healthy_battery_with_short_run_time():
    healthy = changed(full_charge_capacity_mwh=52000)
    found = one(battery.battery_drain_high(run_with(healthy), T))
    assert "about 2 h 10 min" in found.title
    assert any("Power usage" in check for check in found.next_checks)
    assert any("charge limit" in check for check in found.next_checks)
    long = changed(
        full_charge_capacity_mwh=52000, life_estimate={"active_seconds_full_charge": 5 * 3600}
    )
    assert battery.battery_drain_high(run_with(long), T) == []
    # Worn: power.battery_worn explains it.
    assert battery.battery_drain_high(run_with(SAMPLE), T) == []
    assert battery.battery_drain_high(run_with(changed(life_estimate=None)), T) is None
    since = changed(
        full_charge_capacity_mwh=52000,
        life_estimate=None,
        life_estimate_since_install={
            "active_seconds_full_charge": 3000,
            "active_seconds_design": 3600,
        },
    )
    assert "50 min" in one(battery.battery_drain_high(run_with(since), T)).title


def test_hostile_report_values_never_break_a_rule():
    for junk in (
        None,
        [],
        "x",
        1e999,
        {"capacity_history": "nope"},
        {"design_capacity_mwh": float("nan")},
    ):
        run = run_with(
            junk
            if isinstance(junk, dict)
            else {
                "capacity_history": junk,
                "design_capacity_mwh": 57000,
                "full_charge_capacity_mwh": junk,
            }
        )
        findings, checks, errors = run_rules(run)
        assert errors == []
    weird = changed(
        capacity_history=[
            {
                "start": "2026-13-45",
                "design_capacity_mwh": 10**400,
                "full_charge_capacity_mwh": True,
            },
            7,
            None,
        ],
        capacity_history_first={"start": 5},
        cycle_count=float("inf"),
        life_estimate={"active_seconds_full_charge": -5},
        batteries=[{"model": 12}],
    )
    findings, checks, errors = run_rules(run_with(weird))
    assert errors == []


def test_duration_text():
    assert battery.duration_text(7800) == "2 h 10 min"
    assert battery.duration_text(10800) == "3 h"
    assert battery.duration_text(2400) == "40 min"
