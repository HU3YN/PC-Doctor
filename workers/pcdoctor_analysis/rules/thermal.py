"""Temperature and throttling rules."""

from __future__ import annotations

import math
import re
from collections import Counter
from statistics import median

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from ..sensors import SensorData
from . import rule

COOLING_CHECKS = [
    "Check that every fan spins and the cooler is firmly mounted (a loose or tilted cooler "
    "is the most common cause after a build or a move).",
    "Blow dust out of the heatsink, radiator and filters.",
    "Replace the thermal paste if the build is more than a few years old.",
    "Check case airflow: intake and exhaust fans pointing the right way, nothing blocking them.",
]


def _held_level(sensors: SensorData, column: str, seconds: float) -> float:
    """The highest reading the column stayed at or above for ``seconds`` in a
    row: the minimum over each run of consecutive samples spanning that long,
    then the maximum of those. Shorter runs than that give their minimum."""
    pairs = [
        (sensors.elapsed_s[i], v)
        for i, v in enumerate(sensors.series.get(column, []))
        if v is not None and i < len(sensors.elapsed_s)
    ]
    values = [v for _, v in pairs]
    if len(pairs) < 2:
        return min(values)
    steps = sorted(b[0] - a[0] for a, b in zip(pairs, pairs[1:], strict=False))
    step = steps[len(steps) // 2] or 1.0
    width = max(2, math.ceil(seconds / step))
    if len(values) < width:
        return min(values)
    return max(min(values[i : i + width]) for i in range(len(values) - width + 1))


@rule(
    "thermal.cpu_hot",
    "thermal",
    "CPU temperature",
    "The processor runs too hot under load.",
    "CPU temperature from sensors",
)
def cpu_hot(run: RunData, t: Thresholds) -> list[Finding] | None:
    sensors = run.sensors
    if sensors is None or not sensors.has("cpu_temp_c"):
        return None
    temps = sensors.values("cpu_temp_c")
    peak = max(temps)
    held = _held_level(sensors, "cpu_temp_c", t.cpu_temp_held_s)
    hot_share = sum(1 for v in temps if v >= t.cpu_temp_sustained_c) / len(temps)
    sustained = hot_share >= t.cpu_temp_sustained_share
    held_s = f"{t.cpu_temp_held_s:.0f}"
    evidence = {
        "cpu_temp_max_c": round(peak, 1),
        "cpu_temp_held_c": round(held, 1),
        "held_seconds": t.cpu_temp_held_s,
        "cpu_temp_avg_c": round(sum(temps) / len(temps), 1),
        "share_of_run_hot": round(hot_share, 3),
        "hot_line_c": t.cpu_temp_sustained_c,
    }
    if held < t.cpu_temp_warn_c and not sustained:
        if peak < t.cpu_temp_warn_c:
            return []
        # Only a short peak: worth a note, not a fault.
        summary = (
            f"The CPU touched {peak:.0f} °C for a moment, but never stayed at "
            f"{t.cpu_temp_warn_c:.0f} °C or more for {held_s} seconds in a row (the "
            f"most it held for that long was {held:.0f} °C). Short peaks like this "
            "happen when a game loads or compiles shaders, and are not a cooling "
            "fault on their own. If they come often, check the cooler is seated "
            "well and the fans ramp up."
        )
        next_checks = [
            "Nothing to do now. If the PC feels slow or loud, run a longer capture "
            "and see whether the temperature stays high."
        ]
        if cpu_throttling(run, t):
            # The throttling finding says to check the cooling: this note must
            # not say there is nothing to do.
            summary += (
                " The throttling check saw its speed drop at these peaks, so follow that "
                "finding."
            )
            next_checks = ["See the throttling finding: check the cooling first."]
        return [
            Finding(
                code="thermal.cpu_hot",
                category="thermal",
                severity=Severity.INFO,
                title=f"CPU briefly reached {peak:.0f} °C",
                summary=summary,
                next_checks=next_checks,
                evidence=evidence,
            )
        ]
    throttling = bool(cpu_throttling(run, t))
    # Critical only at the limit itself. Hot and slowing down below it is a
    # warning: many recent CPUs run in the 90s and pull their boost back there
    # by design, and the throttling finding reports the speed drop on its own.
    critical = held >= t.cpu_temp_crit_c
    summary = (
        f"The CPU stayed at {held:.0f} °C or more for {held_s} seconds (peak {peak:.0f} °C) "
        f"and spent {hot_share:.0%} of the run at {t.cpu_temp_sustained_c:.0f} °C or hotter. "
    )
    if critical:
        summary += (
            "That is at the processor's temperature limit: it slows itself down to stop "
            "getting hotter, so you lose performance."
        )
    else:
        summary += (
            "That is hotter than a healthy cooling setup should allow, and close to where the "
            "processor starts slowing itself down."
        )
    if throttling:
        summary += " The throttling check also saw its speed drop while it was this hot."
    summary += (
        " Some recent CPUs (many Ryzen 7000 and newer, and high-end Core i7/i9) are made to "
        "run in the 90s under a full all-core load, so judge this together with the "
        "throttling check."
    )
    title = (
        f"CPU running hot: {held:.0f} °C for {held_s}+ seconds"
        if held >= t.cpu_temp_warn_c
        else f"CPU running hot: {hot_share:.0%} of the run at "
        f"{t.cpu_temp_sustained_c:.0f} °C or more"
    )
    return [
        Finding(
            code="thermal.cpu_hot",
            category="thermal",
            severity=Severity.CRITICAL if critical else Severity.WARNING,
            title=title,
            summary=summary,
            next_checks=COOLING_CHECKS
            + [
                "If it is an AIO liquid cooler: listen for the pump and feel both tubes - one "
                "hot and one cold means no flow."
            ],
            evidence=evidence,
        )
    ]


def _clock_drop(
    sensors: SensorData,
    temp_column: str,
    clock_column: str,
    load_column: str,
    hot_c: float,
    cool_c: float,
    min_load: float,
    min_samples: int,
) -> tuple[float, float, int] | None:
    """Median clock while hot and while cooler, both under load.

    Returns (hot clock, cool clock, hot sample count), or None when the run
    does not contain enough of both to compare.
    """
    temps = sensors.series.get(temp_column, [])
    clocks = sensors.series.get(clock_column, [])
    loads = sensors.series.get(load_column, [])
    hot: list[float] = []
    cool: list[float] = []
    for i, temp in enumerate(temps):
        clock = clocks[i] if i < len(clocks) else None
        if temp is None or clock is None:
            continue
        if loads:
            load = loads[i] if i < len(loads) else None
            if load is None or load < min_load:
                continue  # an idle CPU clocks down on its own; that is not throttling
        if temp >= hot_c:
            hot.append(clock)
        elif temp < cool_c:
            cool.append(clock)
    if len(hot) < min_samples or len(cool) < min_samples:
        return None
    return median(hot), median(cool), len(hot)


def _flat(values: list[float], share: float) -> bool:
    """One value covers at least ``share`` of the readings."""
    if not values:
        return False
    return Counter(round(v) for v in values).most_common(1)[0][1] >= share * len(values)


@rule(
    "thermal.cpu_throttling",
    "thermal",
    "CPU thermal throttling",
    "The processor slows itself down when it gets hot.",
    "CPU temperature and CPU clock speed from sensors",
)
def cpu_throttling(run: RunData, t: Thresholds) -> list[Finding] | None:
    sensors = run.sensors
    if sensors is None or not sensors.has("cpu_temp_c", t.throttle_min_samples * 2):
        return None
    enough = t.throttle_min_samples * 2
    clock_column = None
    if sensors.has("cpu_clock_mhz", enough) and not _flat(
        sensors.values("cpu_clock_mhz"), t.cpu_clock_flat_share
    ):
        clock_column = "cpu_clock_mhz"
    elif sensors.has("cpu_perf_pct", enough):
        clock_column = "cpu_perf_pct"
    if clock_column is None:
        # No clock at all, or one that never moves (a P-state label): a flat
        # line would always "pass", so say the check could not be made.
        return None
    result = _clock_drop(
        sensors,
        "cpu_temp_c",
        clock_column,
        "cpu_load_pct",
        t.throttle_hot_c,
        t.throttle_cool_c,
        t.throttle_min_load_pct,
        t.throttle_min_samples,
    )
    if result is None:
        return []  # never hot, or never cool: nothing to compare
    hot_clock, cool_clock, hot_samples = result
    if cool_clock <= 0:
        return []
    drop = 1.0 - hot_clock / cool_clock
    if drop < t.throttle_clock_drop:
        return []
    unit = "MHz" if clock_column == "cpu_clock_mhz" else "% of rated speed"
    return [
        Finding(
            code="thermal.cpu_throttling",
            category="thermal",
            severity=Severity.WARNING,
            title=f"CPU is thermal throttling: {drop:.0%} slower when hot",
            summary=(
                f"Under load the CPU ran at about {cool_clock:.0f} {unit} while below "
                f"{t.throttle_cool_c:.0f} °C, but dropped to about {hot_clock:.0f} {unit} once it "
                f"reached {t.throttle_hot_c:.0f} °C. It is slowing itself down to stop the "
                "temperature rising, which costs performance and causes uneven frame times."
            ),
            next_checks=COOLING_CHECKS
            + [
                "On a laptop: clean the fans, check the vents are clear, and repaste if it is "
                "more than a couple of years old."
            ],
            evidence={
                "clock_when_cool": round(cool_clock, 1),
                "clock_when_hot": round(hot_clock, 1),
                "clock_unit": unit,
                "drop": round(drop, 3),
                "hot_samples": hot_samples,
            },
        )
    ]


@rule(
    "thermal.gpu_hot",
    "thermal",
    "GPU temperature",
    "The graphics card runs too hot under load.",
    "GPU temperature from sensors",
)
def gpu_hot(run: RunData, t: Thresholds) -> list[Finding] | None:
    sensors = run.sensors
    if sensors is None or not (sensors.has("gpu_temp_c") or sensors.has("gpu_hotspot_c")):
        return None
    core = max(sensors.values("gpu_temp_c"), default=None)
    hotspot = max(sensors.values("gpu_hotspot_c"), default=None)
    radeon = _radeon_card(run)
    spot_line = t.gpu_hotspot_amd_warn_c if radeon else t.gpu_hotspot_warn_c
    core_warn = core is not None and core >= t.gpu_temp_warn_c
    # AMD's own line is "up to 110 °C is normal", so only above it counts.
    spot_warn = hotspot is not None and (hotspot > spot_line if radeon else hotspot >= spot_line)
    gap = _hotspot_gap(sensors, t.cpu_temp_held_s)
    gap_warn = gap is not None and gap > t.gpu_hotspot_gap_warn_c
    if not (core_warn or spot_warn or gap_warn):
        return []
    core_critical = core is not None and core >= t.gpu_temp_crit_c
    if radeon:
        spot_critical = spot_warn and (
            (core is not None and core >= t.gpu_temp_warn_c) or bool(gpu_throttling(run, t))
        )
    else:
        spot_critical = hotspot is not None and hotspot >= t.gpu_hotspot_crit_c
    critical = core_critical or spot_critical
    readings = []
    if core is not None:
        readings.append(f"core peaked at {core:.0f} °C")
    if hotspot is not None:
        readings.append(f"hot spot peaked at {hotspot:.0f} °C")
    evidence: dict[str, object] = {}
    if core is not None:
        evidence["gpu_temp_max_c"] = round(core, 1)
    if hotspot is not None:
        evidence["gpu_hotspot_max_c"] = round(hotspot, 1)
    if gap is not None:
        evidence["hotspot_above_core_c"] = round(gap, 1)
    evidence["hotspot_line_c"] = spot_line
    fans = sensors.values("gpu_fan_rpm")
    if fans:
        evidence["gpu_fan_max_rpm"] = round(max(fans))
    # The title names the reading that tripped the check.
    if core_warn and (core_critical or not spot_warn):
        title = f"GPU running hot: core peak {core:.0f} °C"
    elif spot_warn:
        title = f"GPU running hot: hot spot peak {hotspot:.0f} °C"
    else:
        title = f"GPU hot spot runs {gap:.0f} °C above the core temperature"
    summary = f"The graphics card's {' and its '.join(readings)}. "
    if core_warn or spot_warn:
        summary += (
            "Most cards start cutting clock speed in the mid-80s on the core, and running "
            "this hot for long shortens the life of the fans and thermal pads. "
        )
    if radeon and hotspot is not None:
        summary += (
            "AMD has said hot spot readings up to about 110 °C are normal for its Radeon "
            "cards, so only readings above that count here. "
        )
    if gap_warn:
        summary += (
            f"The hot spot stayed about {gap:.0f} °C above the core temperature. A gap that "
            "large usually points at dried thermal paste or a cooler that is not pressing "
            "evenly on the chip."
        )
    else:
        summary += (
            "A hot spot far above the core temperature points at dried paste or a poorly "
            "seated cooler."
        )
    return [
        Finding(
            code="thermal.gpu_hot",
            category="thermal",
            severity=Severity.CRITICAL if critical else Severity.WARNING,
            title=title,
            summary=summary.strip(),
            next_checks=[
                "Check that all the card's fans spin up under load.",
                "Blow dust out of the card's heatsink and the case filters.",
                "Give the card air: clear the slots below it, add or fix case intake fans.",
                "On an older card, replace the thermal paste and pads (or ask the shop or the "
                "card maker if it is under warranty).",
                "Use a more aggressive fan curve (the vendor tool or the card's BIOS switch).",
            ],
            evidence=evidence,
        )
    ]


def _radeon_card(run: RunData) -> bool:
    """The graphics card the sensors read is an AMD Radeon. A Ryzen CPU's
    built-in "AMD Radeon(TM) Graphics" sits next to an NVIDIA card in many
    PCs (the owner's has an RTX 5080 too), and an Intel CPU's built-in
    graphics next to a Radeon card, so a named Radeon card (RX, Pro, VII)
    decides first, then any NVIDIA card, then whether every GPU is AMD."""
    gpus = run.specs.get("gpu", []) if run.specs else []
    names = [
        str(g.get("name") or "").lower()
        for g in gpus
        if isinstance(g, dict) and "basic display" not in str(g.get("name") or "").lower()
    ]
    if any(w in n for n in names for w in ("nvidia", "geforce")):
        return False
    if any(_RADEON_CARD.search(n) for n in names):
        return True
    return bool(names) and all("radeon" in n or n.startswith("amd") for n in names)


_RADEON_CARD = re.compile(r"radeon.*\b(rx|pro|vii)\b")


def _hotspot_gap(sensors: SensorData, seconds: float) -> float | None:
    """How far the hot spot stayed above the core temperature, sample by
    sample, judged on the level held for ``seconds``."""
    cores = sensors.series.get("gpu_temp_c", [])
    spots = sensors.series.get("gpu_hotspot_c", [])
    elapsed: list[float] = []
    gaps: list[float | None] = []
    for i, (c, h) in enumerate(zip(cores, spots, strict=False)):
        if c is None or h is None or i >= len(sensors.elapsed_s):
            continue
        elapsed.append(sensors.elapsed_s[i])
        gaps.append(h - c)
    if len(gaps) < 3:
        return None
    return _held_level(SensorData(elapsed_s=elapsed, series={"gap": gaps}), "gap", seconds)


@rule(
    "thermal.gpu_throttling",
    "thermal",
    "GPU thermal throttling",
    "The graphics card cuts its clock speed when it gets hot.",
    "GPU temperature, clock speed and load from sensors",
)
def gpu_throttling(run: RunData, t: Thresholds) -> list[Finding] | None:
    sensors = run.sensors
    needed = ("gpu_temp_c", "gpu_clock_mhz", "gpu_load_pct")
    if sensors is None or not all(sensors.has(c, t.throttle_min_samples * 2) for c in needed):
        return None
    result = _clock_drop(
        sensors,
        "gpu_temp_c",
        "gpu_clock_mhz",
        "gpu_load_pct",
        t.gpu_throttle_hot_c,
        t.gpu_throttle_cool_c,
        t.gpu_throttle_min_load_pct,
        t.throttle_min_samples,
    )
    if result is None:
        return []
    hot_clock, cool_clock, hot_samples = result
    if cool_clock <= 0:
        return []
    drop = 1.0 - hot_clock / cool_clock
    if drop < t.throttle_clock_drop:
        return []
    return [
        Finding(
            code="thermal.gpu_throttling",
            category="thermal",
            severity=Severity.WARNING,
            title=f"GPU is thermal throttling: clock {drop:.0%} lower when hot",
            summary=(
                f"At full load the graphics card ran at about {cool_clock:.0f} MHz while below "
                f"{t.gpu_throttle_cool_c:.0f} °C but only about {hot_clock:.0f} MHz at "
                f"{t.gpu_throttle_hot_c:.0f} °C and above. It is giving up performance to keep "
                "its temperature down."
            ),
            next_checks=[
                "Fix the GPU cooling first - see the GPU temperature finding.",
                "Check case airflow and the card's fan curve.",
            ],
            evidence={
                "clock_when_cool_mhz": round(cool_clock),
                "clock_when_hot_mhz": round(hot_clock),
                "drop": round(drop, 3),
                "hot_samples": hot_samples,
            },
        )
    ]


@rule(
    "thermal.shutdown",
    "thermal",
    "Thermal shutdowns",
    "Windows shut the PC down because a temperature sensor hit its critical limit.",
    "the Windows event log",
)
def thermal_shutdown(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = run.events_from("Microsoft-Windows-Kernel-Power", (86,))
    if not events:
        return []
    times = sorted(str(e.get("time", "")) for e in events)
    return [
        Finding(
            code="thermal.shutdown",
            category="thermal",
            severity=Severity.CRITICAL,
            title=f"Windows shut down for overheating {len(events)} time(s)",
            summary=(
                f"The event log records {len(events)} shutdown(s) caused by a critical thermal "
                "event (Kernel-Power event 86). The firmware reported a temperature past its "
                "safe limit and Windows powered off to protect the hardware."
            ),
            next_checks=COOLING_CHECKS + ["Do not keep stress-testing until the cooling is fixed."],
            evidence={"count": len(events), "last": times[-1]},
            error_codes=["Kernel-Power-86"],
        )
    ]
