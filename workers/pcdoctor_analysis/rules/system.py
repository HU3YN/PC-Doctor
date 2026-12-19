"""Rules about how the PC is set up: RAM layout and speed, drivers, power plan,
battery, and memory that fills up during the run."""

from __future__ import annotations

import math
import re
from datetime import UTC, datetime
from typing import Any

from ..loader import RunData, parse_time
from ..model import Finding, Severity, Thresholds
from ..presentmon import percentile
from . import battery as battery_rules
from . import rule
from .battery import battery_facts, duration_text

INBOX_DRIVER_DATE = (2006, 6, 21)
POWER_SAVER_GUID = "a1841308-3541-4fab-bc81-f71556f20b4a"
# Speeds a kit runs at when no XMP/EXPO profile is loaded (JEDEC defaults).
DEFAULT_SPEEDS = {"DDR4": 2666, "DDR5": 4800}


def _number(value: Any) -> float | None:
    """A finite number, or None. JSON from a stranger can hold 1e999 or a
    300-digit integer; neither may reach a rule or the stored result."""
    if isinstance(value, bool) or value is None:
        return None
    try:
        number = float(value) if isinstance(value, (int, float)) else float(str(value).strip())
    except (ValueError, OverflowError):
        return None
    return number if math.isfinite(number) else None


# What firmware writes when nobody filled a field in.
_PLACEHOLDERS = frozenset(
    {"", "none", "unknown", "n/a", "default string", "to be filled by o.e.m.", "not specified"}
)
_VM_MARKERS = ("virtual", "vmware", "qemu", "kvm", "xen", "parallels", "bochs")


def _real(value: Any) -> str:
    """The text, or "" when it is a firmware placeholder like "None"."""
    text = str(value or "").strip()
    return "" if text.lower() in _PLACEHOLDERS else text


def is_virtual_machine(run: RunData) -> bool:
    system = run.specs.get("system") if run.specs else None
    if not isinstance(system, dict):
        return False
    text = f"{system.get('manufacturer') or ''} {system.get('model') or ''}".lower()
    return any(marker in text for marker in _VM_MARKERS)


def _modules(run: RunData) -> list[dict[str, Any]]:
    # A virtual machine's "memory modules" are whatever the hypervisor made
    # up (Hyper-V shows 1 GB + 7 GB), so RAM layout rules do not apply.
    if is_virtual_machine(run):
        return []
    memory = run.specs.get("memory") if run.specs else None
    modules = memory.get("modules", []) if isinstance(memory, dict) else []
    return [m for m in modules if (_number(m.get("capacity_bytes")) or 0) > 0]


def _is_laptop(run: RunData) -> bool:
    system = run.specs.get("system") if run.specs else None
    return isinstance(system, dict) and str(system.get("type", "")).lower() == "laptop"


_ON_BOARD = ("on board", "onboard", "on-board", "soldered")


def soldered_memory(run: RunData) -> bool:
    """The RAM is soldered to the board (LPDDR, a slot named "on board"), or
    the laptop lists no plug-in stick (DIMM or SODIMM) at all. Such memory
    runs at the speed the laptop maker set: there is no XMP/EXPO profile to
    turn on and no stick to move or add."""
    modules = _modules(run)
    if not modules:
        return False
    for m in modules:
        if str(m.get("type") or "").upper().startswith("LPDDR"):
            return True
        where = f"{m.get('slot') or ''} {m.get('bank') or ''}".lower()
        if any(word in where for word in _ON_BOARD):
            return True
    if _is_laptop(run):
        forms = {str(m.get("form_factor") or "").upper() for m in modules}
        return not forms & {"DIMM", "SODIMM"}
    return False


def no_xmp_advice(run: RunData) -> bool:
    """True on a laptop or with soldered memory: laptop firmware almost never
    offers XMP/EXPO, so "turn XMP on" is advice the owner cannot follow."""
    return _is_laptop(run) or soldered_memory(run)


_CHANNEL_RE = re.compile(r"(?<![A-Z0-9])CHANNEL[\s_-]*([A-Z]|\d+)(?![A-Z0-9])")
_SOCKET_RE = re.compile(r"(?<![A-Z0-9])P(\d+)(?![A-Z0-9])")


def _channel_of(bank: Any) -> tuple[str, str] | None:
    """(socket, channel) named by a bank label such as "P0 CHANNEL A", or None
    when the label does not name a channel unambiguously. Labels that only say
    "BANK 0" are ignored: on many boards that is not a channel."""
    if not isinstance(bank, str):
        return None
    text = bank.upper()
    matches = _CHANNEL_RE.findall(text)
    if len(matches) != 1:
        return None
    sockets = _SOCKET_RE.findall(text)
    return (sockets[0] if len(sockets) == 1 else "", matches[0])


def _same_channel_finding(run: RunData, modules: list[dict[str, Any]]) -> list[Finding]:
    """Two or more sticks that all report the same memory channel."""
    channels = [_channel_of(m.get("bank")) for m in modules]
    if None in channels or len(set(channels)) != 1:
        return []
    # Letters and digits are not comparable ("A" vs "0"), but one label style
    # on every stick is what we require anyway, so a mix just never matches.
    label = str(modules[0].get("bank")).strip()
    laptop = _is_laptop(run)
    return [
        Finding(
            code="memory.single_channel",
            category="memory",
            severity=Severity.INFO if laptop else Severity.WARNING,
            title=f"All {len(modules)} RAM sticks look like they are on one channel",
            summary=(
                f"All {len(modules)} memory sticks report the same memory channel "
                f'("{label}"), so they look like they are all on one channel, which is '
                "usually a sign they are in the wrong slots. The RAM then runs with half "
                "the memory bandwidth, which can cost noticeable performance - mostly "
                "the 1% lows and stutter in games."
            ),
            next_checks=[
                "Check the motherboard manual for the recommended slots for 2 sticks - "
                "usually the second and fourth slot from the CPU, often labelled A2 and B2.",
                "Move the sticks to those slots and look at the channel labels again.",
            ],
            evidence={"modules": len(modules), "channel": label},
        )
    ]


