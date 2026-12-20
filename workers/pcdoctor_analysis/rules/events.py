"""Rules that read the Windows event log.

Event ids, levels and message texts were dumped from a real Windows machine
(docs/verified-facts.md). Where a provider has no machine-readable definition
(disk, storahci, stornvme, Display), the ids are the long-documented ones.
"""

from __future__ import annotations

import re
from collections import Counter
from datetime import UTC, datetime, timedelta
from statistics import median
from typing import Any

from ..loader import RunData, parse_time
from ..model import Finding, Severity, Thresholds
from ..stopcodes import STOP_CODES, format_code, parse_code
from . import rule

WHEA = "Microsoft-Windows-WHEA-Logger"
KERNEL_POWER = "Microsoft-Windows-Kernel-Power"
WER = "Microsoft-Windows-WER-SystemErrorReporting"
MEMDIAG = "Microsoft-Windows-MemoryDiagnostics-Results"
PROCESSOR_POWER = "Microsoft-Windows-Kernel-Processor-Power"


def _clause(text: str) -> str:
    """A sentence from the stop-code guide, without its closing full stop, to
    sit inside a longer sentence."""
    return text.strip().rstrip(".").rstrip()


def _times(events: list[dict[str, Any]]) -> tuple[str, str]:
    stamps = sorted(str(e.get("time", "")) for e in events if e.get("time"))
    return (stamps[0], stamps[-1]) if stamps else ("", "")


def _window(run: RunData) -> str:
    days = run.event_window_days
    return f"the last {days} days" if days else "the collected period"


# ------------------------------------------------------------------- WHEA

_COMPONENT = re.compile(r"(?:Reported by component|Component):\s*([^\r\n]+)", re.IGNORECASE)
_ERROR_TYPE = re.compile(r"Error Type:\s*([^\r\n]+)", re.IGNORECASE)

# Where to look, by the component Windows names in the event.
_WHEA_ADVICE: dict[str, tuple[str, list[str]]] = {
    "processor": (
        "cpu",
        [
            "Reset the BIOS to defaults: remove any overclock, undervolt or curve optimizer.",
            "Update the BIOS - it carries CPU microcode fixes.",
            "Check CPU temperature under load and the cooler mounting.",
            "If errors continue at stock settings, test with another power supply, then "
            "suspect the CPU or motherboard.",
        ],
    ),
    "memory": (
        "memory",
        [
            "Run MemTest86 or Windows Memory Diagnostic for at least one full pass.",
            "Turn XMP/EXPO off and retest; if the errors stop, the profile is not stable.",
            "Test one stick at a time to find the bad module or slot.",
        ],
    ),
    "pci": (
        "motherboard",
        [
            "Reseat the graphics card and any NVMe drives or add-in cards.",
            "If a PCIe riser cable is used, replace it or set the slot to an older PCIe "
            "generation in the BIOS.",
            "Update the chipset driver and the BIOS.",
            "Look at the Bus:Device:Function in the event to see which device it is.",
        ],
    ),
}


# WHEA-Logger event ids, from the provider's own definitions on Windows
# (docs/verified-facts.md). Using the id first keeps this working on a
# non-English Windows, where the message text is translated.
WHEA_FATAL_IDS = frozenset({1, 16, 18, 20, 22, 24, 26, 29, 40, 42, 44, 46, 48})
WHEA_CORRECTED_IDS = frozenset({2, 17, 19, 21, 23, 25, 27, 28, 41, 43, 45, 47, 49})
_WHEA_COMPONENT_BY_ID: dict[int, str] = {
    **dict.fromkeys((18, 19, 28, 29), "Processor Core"),
    **dict.fromkeys((20, 21), "AMD Northbridge"),
    **dict.fromkeys((22, 23, 46, 47, 48, 49), "Memory"),
    **dict.fromkeys((24, 25, 42, 43), "PCI/PCI-X Bus"),
    **dict.fromkeys((26, 27, 44, 45), "PCI/PCI-X Device"),
}


def _whea_component(event: dict[str, Any]) -> str:
    known = _WHEA_COMPONENT_BY_ID.get(event.get("id"))  # type: ignore[arg-type]
    if known:
        return known
    # Ids 16, 17, 40 and 41 name the component only in the message text.
    match = _COMPONENT.search(str(event.get("message", "")))
    return match.group(1).strip() if match else "Unknown component"


def _whea_advice(components: Counter[str]) -> tuple[str, list[str]]:
    top = components.most_common(1)[0][0].lower() if components else ""
    for key, advice in _WHEA_ADVICE.items():
        if key in top:
            return advice
    return (
        "motherboard",
        [
            "Open the event in Event Viewer: the details name the component and error source.",
            "Reset the BIOS to defaults and update it.",
            "Check temperatures and test with a known-good power supply.",
        ],
    )


