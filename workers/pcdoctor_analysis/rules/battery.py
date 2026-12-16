"""Rules about a laptop battery, from Windows' own battery report.

The collector (PCDoctorBattery.psm1, from collector 1.0.9) runs
``powercfg /batteryreport /xml`` on a PC with a battery and keeps a few
numbers in specs.json ``battery_report`` (docs/run-format.md): capacities,
cycle count, the capacity history and Windows' battery life estimates.
``power.battery_worn`` (in system.py) judges how much capacity is gone; the
rules here use the rest: how fast it went, the cycle count, a gauge that
needs calibrating, and a healthy battery that still runs down fast.

Runs from older collectors have only specs.json ``battery`` (three numbers
from WMI); every rule here then says "not checked", except the cycle count,
which WMI also gives.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from datetime import date
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

# The collector keeps capacities from 500 mWh to 500 Wh; the same bounds here,
# so a hand-made or damaged file cannot reach the arithmetic.
_MIN_MWH = 500.0
_MAX_MWH = 500_000.0
_MAX_RUNTIME_S = 31 * 24 * 3600.0
_MAX_HISTORY = 40


def _number(value: Any) -> float | None:
    """A finite number (or a number written as text), else None."""
    if isinstance(value, bool) or value is None:
        return None
    try:
        if isinstance(value, (int, float)):
            number = float(value)
        elif isinstance(value, str) and len(value) <= 40:
            number = float(value.strip())
        else:
            return None
    except (ValueError, OverflowError):
        return None
    return number if math.isfinite(number) else None


def _mwh(value: Any) -> float | None:
    number = _number(value)
    return number if number is not None and _MIN_MWH <= number <= _MAX_MWH else None


def _seconds(value: Any) -> float | None:
    number = _number(value)
    return number if number is not None and 0 < number <= _MAX_RUNTIME_S else None


def _cycles(value: Any) -> int | None:
    number = _number(value)
    if number is None or not 1 <= number <= 100_000:
        return None
    return int(number)


def _day(value: Any) -> date | None:
    if not isinstance(value, str) or len(value) < 10:
        return None
    try:
        return date.fromisoformat(value[:10])
    except ValueError:
        return None


@dataclass
class Period:
    start: date | None
    end: date | None
    design_mwh: float
    full_mwh: float

    @property
    def health_pct(self) -> float:
        return self.full_mwh / self.design_mwh * 100.0


@dataclass
class BatteryFacts:
    design_mwh: float
    full_mwh: float
    cycles: int | None
    from_report: bool
    # Oldest first: the report's very first period (when the collector kept
    # it), then up to its last 12.
    history: list[Period] = field(default_factory=list)
    runtime_now_s: float | None = None
    runtime_design_s: float | None = None
    model: str | None = None

    @property
    def health_pct(self) -> float:
        return self.full_mwh / self.design_mwh * 100.0


def _report(run: RunData) -> dict[str, Any] | None:
    report = run.specs.get("battery_report") if run.specs else None
    return report if isinstance(report, dict) else None


def _period(entry: Any) -> Period | None:
    if not isinstance(entry, dict):
        return None
    design = _mwh(entry.get("design_capacity_mwh"))
    full = _mwh(entry.get("full_charge_capacity_mwh"))
    if design is None or full is None:
        return None
    return Period(_day(entry.get("start")), _day(entry.get("end")), design, full)


def _runtimes(report: dict[str, Any]) -> tuple[float | None, float | None]:
    """Windows' estimate with the screen on, at today's full charge and at
    design capacity: the latest period with one, else the one since Windows
    was installed."""
    for key in ("life_estimate", "life_estimate_since_install"):
        estimate = report.get(key)
        if not isinstance(estimate, dict):
            continue
        now = _seconds(estimate.get("active_seconds_full_charge"))
        new = _seconds(estimate.get("active_seconds_design"))
        if now is not None:
            return now, new
    return None, None


def battery_facts(run: RunData) -> BatteryFacts | None:
    """The battery as both sources tell it: the battery report when the run
    has one with capacities, else the WMI numbers in specs.json ``battery``.
    None when neither has a usable design and full charge capacity."""
    report = _report(run)
    if report is not None:
        design = _mwh(report.get("design_capacity_mwh"))
        full = _mwh(report.get("full_charge_capacity_mwh"))
        if design is not None and full is not None:
            history: list[Period] = []
            first = _period(report.get("capacity_history_first"))
            if first is not None:
                history.append(first)
            entries = report.get("capacity_history")
            if isinstance(entries, list):
                for entry in entries[-_MAX_HISTORY:]:
                    period = _period(entry)
                    if period is not None:
                        history.append(period)
            now, new = _runtimes(report)
            model = None
            batteries = report.get("batteries")
            if isinstance(batteries, list) and batteries and isinstance(batteries[0], dict):
                name = batteries[0].get("model")
                model = name[:64] if isinstance(name, str) and name.strip() else None
            return BatteryFacts(
                design_mwh=design,
                full_mwh=full,
                cycles=_cycles(report.get("cycle_count")),
                from_report=True,
                history=history,
                runtime_now_s=now,
                runtime_design_s=new,
                model=model,
            )
    battery = run.specs.get("battery") if run.specs else None
    if not isinstance(battery, dict):
        return None
    design = _number(battery.get("design_capacity_mwh"))
    full = _number(battery.get("full_charge_capacity_mwh"))
    if design is None or full is None or design <= 0 or full < 0:
        return None
    return BatteryFacts(design, full, _cycles(battery.get("cycle_count")), from_report=False)


def duration_text(seconds: float) -> str:
    """3h 25 min -> "3 h 25 min"; under an hour "40 min"."""
    minutes = int(round(seconds / 60.0))
    hours, minutes = divmod(minutes, 60)
    if hours == 0:
        return f"{minutes} min"
    return f"{hours} h {minutes} min" if minutes else f"{hours} h"


CHARGE_LIMIT_CHECK = (
    "Check the charging settings in the laptop maker's app (for example Lenovo Vantage, "
    "Dell Power Manager, MyASUS or HP's battery settings) and in the BIOS: a charge limit "
    "(often 60 or 80%) makes every charge last shorter, and it is a setting, not a fault."
)
THROTTLE_CHECK = (
    "A worn battery cannot always give the power the laptop asks for, so some laptops slow "
    "the CPU down on battery: if it feels slow only when unplugged, that is the battery too."
)


@rule(
    "power.battery_wear_fast",
    "power",
    "Battery wear over time",
    "The battery report's history shows the battery losing capacity faster than usual.",
    "the capacity history from Windows' battery report (collector 1.0.9)",
)
def battery_wear_fast(run: RunData, t: Thresholds) -> list[Finding] | None:
    facts = battery_facts(run)
    if facts is None or len(facts.history) < 2:
        return None
    first = facts.history[0]
    # A new battery often reads above its design capacity for a while and
    # settles to it: falling from 108% to 100% is not wear. Health above 100%
    # counts as 100%.
    first_pct = min(first.health_pct, 100.0)
    # The last three periods' median, so one odd reading of the gauge does not
    # make or hide a trend.
    recent = sorted(min(p.health_pct, 100.0) for p in facts.history[-3:])
    last_pct = recent[len(recent) // 2]
    last = facts.history[-1]
    began = first.start or first.end
    ended = last.end or last.start
    if began is None or ended is None:
        return None
    days = (ended - began).days
    if days < t.battery_wear_fast_min_days:
        return None
    lost = first_pct - last_pct
    per_month = lost / days * 30.0
    if per_month < t.battery_wear_fast_pts_per_month:
        return []
    months = round(days / 30.0, 1)
    to_sixty = None
    if last_pct > 60.0 and per_month > 0:
        to_sixty = round((last_pct - 60.0) / per_month, 1)
    summary = (
        f"Windows' battery report shows the battery at {first_pct:.0f}% of its design "
        f"capacity in {began.isoformat()} and {last_pct:.0f}% by {ended.isoformat()}: about "
        f"{per_month:.1f} points lost per month over {months:g} months. A battery in normal "
        "use typically loses well under 2 points a month; faster wear usually comes from heat, "
        "being kept at 100% on the charger, or a weak cell."
    )
    if to_sixty is not None:
        summary += (
            f" At this rate it reaches 60% of its design capacity in about {to_sixty:g} "
            "months, which is when most people find it too short."
        )
    return [
        Finding(
            code="power.battery_wear_fast",
            category="power",
            severity=Severity.WARNING,
            title=f"Battery is wearing fast: about {per_month:.0f} points a month",
            summary=summary,
            next_checks=[
                "If the laptop lives on its charger, turn on the charge limit in the laptop "
                "maker's app or BIOS (often 60 or 80%): it slows the wear.",
                "Check how hot it runs: blocked vents or a dusty fan heat the battery too.",
                "If it is still under warranty, the history in the battery report is good "
                "evidence for a claim.",
            ],
            evidence={
                "first_period_start": began.isoformat(),
                "last_period_end": ended.isoformat(),
                "days": days,
                "first_health_pct": round(first_pct, 1),
                "recent_health_pct": round(last_pct, 1),
                "points_lost_per_month": round(per_month, 2),
                "months_to_60_pct": to_sixty,
            },
        )
    ]


@rule(
    "power.battery_cycles_high",
    "power",
    "Battery charge cycles",
    "The battery has been through more charge cycles than many laptop batteries are rated "
    "for, while it is not yet worn enough for the battery health check (a note).",
    "the battery's cycle count (not every battery reports one)",
)
def battery_cycles_high(run: RunData, t: Thresholds) -> list[Finding] | None:
    facts = battery_facts(run)
    if facts is None or facts.cycles is None:
        return None
    rated = t.battery_typical_rated_cycles
    if facts.cycles < rated:
        return []
    health = facts.health_pct
    if 100.0 - health >= t.battery_wear_note_pct:
        # power.battery_worn fires and names the cycle count itself.
        return []
    if health < t.battery_healthy_pct:
        tail = (
            f" It now holds {health:.0f}% of its design capacity, which fits a battery near "
            "the end of its rated life."
        )
    else:
        tail = (
            f" It still holds {health:.0f}% of its design capacity, so it is doing better than "
            "that rating suggests; expect it to wear faster from here."
        )
    return [
        Finding(
            code="power.battery_cycles_high",
            category="power",
            severity=Severity.INFO,
            title=f"Battery has done {facts.cycles} charge cycles",
            summary=(
                f"The battery reports {facts.cycles} charge cycles (one cycle is 100% of its "
                "capacity used, in one go or in parts). Many laptop batteries are rated for "
                f"somewhere around {rated} cycles, some for 300 and some for 1000 or more, "
                "before they drop to about 80% of their design capacity; the rating for this "
                "one is on the maker's spec sheet." + tail
            ),
            next_checks=[
                "Look up the battery's rated cycles from its model or part number before "
                "calling it worn out.",
            ],
            evidence={
                "cycle_count": facts.cycles,
                "typical_rated_cycles": rated,
                "health_pct": round(health, 1),
            },
        )
    ]


@rule(
    "power.battery_calibration",
    "power",
    "Battery gauge calibration",
    "The full charge capacity Windows reads jumps up and down between periods: the battery's "
    "gauge needs calibrating before its health can be trusted (a note).",
    "the capacity history from Windows' battery report (collector 1.0.9)",
)
def battery_calibration(run: RunData, t: Thresholds) -> list[Finding] | None:
    facts = battery_facts(run)
    if facts is None or len(facts.history) < 3:
        return None
    biggest = 0.0
    where: tuple[Period, Period] | None = None
    for before, after in zip(facts.history, facts.history[1:], strict=False):
        # A different design capacity is a different battery: not a jump.
        if abs(before.design_mwh - after.design_mwh) > 1.0:
            continue
        rise = after.health_pct - before.health_pct
        if rise > biggest:
            biggest, where = rise, (before, after)
    if where is None or biggest < t.battery_calibration_jump_pts:
        return []
    before, after = where
    when = after.start.isoformat() if after.start else "one period and the next"
    return [
        Finding(
            code="power.battery_calibration",
            category="power",
            severity=Severity.INFO,
            title="Battery gauge jumps around: calibrate it before judging the battery",
            summary=(
                f"The full charge capacity Windows reads rose from {before.health_pct:.0f}% to "
                f"{after.health_pct:.0f}% of the design capacity (at {when}). A battery does not "
                "get capacity back, so its gauge's estimate is drifting, unless the battery was "
                "replaced then. A drifting gauge can make the battery look worse (or better) "
                "than it is, and can shut the laptop off while it still shows charge left."
            ),
            next_checks=[
                "Calibrate it: charge to 100% and leave it on the charger for two more hours, "
                "then run it on battery until it shuts down, then charge to 100% without a "
                "break. Some makers have a calibration tool in their app or BIOS that does this.",
                "Then run PC Doctor again and compare the battery health before deciding on a "
                "replacement.",
            ],
            evidence={
                "jump_pts": round(biggest, 1),
                "from_health_pct": round(before.health_pct, 1),
                "to_health_pct": round(after.health_pct, 1),
                "period_start": after.start.isoformat() if after.start else None,
            },
        )
    ]


@rule(
    "power.battery_drain_high",
    "power",
    "Battery run time",
    "The battery is healthy but Windows estimates a short run time on a full charge: "
    "something on the laptop draws a lot of power.",
    "battery health and Windows' battery life estimate (collector 1.0.9)",
)
def battery_drain_high(run: RunData, t: Thresholds) -> list[Finding] | None:
    facts = battery_facts(run)
    if facts is None or facts.runtime_now_s is None:
        return None
    health = facts.health_pct
    if health < t.battery_healthy_pct:
        # A worn battery explains a short run time: power.battery_worn says so.
        return []
    if facts.runtime_now_s >= t.battery_short_runtime_s:
        return []
    now = duration_text(facts.runtime_now_s)
    return [
        Finding(
            code="power.battery_drain_high",
            category="power",
            severity=Severity.INFO,
            title=f"Healthy battery, but only about {now} on a full charge",
            summary=(
                f"The battery holds {health:.0f}% of its design capacity, so it is not worn, "
                f"yet Windows estimates only about {now} with the screen on, from how fast it "
                "drained recently. Something uses a lot of power: a bright screen, a program "
                "busy in the background, the graphics card instead of the processor's own "
                "graphics, or a power mode set to best performance. Windows' estimate follows "
                "how the laptop was used, so a day of gaming on battery gives a short one."
            ),
            next_checks=[
                "Open Task Manager, Processes, and sort by Power usage: a program that is "
                "Very high while idle is the drain.",
                "Try Settings > System > Power & battery: Battery saver on, and Power mode "
                "set to Best power efficiency, with the screen dimmer.",
                CHARGE_LIMIT_CHECK,
            ],
            evidence={
                "health_pct": round(health, 1),
                "runtime_full_charge_s": round(facts.runtime_now_s),
                "runtime_design_s": (
                    round(facts.runtime_design_s) if facts.runtime_design_s is not None else None
                ),
            },
        )
    ]