@rule(
    "memory.single_channel",
    "memory",
    "RAM channel layout",
    "Only one memory module is fitted, or the sticks all sit on one channel, so the RAM runs "
    "in single-channel mode.",
    "memory modules from the collector",
)
def single_channel(run: RunData, t: Thresholds) -> list[Finding] | None:
    modules = _modules(run)
    if not modules:
        return None
    if len(modules) > 1:
        return _same_channel_finding(run, modules)
    memory = run.specs.get("memory", {})
    slots = _number(memory.get("slots_total"))
    if slots is not None and slots < 2:
        return []  # nothing the owner can do about a one-slot machine
    size_gb = (_number(modules[0].get("capacity_bytes")) or 0) / 1024**3
    laptop = _is_laptop(run)
    return [
        Finding(
            code="memory.single_channel",
            category="memory",
            severity=Severity.INFO if laptop else Severity.WARNING,
            title=f"Single-channel RAM: one {size_gb:.0f} GB stick",
            summary=(
                f"Only one memory module is fitted ({size_gb:.0f} GB), so the RAM runs in "
                "single-channel mode with half the memory bandwidth. In games this mainly "
                "hurts the lows: the average FPS drops a little, the 1% lows and stutter get "
                "noticeably worse - most of all with integrated graphics."
                + (
                    " Some laptops also have memory soldered to the board that Windows does "
                    "not list as a module."
                    if laptop
                    else ""
                )
            ),
            next_checks=[
                "Add a matching second stick (same capacity and speed).",
                "Fit the pair in the slots the motherboard manual names for two sticks - "
                "usually the 2nd and 4th from the CPU.",
            ],
            evidence={"modules": 1, "slots_total": slots, "capacity_gb": round(size_gb, 1)},
        )
    ]


def _xmp_off_advised(run: RunData, t: Thresholds) -> bool:
    """Another rule in this run found memory errors or crashes and says to
    turn XMP/EXPO off: then telling the reader to turn it on contradicts it."""
    from . import events, memtest, stress  # late: they register their own rules

    for check in (
        events.whea_fatal,
        events.whea_corrected,
        events.bluescreen,
        events.memory_diagnostic_failed,
        memtest.memory_test_errors,
        stress.stress_errors,
    ):
        for finding in check(run, t) or []:
            if finding.severity is Severity.INFO:
                continue
            for step in finding.next_checks:
                low = step.lower()
                if "xmp" in low and ("off" in low or "no xmp" in low):
                    return True
    return False


@rule(
    "memory.slow_speed",
    "memory",
    "RAM speed (XMP / EXPO)",
    "The RAM runs slower than it is rated for - the XMP/EXPO profile is probably off.",
    "memory module speeds from the collector",
)
def slow_speed(run: RunData, t: Thresholds) -> list[Finding] | None:
    modules = [m for m in _modules(run) if (_number(m.get("configured_speed_mhz")) or 0) > 0]
    if not modules:
        return None
    configured = min(_number(m.get("configured_speed_mhz")) or 0 for m in modules)
    rated = max((_number(m.get("speed_mhz")) or 0) for m in modules)
    kind = str(modules[0].get("type") or "").upper()

    below_rated = rated > 0 and configured < rated * 0.9
    at_default = (
        kind in DEFAULT_SPEEDS and configured <= DEFAULT_SPEEDS[kind] and not _is_laptop(run)
    )
    if not (below_rated or at_default):
        return []
    if soldered_memory(run):
        # Soldered (LPDDR) laptop memory runs at the speed the laptop maker
        # set, often below the chips' rating (real HP Spectre, 2026-12-18:
        # LPDDR4 rated 4267, run at 3733, the platform's maximum). There is
        # no XMP and nothing to change.
        return []
    if _is_laptop(run):
        return [
            Finding(
                code="memory.slow_speed",
                category="memory",
                severity=Severity.INFO,
                title=f"RAM runs at {configured:.0f} MHz but is rated for {rated:.0f} MHz",
                summary=(
                    f"The memory is rated for {rated:.0f} MHz but is running at "
                    f"{configured:.0f} MHz. In a laptop that is usually the fastest speed the "
                    "processor or the laptop's firmware supports, not a fault: most laptops "
                    "have no XMP setting, and a faster stick simply runs at the supported "
                    "speed."
                ),
                next_checks=[
                    "Check the laptop maker's specifications for the supported memory speed. "
                    "If it matches, nothing is wrong.",
                ],
                evidence={
                    "configured_speed_mhz": configured,
                    "rated_speed_mhz": rated or None,
                    "type": kind or None,
                },
            )
        ]
    if below_rated:
        title = f"RAM runs at {configured:.0f} MHz but is rated for {rated:.0f} MHz"
        summary = (
            f"The memory is rated for {rated:.0f} MHz but is running at {configured:.0f} MHz. "
            "That almost always means the XMP (Intel) or EXPO/DOCP (AMD) profile is switched "
            "off in the BIOS, which is the default after a new build or a BIOS reset. That is "
            "the safe setting, but it leaves free performance unused, mostly in CPU-limited "
            "games."
        )
    else:
        title = f"RAM runs at the default {configured:.0f} MHz"
        summary = (
            f"The {kind} memory is running at {configured:.0f} MHz, the speed a kit falls back "
            "to when no XMP/EXPO profile is loaded. If the kit is a faster one (check the "
            "sticker on the stick), the profile is switched off in the BIOS. If the sticker "
            "also says this speed, nothing is wrong."
        )
    next_checks = [
        "Enter the BIOS and turn on XMP / EXPO / DOCP (profile 1).",
        "Check the result in Task Manager > Performance > Memory > Speed.",
        "If the PC becomes unstable afterwards, update the BIOS, or the kit is not "
        "stable at its rated speed on this board.",
    ]
    if _xmp_off_advised(run, t):
        summary += (
            " This run also found memory errors or crashes, so leave the profile off until "
            "those are fixed."
        )
        next_checks = [
            "Leave XMP / EXPO off for now: fix the memory errors or crashes this run found "
            "first (see those findings).",
            "Once the PC is stable, turn the profile on and test again.",
        ]
    return [
        Finding(
            code="memory.slow_speed",
            category="memory",
            severity=Severity.INFO,
            title=title,
            summary=summary,
            next_checks=next_checks,
            evidence={
                "configured_speed_mhz": configured,
                "rated_speed_mhz": rated or None,
                "type": kind or None,
            },
        )
    ]