def _is_corrected(event: dict[str, Any]) -> bool:
    event_id = event.get("id")
    if event_id in WHEA_CORRECTED_IDS:
        return True
    if event_id in WHEA_FATAL_IDS:
        return False
    # An id this list does not know: fall back to the wording, then the level.
    message = str(event.get("message", "")).lower()
    if "corrected" in message:
        return True
    if "fatal" in message:
        return False
    return str(event.get("level", "")).lower() in ("warning", "information")


def _whea_summary(events: list[dict[str, Any]]) -> tuple[Counter[str], Counter[str], list[str]]:
    components: Counter[str] = Counter()
    types: Counter[str] = Counter()
    ids: list[str] = []
    for event in events:
        message = str(event.get("message", ""))
        components[_whea_component(event)] += 1
        match = _ERROR_TYPE.search(message)
        if match:
            types[match.group(1).strip()] += 1
        code = f"WHEA-{event.get('id')}"
        if code not in ids:
            ids.append(code)
    return components, types, ids


def _counter_text(counter: Counter[str]) -> str:
    return ", ".join(f"{name} ({count})" for name, count in counter.most_common(4))


@rule(
    "hardware.whea_fatal",
    "cpu",
    "Fatal hardware errors (WHEA)",
    "The hardware reported an error it could not recover from.",
    "the Windows event log",
)
def whea_fatal(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = [e for e in run.events_from(WHEA) if not _is_corrected(e)]
    # Id 3 is an informational record, not an error.
    events = [e for e in events if e.get("id") != 3]
    if not events:
        return []
    components, types, ids = _whea_summary(events)
    category, checks = _whea_advice(components)
    first, last = _times(events)
    summary = (
        f"Windows logged {len(events)} fatal hardware error(s) in {_window(run)}, reported by: "
        f"{_counter_text(components)}. "
    )
    if types:
        summary += f"Error type: {_counter_text(types)}. "
    summary += (
        "These come from the hardware itself, not from Windows or a program, and usually go "
        "with a blue screen (WHEA_UNCORRECTABLE_ERROR) or a sudden restart."
    )
    return [
        Finding(
            code="hardware.whea_fatal",
            category=category,
            severity=Severity.CRITICAL,
            title=f"{len(events)} fatal hardware error(s): {components.most_common(1)[0][0]}",
            summary=summary,
            next_checks=checks,
            evidence={
                "count": len(events),
                "components": dict(components),
                "error_types": dict(types),
                "first": first,
                "last": last,
            },
            error_codes=ids,
        )
    ]


@rule(
    "hardware.whea_corrected",
    "cpu",
    "Corrected hardware errors (WHEA)",
    "The hardware keeps making errors that it manages to correct - an early warning.",
    "the Windows event log",
)
def whea_corrected(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = [e for e in run.events_from(WHEA) if _is_corrected(e) and e.get("id") != 3]
    if len(events) < t.whea_corrected_warn:
        return []
    components, types, ids = _whea_summary(events)
    category, checks = _whea_advice(components)
    first, last = _times(events)
    summary = (
        f"Windows logged {len(events)} corrected hardware error(s) in {_window(run)}, reported "
        f"by: {_counter_text(components)}. "
    )
    if types:
        summary += f"Error type: {_counter_text(types)}. "
    pcie_only = bool(components) and all("pci" in c.lower() for c in components)
    if pcie_only:
        # Corrected PCIe errors are also logged on healthy PCs, often with PCIe
        # power saving (ASPM) on, so the text is gentler; the severity stays.
        summary += (
            "Each one was caught and fixed, so nothing crashed. Corrected errors on the PCIe "
            "link are fairly common, for example with PCIe power saving turned on, and a few "
            "now and then are usually harmless. Many of them, or ones that come with crashes, "
            "graphics driver resets or a device dropping out, point at a loose card, a riser "
            "cable or the slot."
        )
        checks = [
            *checks,
            "If they come often, turn off PCIe power saving (Link State Power Management in "
            "the Windows power plan's advanced settings, or ASPM in the BIOS) and see whether "
            "they stop.",
        ]
    else:
        summary += (
            "Each one was caught and fixed, so nothing crashed - but healthy hardware does "
            "not produce these. They are often the first sign of an unstable overclock or "
            "undervolt, marginal RAM, or a bad PCIe connection, and they can turn into crashes."
        )
    return [
        Finding(
            code="hardware.whea_corrected",
            category=category,
            severity=Severity.WARNING,
            title=f"{len(events)} corrected hardware error(s): {components.most_common(1)[0][0]}",
            summary=summary,
            next_checks=checks,
            evidence={
                "count": len(events),
                "components": dict(components),
                "error_types": dict(types),
                "pcie_only": pcie_only,
                "first": first,
                "last": last,
            },
            error_codes=ids,
        )
    ]


# -------------------------------------------------------- shutdowns, crashes


def _data(event: dict[str, Any]) -> dict[str, Any]:
    data = event.get("data")
    return data if isinstance(data, dict) else {}


def _int(value: Any) -> int | None:
    """Event data arrives as text: '0', '292', sometimes '0x124'."""
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value
    if isinstance(value, str):
        text = value.strip()
        try:
            return int(text, 16) if text.lower().startswith("0x") else int(text)
        except ValueError:
            return None
    return None


@rule(
    "power.unexpected_shutdown",
    "power",
    "Unexpected shutdowns",
    "The PC lost power or froze and was forced off, without a blue screen.",
    "the Windows event log",
)
def unexpected_shutdown(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = run.events_from(KERNEL_POWER, (41,))
    # A Kernel-Power 41 with a bug check code is a blue screen; the blue-screen
    # rule reports those. This rule is for the ones with no code at all.
    silent = [e for e in events if not _int(_data(e).get("BugcheckCode"))]
    if not silent:
        return []
    button = sum(
        1
        for e in silent
        if _int(_data(e).get("PowerButtonTimestamp"))
        or str(_data(e).get("LongPowerButtonPressDetected", "")).lower() == "true"
    )
    first, last = _times(silent)
    count = len(silent)
    summary = (
        f"The PC lost power or locked up {count} time(s) in {_window(run)}. It did not "
        "blue-screen, so Windows had no chance to record why: either the power was cut or "
        "the PC froze completely."
    )
    if button:
        summary += (
            f" In {button} of them the power button was held down, so the PC had hung and was "
            "forced off."
        )
    checks = [
        "Think back to what the PC was doing each time. During games or other heavy work "
        "points at the power supply or heat; sitting idle points at sleep settings, RAM or "
        "the motherboard.",
        "Check the power supply: wattage against the GPU, age, and that every modular cable "
        "is fully seated at both ends. Swap in a known-good PSU if you can.",
        "Check CPU and GPU temperatures under load - an overheat cut-off looks exactly like this.",
        "Check the wall side: power strip, UPS, loose kettle lead.",
        "Reset the BIOS to defaults (no overclock, no undervolt) and retest.",
    ]
    return [
        Finding(
            code="power.unexpected_shutdown",
            category="power",
            severity=Severity.CRITICAL
            if count >= t.unexpected_shutdowns_crit
            else Severity.WARNING,
            title=f"{count} unexpected shutdown(s) with no stop code",
            summary=summary,
            next_checks=checks,
            evidence={
                "count": count,
                "power_button_held": button,
                "first": first,
                "last": last,
            },
            error_codes=["Kernel-Power-41"],
        )
    ]


_BUGCHECK_IN_TEXT = re.compile(r"bugcheck was:\s*(0x[0-9A-Fa-f]{1,8})", re.IGNORECASE)


def _bugcheck_code(event: dict[str, Any]) -> int | None:
    data = _data(event)
    # BugCheck events: param1 is "0x00000124 (0x..., 0x..., 0x..., 0x...)".
    param = data.get("param1")
    if param not in (None, ""):
        code = parse_code(str(param).split("(")[0])
        if code:
            return code
    # Kernel-Power stores the stop code as a decimal number.
    code = _int(data.get("BugcheckCode"))
    if code:
        return code
    match = _BUGCHECK_IN_TEXT.search(str(event.get("message", "")))
    return int(match.group(1), 16) if match else None


@rule(
    "stability.bluescreen",
    "os",
    "Blue screens",
    "Windows crashed with a stop code (blue screen).",
    "the Windows event log",
)
def bluescreen(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    wer = run.events_from(WER, (1000, 1001, 1006))
    drivers = Counter(
        str(_data(e).get("SuspectedDriver", "")).strip()
        for e in run.events_from(WER, (1019,))
        if str(_data(e).get("SuspectedDriver", "")).strip()
    )
    codes: Counter[int] = Counter()
    unknown = 0
    source = wer
    if wer:
        for event in wer:
            code = _bugcheck_code(event)
            if code:
                codes[code] += 1
            else:
                unknown += 1
    else:
        # No BugCheck events (they are skipped when the dump cannot be written),
        # so fall back to the stop code Kernel-Power 41 carries.
        source = [
            e for e in run.events_from(KERNEL_POWER, (41,)) if _int(_data(e).get("BugcheckCode"))
        ]
        for event in source:
            codes[_int(_data(event).get("BugcheckCode")) or 0] += 1
    total = sum(codes.values()) + unknown
    if total == 0:
        return []

    lines = []
    hardware = False
    for code, count in codes.most_common():
        entry = STOP_CODES.get(code)
        times = f", {count} times" if count > 1 else ""
        if entry:
            hardware = hardware or entry.hardware_likely
            # Plain meaning first, the code after it in brackets. The guide's
            # meanings are whole sentences; inside a list the full stop goes
            # (the summary ends with one of its own).
            if entry.meaning:
                lines.append(f"{_clause(entry.meaning)} ({entry.hex} {entry.name}{times})")
            else:
                lines.append(f"{entry.hex} {entry.name}{times}")
        else:
            lines.append(f"stop code {format_code(code)}{times}, not in the built-in list")
    if unknown:
        lines.append(f"{unknown} crash(es) where Windows did not record the stop code")

    top = STOP_CODES.get(codes.most_common(1)[0][0]) if codes else None
    category = top.category if top and top.category != "other" else "os"
    checks = list(top.checks) if top and top.checks else []
    if drivers:
        named = ", ".join(f"{name} ({count})" for name, count in drivers.most_common(3))
        checks.insert(0, f"Windows named a possibly related driver: {named}. Start there.")
    if len(codes) >= 3:
        checks.insert(
            0,
            "Test the RAM first, then the CPU and the power supply: several different stop "
            "codes usually means hardware, not one bad driver.",
        )
    if not checks:
        checks = [
            "Look the stop code up and check the driver named on the blue screen.",
            "Test the RAM and check disk health.",
        ]
    checks.append(
        "If none of that finds it, a technician can open the crash files in "
        "C:\\Windows\\Minidump with WinDbg to see which driver was running."
    )

    first, last = _times(source)
    severe = total >= t.bluescreens_crit or hardware
    summary = f"Windows blue-screened {total} time(s) in {_window(run)}: " + "; ".join(lines) + "."
    if top and top.causes:
        causes = "; ".join(_clause(cause) for cause in top.causes)
        summary += f" Usual causes, most likely first: {causes}."
    disk_events = [
        e
        for e in run.events
        if _STORAGE_EVENTS.get(str(e.get("provider", "")).lower(), {}).get(e.get("id"))  # type: ignore[arg-type]
    ]
    gap = _near_a_crash(disk_events, _crash_records(run))
    if gap is not None:
        summary += _INCIDENT_NOTE.format(gap=gap)
        checks.insert(0, "Check the disk error found in the same run first (see that finding).")
        if 0x9F in codes and _near_a_crash(_usb_disk_events(run, disk_events), _crash_records(run)):
            summary += _USB_POWER_NOTE
            checks[1:1] = _USB_POWER_CHECKS
    return [
        Finding(
            code="stability.bluescreen",
            category=category,
            severity=Severity.CRITICAL if severe else Severity.WARNING,
            title=(
                f"{total} blue screen(s): "
                + (f"{top.hex} {top.name}" if top else "stop code not recorded")
                + (f" and {len(codes) - 1} other code(s)" if len(codes) > 1 else "")
            ),
            summary=summary,
            next_checks=checks,
            evidence={
                "count": total,
                "codes": {format_code(c): n for c, n in codes.most_common()},
                "suspected_drivers": dict(drivers),
                "minutes_after_a_disk_error": gap,
                "first": first,
                "last": last,
            },
            error_codes=[format_code(c) for c, _ in codes.most_common()],
        )
    ]


# ------------------------------------------------------------ other events


@rule(
    "gpu.driver_timeout",
    "gpu",
    "Graphics driver resets",
    "The graphics driver stopped responding and Windows restarted it.",
    "the Windows event log",
)
def gpu_driver_timeout(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = run.events_from("Display", (4101,))
    if len(events) < t.display_driver_resets_warn:
        return []
    first, last = _times(events)
    return [
        Finding(
            code="gpu.driver_timeout",
            category="gpu",
            severity=Severity.WARNING,
            title=f"Graphics driver stopped responding {len(events)} time(s)",
            summary=(
                f"The display driver hung and was restarted {len(events)} time(s) in "
                f"{_window(run)}. Each time, the screen goes black for a second, a game freezes, "
                "or it crashes to the desktop. One or two after a driver update "
                "can be nothing; a pattern points at the card, its power or its cooling."
            ),
            next_checks=[
                "Clean-install the graphics driver (DDU in Safe Mode, then the current driver).",
                "Remove any GPU overclock or undervolt.",
                "Check GPU temperature under load and reseat the card and its power cables - "
                "use separate PCIe cables, not one daisy-chained cable.",
                "Check the power supply is big enough for the card.",
                "Test the card in another PC, or another card in this one.",
            ],
            evidence={"count": len(events), "first": first, "last": last},
            error_codes=["Display-4101"],
        )
    ]


# "Disk 1" in English messages (id 153); the device path "\Device\Harddisk1\DR1"
# (ids 7, 51 and others) is the same in every Windows language.
_DISK_NUMBER = re.compile(r"\bDisk (\d+)\b|\\Harddisk(\d+)\\", re.IGNORECASE)
INCIDENT_MINUTES = 30


def _when(event: dict[str, Any]) -> datetime | None:
    try:
        stamp = datetime.fromisoformat(str(event.get("time", "")).replace("Z", "+00:00"))
    except ValueError:
        return None
    return stamp if stamp.tzinfo else stamp.replace(tzinfo=UTC)


def _crash_records(run: RunData) -> list[dict[str, Any]]:
    """The events Windows writes about a blue screen. They are written when
    Windows starts again, so their time is the restart, not the crash."""
    records = [e for e in run.events_from(WER, (1001,)) if _bugcheck_code(e)]
    records += [
        e for e in run.events_from(KERNEL_POWER, (41,)) if _int(_data(e).get("BugcheckCode"))
    ]
    return records


def _near_a_crash(disk_events: list[dict[str, Any]], crashes: list[dict[str, Any]]) -> int | None:
    """Minutes from a disk error to the next blue-screen record, if within
    INCIDENT_MINUTES (the record comes after the crash, so only later ones)."""
    gaps = []
    for disk_event in disk_events:
        start = _when(disk_event)
        for crash in crashes:
            end = _when(crash)
            if start and end and timedelta(0) <= end - start <= timedelta(minutes=INCIDENT_MINUTES):
                gaps.append(int((end - start).total_seconds() // 60))
    return min(gaps) if gaps else None


_INCIDENT_NOTE = (
    " A disk error and a blue screen were logged {gap} minute(s) apart, so they are possibly "
    "one incident - a drive that stops answering can leave a driver stuck. (The blue-screen "
    "record is written when Windows restarts, so the crash itself was a little earlier.)"
)


_USB_POWER_NOTE = (
    " The disk error was on a USB drive, and a USB storage device (or its driver) that fails "
    "to change power state - typically when the PC shuts down or goes to sleep - is a common "
    "cause of this stop code, so that drive is the likely suspect."
)
_USB_POWER_CHECKS = [
    "Eject USB drives before shutting down or sleeping, and try the PC without the drive "
    "plugged in.",
    "Plug the drive straight into a port on the PC, not a hub, and update the chipset and "
    "USB controller drivers.",
    "If it does not happen again without the drive, that was the cause.",
]
_USB_DISK_CHECKS = [
    "Back up anything important on the drive before testing further.",
    "Try another cable, and a port on the PC itself (not a hub or a monitor or keyboard port).",
    "Check the drive on another PC - if it fails there too, the drive is the problem.",
    "Eject the drive before shutting down or unplugging it, and make sure it keeps power "
    "(a drive without its own power supply can need a powered hub).",
]


def _disk_bus_kinds(run: RunData) -> dict[int, tuple[str, str]]:
    """Disk number -> (bus kind, name) for the listed drives that are USB
    ("usb") or a memory card ("card"); other drives are left out."""
    kinds: dict[int, tuple[str, str]] = {}
    disks = run.disks.get("physical_disks", []) if run.disks else []
    for d in disks:
        number = d.get("number")
        if not isinstance(number, int) or isinstance(number, bool):
            continue
        bus = str(d.get("bus_type") or "").strip().lower()
        if bus == "usb":
            kinds[number] = ("usb", d.get("name") or "a drive")
        elif bus in ("sd", "mmc"):
            kinds[number] = ("card", d.get("name") or "a drive")
    return kinds


def _disk_numbers(events: list[dict[str, Any]]) -> list[int]:
    return sorted(
        {
            int(english or path)
            for e in events
            for english, path in _DISK_NUMBER.findall(str(e.get("message", "")))
        }
    )


def _usb_disk_events(run: RunData, events: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The events that name a USB drive or memory card."""
    removable = _disk_bus_kinds(run)
    return [e for e in events if any(n in removable for n in _disk_numbers([e]))]


def _which_disks(run: RunData, events: list[dict[str, Any]]) -> tuple[str, list[int]]:
    """Name the drive(s) Windows calls "Disk N" in the event messages, from the
    disk numbers the collector records (older runs have none)."""
    numbers = _disk_numbers(events)
    if not numbers:
        return "", []
    disks = run.disks.get("physical_disks", []) if run.disks else []
    known = {
        d.get("number"): d.get("name") or "a drive"
        for d in disks
        if isinstance(d.get("number"), int)
    }
    removable = _disk_bus_kinds(run)
    parts = []
    for number in numbers:
        if number in removable:
            kind, name = removable[number]
            what = "a USB drive" if kind == "usb" else "a memory card"
            parts.append(f"Disk {number} is the {name}, {what}")
        elif not known:
            parts.append(
                f"Windows calls the drive Disk {number}; this run does not record disk numbers, "
                "so it cannot say which drive that is"
            )
        elif number in known:
            parts.append(f"Disk {number} is the {known[number]}")
        else:
            parts.append(
                f"Disk {number} is none of the drives listed - often a USB drive or card reader "
                "that is no longer plugged in"
            )
    return " " + ". ".join(parts) + ".", numbers


def _during_capture(run: RunData, events: list[dict[str, Any]]) -> bool:
    """Any of the events falls between the capture's start and finish."""
    start = run.captured_at
    end = parse_time(run.manifest.get("finished_at"))
    if start is None or end is None or run.manifest.get("mode") == "quick":
        return False
    return any(start <= when <= end for e in events if (when := _when(e)) is not None)


def _age_days(run: RunData, events: list[dict[str, Any]]) -> int | None:
    """Whole days from the newest event to the start of the run."""
    start = run.captured_at
    stamps = [w for e in events if (w := _when(e)) is not None]
    if start is None or not stamps:
        return None
    return max(0, (start - max(stamps)).days)


def _absent_disks(run: RunData, numbers: list[int]) -> bool:
    """Every disk the errors name is missing from the disks this run lists
    (and the run does list disk numbers)."""
    disks = run.disks.get("physical_disks", []) if run.disks else []
    listed = {d.get("number") for d in disks if isinstance(d.get("number"), int)}
    return bool(numbers) and bool(listed) and not any(n in listed for n in numbers)


# A drive that is not listed is usually an unplugged USB drive or card, but
# an internal drive that died also drops out of the list: both are covered.
_ABSENT_DISK_CHECKS = [
    "If it was a USB drive or memory card that is unplugged now, the errors are about "
    "that drive, not this PC: plug it in and check again, or ignore them if you no "
    "longer use it.",
    "If a drive inside the PC is missing from This PC or Disk Management, it may have "
    "failed: back up what you can, then check its cable and power, or its M.2 slot.",
]


# provider (lower case) -> {event id: (what it means, is it serious)}
_STORAGE_EVENTS: dict[str, dict[int, tuple[str, bool]]] = {
    "disk": {
        7: ("a bad block on the disk", True),
        11: ("a controller error", False),
        51: ("an error during a paging operation", False),
        52: ("the drive predicting its own failure", True),
        153: ("an I/O operation that had to be retried", False),
    },
    "storahci": {129: ("a reset sent to a drive that stopped answering", False)},
    "stornvme": {
        11: ("a controller error", False),
        129: ("a reset sent to a drive that stopped answering", False),
    },
    "ntfs": {55: ("file system corruption", True)},
    "microsoft-windows-ntfs": {55: ("file system corruption", True)},
}


@rule(
    "storage.io_errors",
    "storage",
    "Disk and file-system errors",
    "Windows logged bad blocks, drive resets, I/O retries or file-system corruption.",
    "the Windows event log",
)
def storage_io_errors(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    counts: Counter[str] = Counter()
    codes: list[str] = []
    matched: list[dict[str, Any]] = []
    serious = False
    for event in run.events:
        provider = str(event.get("provider", "")).lower()
        known = _STORAGE_EVENTS.get(provider, {}).get(event.get("id"))  # type: ignore[arg-type]
        if not known:
            continue
        meaning, is_serious = known
        counts[meaning] += 1
        serious = serious or is_serious
        matched.append(event)
        label = "Ntfs" if "ntfs" in provider else provider
        code = f"{label}-{event.get('id')}"
        if code not in codes:
            codes.append(code)
    if not matched:
        return []
    first, last = _times(matched)
    detail = "; ".join(f"{count}x {meaning}" for meaning, count in counts.most_common())
    which, numbers = _which_disks(run, matched)
    gap = _near_a_crash(matched, _crash_records(run))
    incident = _INCIDENT_NOTE.format(gap=gap) if gap is not None else ""
    removable = _disk_bus_kinds(run)
    # Every disk the errors name is a listed USB drive or card: much less serious
    # for the PC than an internal drive, so a critical finding drops to a warning
    # (a warning stays one - the errors are still real).
    removable_only = bool(numbers) and all(n in removable for n in numbers)
    absent_only = not removable_only and _absent_disks(run, numbers)
    in_capture = _during_capture(run, matched)
    age = _age_days(run, matched)
    if in_capture:
        when_note = (
            " At least one was logged during this capture, so the game may have frozen "
            "while the drive was not answering."
        )
    elif age is not None and age >= 1:
        when_note = f" The newest of them is {age} day(s) old."
    elif age is not None:
        when_note = " The newest of them was logged less than a day before this run started."
    else:
        when_note = ""
    if removable_only:
        usb_note = (
            " Errors on a USB drive usually come from the cable, the port or hub, the drive "
            "being unplugged or losing power while in use, or the drive itself - much less "
            "serious for the PC than an internal drive, though anything on that drive is "
            "still at risk."
        )
        checks = list(_USB_DISK_CHECKS)
        names = sorted({str(removable[n][1]).strip() for n in numbers if removable[n][1]})
        if len(names) == 1:
            checks[0] = f"Back up anything important on {names[0]} before testing further."
    else:
        names = []
        usb_note = ""
        checks = [
            "Back up anything important before testing further.",
            "Check the drive's health and reliability counters (see the disk findings).",
            "Replace the SATA cable or move the drive to another port or M.2 slot.",
            "Update the SSD firmware and the storage controller driver.",
            "Run 'chkdsk /scan' on the affected volume.",
        ]
        if serious:
            # Bad blocks and failure warnings come from the drive itself; a new
            # cable only helps a drive that otherwise reports as healthy.
            checks[2] = (
                "If the drive's own health check also shows problems, plan to replace the "
                "drive. Try another cable, port or M.2 slot only if it reports as healthy."
            )
        if any(n in removable for n in numbers):
            checks[1:1] = _USB_DISK_CHECKS[1:]
        elif absent_only:
            # No drive here to check, re-cable or update: say what it means.
            checks = list(_ABSENT_DISK_CHECKS)
    return [
        Finding(
            code="storage.io_errors",
            category="storage",
            severity=Severity.CRITICAL if serious and not removable_only else Severity.WARNING,
            title=(
                f"{len(matched)} disk error event(s) on the USB drive {names[0]}"
                if removable_only and len(names) == 1
                else f"{len(matched)} disk error event(s) on a USB drive or memory card"
                if removable_only
                else f"{len(matched)} disk error event(s) in the event log"
            ),
            summary=(
                f"Windows logged storage errors in {_window(run)}: {detail}. "
                + (
                    "Bad blocks, failure predictions and file-system corruption mean data is "
                    "at risk now."
                    if serious
                    else "Resets and retries mean a drive stopped answering for a moment - a "
                    "failing drive, a bad cable or port, or a power problem."
                )
                + when_note
                + which
                + usb_note
                + incident
            ),
            next_checks=checks,
            evidence={
                "count": len(matched),
                "by_kind": dict(counts),
                "first": first,
                "last": last,
                "disk_numbers": numbers,
                "removable_only": removable_only,
                # Every disk named is missing from the list now (usually an
                # unplugged USB drive): listed after what was measured.
                "absent_only": absent_only,
                "during_capture": in_capture,
                "newest_age_days": age,
                "minutes_before_a_blue_screen": gap,
            },
            error_codes=codes,
        )
    ]


@rule(
    "memory.diagnostic_failed",
    "memory",
    "Windows Memory Diagnostic result",
    "Windows Memory Diagnostic found bad memory.",
    "a Windows Memory Diagnostic result in the event log",
)
def memory_diagnostic_failed(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    results = run.events_from(MEMDIAG, (1101, 1102, 1201, 1202))
    if not results:
        return None  # the test has not been run in the collected period
    failed = [e for e in results if e.get("id") in (1102, 1202)]
    if not failed:
        return []
    _, last = _times(failed)
    return [
        Finding(
            code="memory.diagnostic_failed",
            category="memory",
            severity=Severity.CRITICAL,
            title="Windows Memory Diagnostic detected hardware errors",
            summary=(
                "Windows Memory Diagnostic tested the RAM and found errors. That is a strong "
                "sign that a memory stick, the slot it sits in, or the memory settings in the "
                "BIOS are bad. Random crashes, corrupt files and failed installs follow."
            ),
            next_checks=[
                "Turn XMP/EXPO off and run the test again - if it passes, the profile is not "
                "stable on this board.",
                "Test one stick at a time, in the slot the board manual lists first, to find "
                "the bad module.",
                "Test the good stick in each slot to rule out a bad slot.",
                "Replace the faulty module (RAM is usually under lifetime warranty).",
            ],
            evidence={"failed_results": len(failed), "last": last},
            error_codes=[f"MemoryDiagnostics-{failed[-1].get('id')}"],
        )
    ]


_LIMIT_SECONDS = re.compile(r"for (\d+) seconds", re.IGNORECASE)
_LIMIT_PROCESSOR = re.compile(r"processor (\d+) in group (\d+)", re.IGNORECASE)


def _firmware_limit_seconds(events: list[dict[str, Any]]) -> int | None:
    """The longest total time one processor was held back, from the "for N
    seconds" in each message (each event counts the time since the last
    report). Summed per processor, because Windows can log one event per
    processor for the same limit. None when no message says how long."""
    per_processor: Counter[str] = Counter()
    found = False
    for event in events:
        message = str(event.get("message", ""))
        seconds = _LIMIT_SECONDS.search(message)
        if not seconds:
            continue
        found = True
        which = _LIMIT_PROCESSOR.search(message)
        key = f"{which[1]}/{which[2]}" if which else "?"
        per_processor[key] += int(seconds[1])
    if not found:
        return None
    return max(per_processor.values())


def _busy_cpu_perf(run: RunData, t: Thresholds) -> float | None:
    """Median CPU speed against rated (Windows performance counter) while the
    CPU was busy; an idle CPU slows down on its own. None without the data."""
    sensors = run.sensors
    if sensors is None:
        return None
    perf = sensors.series.get("cpu_perf_pct", [])
    load = sensors.series.get("cpu_core_max_load_pct") or sensors.series.get("cpu_load_pct", [])
    busy = [
        p
        for i, p in enumerate(perf)
        if p is not None
        and i < len(load)
        and load[i] is not None
        and load[i] >= t.throttle_min_load_pct
    ]
    return median(busy) if len(busy) >= 10 else None


def _on_laptop(run: RunData) -> bool:
    """A laptop: the collector says so, or it does not say and the PC has a
    battery. A desktop's UPS on USB shows up as a battery too, so a PC the
    collector calls a desktop or a server stays one."""
    from .battery import battery_facts  # late: battery registers its own rules

    system = run.specs.get("system") if isinstance(run.specs, dict) else None
    kind = str(system.get("type", "")).lower() if isinstance(system, dict) else ""
    if kind == "laptop":
        return True
    if kind in ("desktop", "server"):
        return False
    return battery_facts(run) is not None


def _battery_use(run: RunData) -> tuple[int, int] | None:
    """(entries on battery, all entries) from the battery report's recent
    usage, or None without usable numbers."""
    report = run.specs.get("battery_report") if isinstance(run.specs, dict) else None
    usage = report.get("recent_usage") if isinstance(report, dict) else None
    if not isinstance(usage, dict):
        return None
    on_battery, entries = usage.get("on_battery"), usage.get("entries")
    if not all(isinstance(v, int) and not isinstance(v, bool) for v in (on_battery, entries)):
        return None
    if not 0 <= on_battery <= entries or entries == 0:
        return None
    return on_battery, entries


def _cpu_throttling_found(run: RunData, t: Thresholds) -> bool:
    from . import thermal  # late: thermal registers its own rules

    return any(f.severity is not Severity.INFO for f in thermal.cpu_throttling(run, t) or [])


@rule(
    "cpu.firmware_speed_limit",
    "cpu",
    "CPU speed limited by firmware",
    "The firmware is holding the processor below full speed.",
    "the Windows event log",
)
def firmware_speed_limit(run: RunData, t: Thresholds) -> list[Finding] | None:
    if not run.events_collected:
        return None
    events = run.events_from(PROCESSOR_POWER, (37,))
    if not events:
        return []
    first, last = _times(events)
    seconds = _firmware_limit_seconds(events)
    perf = _busy_cpu_perf(run, t)
    slow_now = perf is not None and perf < t.firmware_limit_perf_pct
    long_limit = seconds is not None and seconds >= t.firmware_limit_warn_s
    laptop = _on_laptop(run)
    # On a laptop, and above all a thin one on battery, the firmware holds
    # the CPU back as routine power management (real HP Spectre x360,
    # 2026-12-18: 11 events, "31038 minutes" in total, on battery 300 of 321
    # recent entries, while the load test ran at 174% of base speed). There
    # it warns only with a problem measured in the same run.
    routine = laptop and long_limit and not slow_now and not _cpu_throttling_found(run, t)
    serious = (long_limit or slow_now) and not routine
    if seconds is None:
        how_long = ""
    elif seconds >= 120:
        how_long = f" The longest total for one processor was about {seconds / 60:.0f} minutes."
    else:
        how_long = f" The longest total for one processor was {seconds} second(s)."
    summary = (
        f"Windows logged {len(events)} event(s) in {_window(run)} saying the processor's "
        f"speed was limited by the PC's own firmware.{how_long} "
    )
    if slow_now:
        summary += (
            f"During this capture the busy CPU also ran at only about {perf:.0f}% of its "
            "rated speed (median), so the limit is costing performance now. "
        )
    if routine:
        use = _battery_use(run)
        on_battery = (
            f" This laptop ran on battery for {use[0]} of the last {use[1]} entries in its "
            "battery report."
            if use and use[0] * 2 > use[1]
            else ""
        )
        summary += (
            "On a laptop this is usually routine power management: the firmware lowers the "
            "processor's speed on battery, when the battery saver is on, or to keep a thin "
            f"laptop cool and quiet.{on_battery} Nothing else in this run shows the "
            "CPU held back under load, so on its own this is not a fault. It matters only if "
            "the laptop is slow under load while plugged into its own charger."
        )
    elif serious:
        summary += (
            "The BIOS or embedded controller is holding the CPU back - on a laptop usually "
            "because of heat, a weak or third-party charger, or a worn battery; on a desktop "
            "because of a power or temperature limit in the BIOS."
        )
    else:
        summary += (
            "Short limits like this are also logged on healthy PCs, for example around start-up "
            "or when the PC wakes, so on their own they are not a fault. Worth a look only if "
            "the PC also feels slow."
        )
    return [
        Finding(
            code="cpu.firmware_speed_limit",
            category="cpu",
            severity=Severity.WARNING if serious else Severity.INFO,
            title=(
                f"Firmware limited the CPU's speed ({len(events)} event(s))"
                if serious
                else f"Firmware lowered the CPU's speed to save power ({len(events)} event(s))"
                if routine
                else f"Short firmware speed limits on the CPU ({len(events)} event(s))"
            ),
            summary=summary,
            next_checks=(
                [
                    "If the laptop feels slow, plug in its own charger, set Windows to Best "
                    "performance (Settings > System > Power), and run the CPU load test: a CPU "
                    "that holds its base speed under load is fine.",
                    "If it is slow on the charger too: check CPU temperatures, clean the "
                    "vents and update the BIOS.",
                ]
                if routine
                else [
                    "Check CPU temperatures and clean the cooling.",
                    "On a laptop: use the original charger at its full wattage and check "
                    "battery health.",
                    "Update the BIOS and check its power and thermal limit settings.",
                ]
            ),
            evidence={
                "laptop": laptop,
                "count": len(events),
                "first": first,
                "last": last,
                "longest_total_seconds": seconds,
                "cpu_perf_median_pct": round(perf, 1) if perf is not None else None,
            },
            error_codes=["Kernel-Processor-Power-37"],
        )
    ]