@rule(
    "memory.mixed_modules",
    "memory",
    "Matching RAM modules",
    "The memory modules are different sizes or different models.",
    "memory modules from the collector",
)
def mixed_modules(run: RunData, t: Thresholds) -> list[Finding] | None:
    modules = _modules(run)
    if not modules:
        return None
    if len(modules) < 2:
        return []
    sizes = {int(_number(m.get("capacity_bytes")) or 0) for m in modules}
    parts = {_real(m.get("part_number")) for m in modules}
    parts.discard("")
    if len(sizes) <= 1 and len(parts) <= 1:
        return []
    described = ", ".join(
        f"{(_number(m.get('capacity_bytes')) or 0) / 1024**3:.0f} GB "
        f"{_real(m.get('part_number')) or 'unknown part'}"
        for m in modules
    )
    return [
        Finding(
            code="memory.mixed_modules",
            category="memory",
            severity=Severity.INFO,
            title="Mixed RAM modules",
            summary=(
                f"The memory modules do not match: {described}. Mixed kits often work, but they "
                "are a common cause of crashes that only appear with XMP/EXPO on, and unequal "
                "sizes leave part of the memory in single-channel mode."
            ),
            next_checks=[
                "If the PC is unstable, test with one matched pair only.",
                "For an upgrade, replace all sticks with one matched kit rather than adding to "
                "an old one.",
            ],
            evidence={"modules": len(modules), "part_numbers": sorted(parts)},
        )
    ]


def _p95(values: list[float]) -> float:
    return percentile(sorted(values), 95)


@rule(
    "memory.ram_exhausted",
    "memory",
    "RAM usage during the run",
    "The PC ran out of free memory during the run.",
    "RAM usage from sensors",
)
def ram_exhausted(run: RunData, t: Thresholds) -> list[Finding] | None:
    if run.sensors is None or not run.sensors.has("ram_used_pct", 10):
        return None
    used = _p95(run.sensors.values("ram_used_pct"))
    if used < t.ram_used_warn_pct:
        return []
    total = _number((run.specs.get("memory") or {}).get("total_bytes")) if run.specs else None
    total_text = f" of {total / 1024**3:.0f} GB" if total else ""
    return [
        Finding(
            code="memory.ram_exhausted",
            category="memory",
            severity=Severity.WARNING,
            title=f"RAM was full during the run ({used:.0f}% used)",
            summary=(
                f"Memory use reached {used:.0f}%{total_text}. With no free RAM, Windows moves "
                "data to the page file on the drive, which is thousands of times slower - the "
                "classic cause of long hitches and stutter that gets worse the longer you play."
            ),
            next_checks=[
                "Close browsers and background apps before gaming and retest.",
                "Check Task Manager > Processes sorted by Memory for anything unusual "
                "(a leak grows over time).",
                "Add RAM: 16 GB is the practical minimum for current games, 32 GB is comfortable.",
            ],
            evidence={"ram_used_p95_pct": round(used, 1), "total_bytes": total},
        )
    ]


@rule(
    "gpu.vram_exhausted",
    "gpu",
    "Video memory usage during the run",
    "The graphics card ran out of video memory during the run.",
    "VRAM usage from sensors",
)
def vram_exhausted(run: RunData, t: Thresholds) -> list[Finding] | None:
    if run.sensors is None or not run.sensors.has("gpu_vram_used_pct", 10):
        return None
    used = _p95(run.sensors.values("gpu_vram_used_pct"))
    if used < t.vram_used_warn_pct:
        return []
    return [
        Finding(
            code="gpu.vram_exhausted",
            category="gpu",
            severity=Severity.WARNING,
            title=f"Video memory was full during the run ({used:.0f}% used)",
            summary=(
                f"The graphics card's memory was {used:.0f}% full. When VRAM runs out the game "
                "has to swap textures in and out through system RAM, which causes sudden "
                "stutter, texture pop-in and large FPS drops - even when the GPU itself is fast "
                "enough."
            ),
            next_checks=[
                "Lower texture quality first - it is the biggest VRAM user and costs little FPS.",
                "Lower resolution or turn off ray tracing and frame generation.",
                "Close other GPU users (browser, second monitor video, overlays).",
            ],
            evidence={"vram_used_p95_pct": round(used, 1)},
        )
    ]


def _gpus(run: RunData) -> list[dict[str, Any]]:
    gpus = run.specs.get("gpu", []) if run.specs else []
    return [g for g in gpus if isinstance(g, dict) and str(g.get("name") or "").strip()]


@rule(
    "driver.gpu_missing",
    "driver",
    "Graphics driver installed",
    "No real graphics driver is installed (Microsoft Basic Display Adapter).",
    "graphics adapters from the collector",
)
def gpu_driver_missing(run: RunData, t: Thresholds) -> list[Finding] | None:
    gpus = _gpus(run)
    if not gpus:
        return None
    basic = [g for g in gpus if "basic display" in str(g.get("name", "")).lower()]
    if not basic:
        return []
    return [
        Finding(
            code="driver.gpu_missing",
            category="driver",
            severity=Severity.WARNING,
            title="No graphics driver installed (Microsoft Basic Display Adapter)",
            summary=(
                "Windows is using its built-in fallback display driver. There is no 3D "
                "acceleration, the resolution and refresh rate are limited, and games will not "
                "run properly. This is normal straight after installing Windows, and it is "
                "also what a failing graphics card can fall back to."
            ),
            next_checks=[
                "Install the current driver from NVIDIA, AMD or Intel.",
                "If the driver will not install or the device shows an error in Device Manager "
                "(Code 43), reseat the card and test it in another PC.",
            ],
            evidence={"adapters": [str(g.get("name")) for g in gpus]},
        )
    ]


@rule(
    "driver.gpu_old",
    "driver",
    "Graphics driver age",
    "The graphics driver is old.",
    "graphics driver dates from the collector",
)
def gpu_driver_old(run: RunData, t: Thresholds) -> list[Finding] | None:
    dated = []
    for gpu in _gpus(run):
        # Every driver that ships inside Windows is dated 2006-06-21, whatever
        # its real age (Microsoft does this so a vendor driver always wins).
        # That date says nothing, so those drivers are not judged.
        if str(gpu.get("name", "")).lower().startswith("microsoft"):
            continue
        when = parse_time(gpu.get("driver_date"))
        if when and (when.year, when.month, when.day) != INBOX_DRIVER_DATE:
            dated.append((gpu, when))
    if not dated:
        return None
    now = run.captured_at or datetime.now(UTC)
    findings: list[Finding] = []
    for gpu, when in dated:
        months = (now.year - when.year) * 12 + (now.month - when.month)
        if months < t.gpu_driver_old_months:
            continue
        findings.append(
            Finding(
                code="driver.gpu_old",
                category="driver",
                severity=Severity.INFO,
                title=f"Graphics driver is {months} months old: {gpu.get('name')}",
                summary=(
                    f"The driver for {gpu.get('name')} is dated {when.date().isoformat()} "
                    f"(version {gpu.get('driver_version') or 'unknown'}). Newer games may run "
                    "slower or crash on a driver this old. It is not a fault by itself - and on "
                    "a stable machine that only runs older software, leaving it is reasonable."
                ),
                next_checks=[
                    "Install the current driver from the GPU maker.",
                    "If problems started after an update instead, roll back one version.",
                ],
                evidence={
                    "gpu": gpu.get("name"),
                    "driver_version": gpu.get("driver_version"),
                    "driver_date": when.date().isoformat(),
                    "age_months": months,
                },
            )
        )
    return findings


@rule(
    "os.power_saver_plan",
    "os",
    "Windows power plan",
    "Windows is set to the Power saver plan, which caps CPU speed.",
    "the active power plan from the collector",
)
def power_saver_plan(run: RunData, t: Thresholds) -> list[Finding] | None:
    guid = str(run.specs.get("power_plan_guid") or "").strip().lower() if run.specs else ""
    name = str(run.specs.get("power_plan") or "").strip() if run.specs else ""
    if not guid and not name:
        return None
    if guid != POWER_SAVER_GUID and "power saver" not in name.lower():
        return []
    return [
        Finding(
            code="os.power_saver_plan",
            category="os",
            severity=Severity.WARNING,
            title="Windows is on the Power saver plan",
            summary=(
                "The active power plan is Power saver. It holds the processor at low clock "
                "speeds to save energy, so the PC feels slow and games lose a lot of FPS even "
                "though nothing is broken."
            ),
            next_checks=[
                "Switch to Balanced (or High performance): Control Panel > Power Options.",
                "On a laptop, plug in the charger and set Settings > System > Power > Power "
                "mode to Best performance.",
            ],
            evidence={"power_plan": name or None, "power_plan_guid": guid or None},
        )
    ]


def _hz_text(value: float) -> str:
    """Windows' name for a refresh rate, as people say it: 59 -> "60 Hz".

    Windows reports a 60 / 120 / 240 Hz mode as 59 / 119 / 239 (the real rate
    is 59.94 and so on), and a 144 Hz mode as 143.
    """
    hz = int(round(value))
    if hz % 10 == 9 or hz in (143, 164):
        hz += 1
    return f"{hz} Hz"


def _gap_is_large(current: float, higher: float, t: Thresholds) -> bool:
    return higher >= current * t.refresh_gap_ratio and higher - current >= t.refresh_gap_min_hz


@rule(
    "display.refresh_below_max",
    "peripheral",
    "Screen refresh rate",
    "A screen runs at a much lower refresh rate than it can do.",
    "the screens and their refresh rates from the collector",
)
def refresh_below_max(run: RunData, t: Thresholds) -> list[Finding] | None:
    if is_virtual_machine(run):
        return None
    displays = run.specs.get("displays") if run.specs else None
    if not isinstance(displays, list):
        return None
    judged = 0
    findings: list[Finding] = []
    for index, display in enumerate(displays, start=1):
        if not isinstance(display, dict):
            continue
        current = _number(display.get("refresh_hz"))
        offered = _number(display.get("max_refresh_hz_at_resolution"))
        monitor_max = _number(display.get("monitor_max_refresh_hz"))
        if not current or current <= 0 or not offered or offered <= 0:
            continue
        # Windows only offers modes the screen accepts, so a screen list below
        # what Windows offers is an incomplete list (WMI often misses the high
        # refresh modes in EDID extension blocks). Older runs recorded it.
        offered_any = _number(display.get("max_refresh_hz"))
        if monitor_max and monitor_max < max(offered, offered_any or 0):
            monitor_max = None
        judged += 1
        monitor = str(display.get("monitor") or "").strip()
        adapter = str(display.get("adapter") or "").strip()
        resolution = str(display.get("resolution") or "").strip()
        name = monitor or (f"the screen on {adapter}" if adapter else f"screen {index}")
        at_res = f" at {resolution}" if resolution else ""
        evidence = {
            "monitor": monitor or None,
            "adapter": adapter or None,
            "resolution": resolution or None,
            "refresh_hz": int(current),
            "max_refresh_hz_at_resolution": int(offered),
            "monitor_max_refresh_hz": int(monitor_max) if monitor_max else None,
        }
        if _gap_is_large(current, offered, t):
            findings.append(
                Finding(
                    code="display.refresh_below_max",
                    category="peripheral",
                    severity=Severity.WARNING,
                    title=f"{name} runs at {_hz_text(current)}, but can do {_hz_text(offered)}",
                    summary=(
                        f"{name} is running at {_hz_text(current)}, but Windows offers up to "
                        f"{_hz_text(offered)}{at_res}. Motion looks less smooth than it could, "
                        "and games cannot go above the refresh rate. This is usually just a "
                        "setting: Windows picks about 60 Hz at first and does not raise it by "
                        "itself."
                    ),
                    next_checks=[
                        "Settings > System > Display > Advanced display > Choose a refresh "
                        f"rate, and pick {_hz_text(offered)}.",
                        "Also check the graphics card's control panel (NVIDIA Control Panel or "
                        "AMD Software) and set the refresh rate there.",
                        "If the higher rates are missing from the list, see the cable and "
                        "port checks: use DisplayPort and plug into the graphics card.",
                    ],
                    evidence=evidence,
                )
            )
        elif monitor_max and _gap_is_large(current, monitor_max, t):
            findings.append(
                Finding(
                    code="display.refresh_below_max",
                    category="peripheral",
                    severity=Severity.WARNING,
                    title=(
                        f"{name} can do {_hz_text(monitor_max)}, but Windows only offers "
                        f"{_hz_text(offered)}"
                    ),
                    summary=(
                        f"{name} says it supports up to {_hz_text(monitor_max)}, but Windows "
                        f"only offers {_hz_text(offered)}{at_res}. The connection is likely the "
                        "limit - an HDMI cable or port that is too old or too slow, a worn "
                        "cable, or a cable plugged into the motherboard instead of the "
                        "graphics card."
                    ),
                    next_checks=[
                        "Check that the screen is plugged into the graphics card, not the "
                        "motherboard's video port.",
                        "Use a DisplayPort cable, or a certified HDMI 2.1 cable if it has to "
                        "be HDMI, and try another port on the card.",
                        "Check the screen's own menu: some screens have a setting that must be "
                        "switched on for high refresh rates (often called overdrive, high "
                        "refresh or DisplayPort 1.4).",
                        "Then look at Settings > System > Display > Advanced display > Choose "
                        "a refresh rate again.",
                    ],
                    evidence=evidence,
                )
            )
    if not judged:
        return None
    return findings


@rule(
    "power.battery_worn",
    "power",
    "Laptop battery health",
    "The laptop battery has lost a large part of its capacity: a warning from 40% lost, a "
    "note from 30%. With Windows' battery report it also gives the run time now against new.",
    "battery capacities from the collector",
)
def battery_worn(run: RunData, t: Thresholds) -> list[Finding] | None:
    facts = battery_facts(run)
    if facts is None:
        return None
    design, full = facts.design_mwh, facts.full_mwh
    lost = max(0.0, 1.0 - full / design) * 100.0
    if lost < t.battery_wear_note_pct:
        return []
    warning = lost >= t.battery_wear_warn_pct
    summary = (
        f"The battery now holds {full / 1000:.1f} Wh against {design / 1000:.1f} Wh when "
        f"new - {lost:.0f}% of its capacity is gone."
    )
    if facts.runtime_now_s is not None and facts.runtime_design_s is not None:
        summary += (
            f" Windows estimates about {duration_text(facts.runtime_now_s)} with the screen on "
            f"from a full charge now, against {duration_text(facts.runtime_design_s)} when it "
            "was new."
        )
    elif facts.runtime_now_s is not None:
        summary += (
            f" Windows estimates about {duration_text(facts.runtime_now_s)} with the screen on "
            "from a full charge."
        )
    if facts.cycles is not None:
        summary += f" It has done {facts.cycles} charge cycles"
        rated = t.battery_typical_rated_cycles
        if facts.cycles >= rated:
            summary += f"; many laptop batteries are rated for around {rated}."
        else:
            summary += "."
    if warning:
        summary += (
            " Expect short run time, sudden shut-offs under load, and on some laptops "
            "reduced CPU speed on battery."
        )
        next_checks = [
            "Replace the battery: batteries are usually replaced once they hold under about "
            "60-70% of their design capacity.",
            "Check for swelling: a lifted trackpad or a case that no longer closes flat "
            "means stop using it and replace it now.",
            battery_rules.THROTTLE_CHECK,
            battery_rules.CHARGE_LIMIT_CHECK,
        ]
    else:
        summary += (
            " Still usable, but it is getting close to the point where most people replace it."
        )
        next_checks = [
            "Plan a replacement: batteries are usually replaced once they hold under about "
            "60-70% of their design capacity.",
            battery_rules.CHARGE_LIMIT_CHECK,
            battery_rules.THROTTLE_CHECK,
        ]
    return [
        Finding(
            code="power.battery_worn",
            category="power",
            severity=Severity.WARNING if warning else Severity.INFO,
            title=f"Battery has lost {lost:.0f}% of its capacity",
            summary=summary,
            next_checks=next_checks,
            evidence={
                "design_capacity_mwh": design,
                "full_charge_capacity_mwh": full,
                "capacity_lost_pct": round(lost, 1),
                "cycle_count": facts.cycles,
                "runtime_full_charge_s": (
                    round(facts.runtime_now_s) if facts.runtime_now_s is not None else None
                ),
                "runtime_design_s": (
                    round(facts.runtime_design_s) if facts.runtime_design_s is not None else None
                ),
                "battery_model": facts.model,
                "from_battery_report": facts.from_report,
            },
        )
    ]


# Intel 13th/14th Gen Core desktop processors can become unstable over time
# (a voltage problem Intel confirmed in 2024). The fix is microcode 0x12B or
# newer, which reaches a PC only through a BIOS update; boards got it from
# late September 2024. Source: Intel, "Intel Core 13th and 14th Gen Desktop
# Instability Root Cause" (community.intel.com, 2024-09-25).
# Mobile parts (H, HX, U, P) and 35 W T parts are not affected; i3s are a
# different chip. The collector cannot read the microcode revision, so a BIOS
# dated after the fix is given the benefit of the doubt.
_RAPTOR_DESKTOP = re.compile(r"\bi([579])-1([34])(\d{3})([A-Z]*)\b", re.IGNORECASE)
_RAPTOR_FIX_DATE = datetime(2024, 10, 1, tzinfo=UTC)


def _raptor_desktop_cpu(run: RunData) -> str | None:
    cpus = run.specs.get("cpu") if run.specs else None
    for cpu in cpus if isinstance(cpus, list) else []:
        name = str(cpu.get("name") if isinstance(cpu, dict) else "")
        match = _RAPTOR_DESKTOP.search(name)
        if not match:
            continue
        suffix = match.group(4).upper()
        if any(letter in suffix for letter in "HUPT"):
            continue
        return name.strip()
    return None


@rule(
    "cpu.raptor_lake_bios",
    "motherboard",
    "Intel 13th/14th Gen BIOS fix",
    "An Intel 13th or 14th Gen desktop CPU runs on a BIOS older than Intel's stability fix.",
    "CPU name and BIOS date from the collector",
)
def raptor_lake_bios(run: RunData, t: Thresholds) -> list[Finding] | None:
    cpus = run.specs.get("cpu") if run.specs else None
    if not cpus or _is_laptop(run):
        return None  # no CPU data: not checked, never "passed"
    cpu = _raptor_desktop_cpu(run)
    if cpu is None:
        return []
    bios = run.specs.get("bios") if isinstance(run.specs.get("bios"), dict) else {}
    when = parse_time(bios.get("release_date"))
    if when is None:
        return None
    if when >= _RAPTOR_FIX_DATE:
        return []
    return [
        Finding(
            code="cpu.raptor_lake_bios",
            category="motherboard",
            severity=Severity.WARNING,
            title=f"BIOS is older than Intel's fix for this CPU ({when.date().isoformat()})",
            summary=(
                f"This PC has an Intel 13th or 14th Gen desktop processor ({cpu}). These chips "
                "can become unstable over time because they ask for too much voltage; Intel "
                "fixed it with a microcode update (0x12B or newer) that reaches the PC only "
                f"through a BIOS update. This BIOS is from {when.date().isoformat()}, before "
                "that fix. Crashes, blue screens or games quitting on this PC can come from it, "
                "and the update also helps prevent lasting damage."
            ),
            next_checks=[
                "Update the BIOS to the newest version on the motherboard maker's support "
                "page for this exact board (it includes Intel's fix).",
                "After updating, leave the BIOS on its default settings for a while before any "
                "tuning, and check whether the crashes stop.",
                "If it still crashes on the new BIOS, the processor may already be damaged: "
                "Intel extended the warranty on these chips, so contact Intel or the seller.",
            ],
            evidence={
                "cpu": cpu,
                "bios_version": bios.get("version"),
                "bios_date": when.date().isoformat(),
                "fixed_from": _RAPTOR_FIX_DATE.date().isoformat(),
            },
        )
    ]


# Windows 10 left Microsoft's support on 14 October 2025 (support.microsoft.com,
# KB 5056949): no more regular security updates unless the PC is enrolled in
# Extended Security Updates. LTSC/LTSB editions have their own, longer dates.
_WINDOWS_10_END = datetime(2025, 10, 14, tzinfo=UTC)


@rule(
    "os.windows_10_end_of_support",
    "os",
    "Windows still supported",
    "The PC runs Windows 10, which no longer gets regular security updates.",
    "Windows edition from the collector",
)
def windows_10_end_of_support(run: RunData, t: Thresholds) -> list[Finding] | None:
    os_info = run.specs.get("os") if run.specs and isinstance(run.specs.get("os"), dict) else None
    caption = str(os_info.get("caption") or "") if os_info else ""
    if not caption:
        return None
    if "windows 10" not in caption.lower() or re.search(r"\bLTS[BC]\b", caption, re.IGNORECASE):
        return []
    now = run.captured_at or datetime.now(UTC)
    if now < _WINDOWS_10_END:
        return []
    return [
        Finding(
            code="os.windows_10_end_of_support",
            category="os",
            severity=Severity.INFO,
            title="Windows 10 no longer gets regular security updates",
            summary=(
                f"This PC runs {caption.replace('Microsoft ', '')}. Microsoft ended support for "
                "Windows 10 on 14 October 2025: unless the PC is enrolled in Extended Security "
                "Updates, it gets no more security fixes. It is not a fault and does not explain "
                "crashes or slowness, but it is worth planning for."
            ),
            next_checks=[
                "Open Settings > Windows Update: if it offers Windows 11, the upgrade keeps your "
                "files and apps.",
                "If this PC cannot run Windows 11, Extended Security Updates keep it patched for "
                "a while; plan the upgrade or a replacement.",
            ],
            evidence={"windows": caption},
        )
    ]


# Device Manager problem codes (Win32_PnPEntity.ConfigManagerErrorCode), in
# plain words. Codes not listed here are shown by number only.
_DEVICE_PROBLEMS: dict[int, str] = {
    1: "is not set up correctly",
    3: "has a damaged driver, or Windows was low on memory",
    10: "cannot start",
    12: "cannot get the resources it needs",
    14: "needs a restart to work",
    18: "needs its driver reinstalled",
    19: "has damaged settings in the registry",
    24: "is not present, not working, or has no driver",
    28: "has no driver installed",
    31: "is not working: Windows cannot load its driver",
    37: "has a driver Windows could not start",
    38: "needs a restart: an old copy of its driver is still loaded",
    39: "has a damaged or missing driver",
    40: "has a damaged driver entry in the registry",
    41: "has a driver loaded, but Windows cannot find the hardware",
    43: "was stopped by Windows because it reported problems",
    48: "has a driver Windows blocked because of known problems",
    52: "has a driver whose signature Windows cannot check",
}
# Not faults: disabled by the user (22) or in the BIOS (29), being removed
# (21), unplugged (45), or ready for safe removal (47).
_DEVICE_NOT_FAULTS = frozenset({21, 22, 29, 45, 47})
_DEVICE_RESTART = frozenset({14, 38})
# Device Manager's class names, as a person would say them.
_DEVICE_CLASS_WORDS = {
    "audioendpoint": "audio",
    "media": "sound",
    "net": "network",
    "display": "graphics",
    "hidclass": "input",
    "wpd": "phone or media player",
    "image": "camera or scanner",
    "camera": "camera",
    "printqueue": "printer",
    "printer": "printer",
    "ports": "serial port",
    "biometric": "fingerprint reader",
    "bluetooth": "Bluetooth",
    "usb": "USB",
    "diskdrive": "disk",
    "scsiadapter": "storage controller",
    "hdc": "storage controller",
    "system": "system",
    "keyboard": "keyboard",
    "mouse": "mouse",
}
# A problem on one of these is worth a warning: the PC depends on them.
_DEVICE_CORE_CLASSES = frozenset({"display", "diskdrive", "scsiadapter", "hdc", "processor"})


@rule(
    "driver.device_problem",
    "driver",
    "Devices in Device Manager",
    "Device Manager shows a device with a problem (a missing driver, or a device Windows stopped).",
    "Device Manager's list from collector 1.0.7",
)
def device_problem(run: RunData, t: Thresholds) -> list[Finding] | None:
    listed = run.specs.get("device_problems") if run.specs else None
    if listed is None:
        return None
    devices = [d for d in (listed if isinstance(listed, list) else [listed]) if isinstance(d, dict)]
    problems: list[tuple[str, str, int]] = []
    for device in devices:
        code = _number(device.get("problem_code"))
        if code is None or code <= 0 or int(code) in _DEVICE_NOT_FAULTS:
            continue
        name = str(device.get("name") or "").strip()
        kind = str(device.get("class") or "").strip()
        problems.append((name, kind, int(code)))
    if not problems:
        return []
    lines = []
    for name, kind, code in problems[:6]:
        word = _DEVICE_CLASS_WORDS.get(kind.lower(), kind)
        who = name or (f"one {word} device" if word else "one device with no name")
        what = _DEVICE_PROBLEMS.get(code, "has a problem")
        lines.append(f"{who} {what} (code {code})")
    more = f"; and {len(problems) - 6} more" if len(problems) > 6 else ""
    codes = sorted({code for _, _, code in problems})
    core = any(kind.lower() in _DEVICE_CORE_CLASSES for _, kind, _ in problems)
    checks: list[str] = []
    if any(code in _DEVICE_RESTART for code in codes):
        checks.append("Restart the PC, then run the check again.")
    if any(code == 43 and kind.lower() == "display" for _, kind, code in problems):
        checks.append(
            "Graphics card stopped by Windows (code 43): clean-install the graphics driver, "
            "then reseat the card and its power cables. If it stays, test the card in "
            "another PC."
        )
    if any(code not in _DEVICE_RESTART for code in codes):
        checks.append(
            "Install the driver from the PC or motherboard maker's support page, or run "
            "Windows Update including its optional driver updates."
        )
    if any(not name for name, _, _ in problems):
        checks.append(
            "For a device with no name: in Device Manager open it, then Properties > Details > "
            "Hardware Ids. The part after VEN_ names the maker, which tells you whose driver "
            "it needs."
        )
    if any(kind.lower() == "usb" for _, kind, _ in problems):
        checks.append("For a USB device: try another port and another cable.")
    return [
        Finding(
            code="driver.device_problem",
            category="driver",
            severity=Severity.WARNING if core else Severity.INFO,
            title=f"{len(problems)} device(s) with a problem in Device Manager",
            summary="Device Manager shows: " + "; ".join(lines) + more + ".",
            next_checks=checks,
            evidence={
                # One line per device: the page shows a list of objects as one
                # run of "key: value" pairs, which mixes the devices up.
                "devices": [
                    f"{name or 'no name'} ({kind or 'no class'}): code {code}"
                    for name, kind, code in problems[:20]
                ]
            },
            error_codes=[f"Code {code}" for code in codes],
        )
    ]


@rule(
    "os.no_page_file",
    "os",
    "Page file",
    "Windows has no page file, so programs crash when the RAM fills up.",
    "page file settings from collector 1.0.7",
)
def no_page_file(run: RunData, t: Thresholds) -> list[Finding] | None:
    page = run.specs.get("page_file") if run.specs else None
    if not isinstance(page, dict):
        return None
    files = _number(page.get("files"))
    if files is None:
        return None
    if files > 0:
        return []
    if page.get("automatic") is True:
        return None  # Windows manages one but none is in use: not clear, not checked
    return [
        Finding(
            code="os.no_page_file",
            category="os",
            severity=Severity.WARNING,
            title="Windows has no page file",
            summary=(
                "The page file is turned off. It lets Windows move memory it is not using "
                "out of RAM. Without it, when the RAM fills up, programs and games crash or "
                "Windows says it is out of memory, instead of only slowing down. Some games "
                "and programs also expect one to exist."
            ),
            next_checks=[
                "Turn it back on: Start > type 'Adjust the appearance and performance of "
                "Windows' > Advanced > Virtual memory > Change > tick 'Automatically manage "
                "paging file size for all drives' > OK, then restart.",
                "If it was turned off to save space on a small drive, free up space instead "
                "(see the free space check).",
            ],
            evidence={"page_files": 0, "managed_by_windows": page.get("automatic")},
        )
    ]


@rule(
    "os.long_uptime",
    "os",
    "Time since the last restart",
    "Windows has run for a week or more without a restart (a note, not a fault).",
    "the last start time from the collector",
)
def long_uptime(run: RunData, t: Thresholds) -> list[Finding] | None:
    os_info = run.specs.get("os") if run.specs else None
    hours = _number(os_info.get("uptime_hours")) if isinstance(os_info, dict) else None
    if hours is None or hours < 0:
        return None
    days = hours / 24
    if days < t.uptime_note_days:
        return []
    return [
        Finding(
            code="os.long_uptime",
            category="os",
            severity=Severity.INFO,
            title=f"Windows has not restarted for {days:.0f} days",
            summary=(
                f"Windows has been running for {days:.0f} days since it last started. Shutting "
                "down does not reset this when Fast Startup is on (the Windows default): only "
                "Restart starts Windows fresh. Drivers and updates that wait for a restart, "
                "and slowdowns that build up over time, are common reasons a PC acts oddly."
            ),
            next_checks=[
                "Restart the PC (Start > Power > Restart, not Shut down), then check whether "
                "the problem is still there.",
                "If it goes away after the restart, note it: it points at a driver or an "
                "update that needed one.",
            ],
            evidence={"days_since_start": round(days, 1)},
        )
    ]


@rule(
    "os.restart_pending",
    "os",
    "Restart waiting",
    "Windows is waiting for a restart to finish installing updates (a note, not a fault).",
    "the restart flags Windows sets, from collector 1.0.8",
)
def restart_pending(run: RunData, t: Thresholds) -> list[Finding] | None:
    pending = run.specs.get("restart_pending") if run.specs else None
    if not isinstance(pending, bool):
        return None
    if not pending:
        return []
    return [
        Finding(
            code="os.restart_pending",
            category="os",
            severity=Severity.INFO,
            title="Windows is waiting for a restart",
            summary=(
                "Windows has updates or components that finish installing only when the PC "
                "restarts. Until then, a driver or part of Windows can be half updated, which "
                "is a common reason for odd behaviour."
            ),
            next_checks=[
                "Restart the PC (Start > Power > Restart, not Shut down) and let the updates "
                "finish, then check whether the problem is still there.",
            ],
        )
    ]
