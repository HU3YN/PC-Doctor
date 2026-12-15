"""What a Windows event means, in plain words, and which check reads it.

Used by the dashboard's "Event log" section (events_all.json, an optional
file): each event the analysis already knows gets one plain line, and the
events that fed a finding are marked. Only events the rules read are listed
here, with the meanings the rules themselves use (ids checked in
docs/verified-facts.md); an event that is not listed gets no meaning rather
than a guess.
"""

from __future__ import annotations

import re
from typing import Any

from .rules.events import (
    _STORAGE_EVENTS,
    _WHEA_COMPONENT_BY_ID,
    KERNEL_POWER,
    MEMDIAG,
    PROCESSOR_POWER,
    WER,
    WHEA,
    WHEA_CORRECTED_IDS,
    WHEA_FATAL_IDS,
)
from .stopcodes import STOP_CODES, format_code

_BUGCHECK_IN_TEXT = re.compile(r"bugcheck was:\s*(0x[0-9A-Fa-f]{1,8})", re.IGNORECASE)

# (provider in lower case, id) -> (plain meaning, rule codes that read it)
_KNOWN: dict[tuple[str, int], tuple[str, tuple[str, ...]]] = {
    (KERNEL_POWER.lower(), 41): (
        "The PC restarted without shutting down cleanly: the power was cut, it was "
        "forced off, or it crashed.",
        ("power.unexpected_shutdown", "stability.bluescreen"),
    ),
    (KERNEL_POWER.lower(), 86): (
        "Windows shut the PC down because a temperature sensor hit its critical limit.",
        ("thermal.shutdown",),
    ),
    (WER.lower(), 1001): (
        "The PC restarted after a blue screen.",
        ("stability.bluescreen",),
    ),
    (WER.lower(), 1000): (
        "The PC restarted after a blue screen (no crash dump was saved).",
        ("stability.bluescreen",),
    ),
    (WER.lower(), 1006): (
        "The PC restarted after a blue screen (no crash dump was saved).",
        ("stability.bluescreen",),
    ),
    (WER.lower(), 1019): (
        "Windows named a driver that may be related to a blue screen.",
        ("stability.bluescreen",),
    ),
    (MEMDIAG.lower(), 1101): ("Windows Memory Diagnostic found no errors.", ()),
    (MEMDIAG.lower(), 1201): ("Windows Memory Diagnostic found no errors.", ()),
    (MEMDIAG.lower(), 1102): (
        "Windows Memory Diagnostic found memory errors.",
        ("memory.diagnostic_failed",),
    ),
    (MEMDIAG.lower(), 1202): (
        "Windows Memory Diagnostic found memory errors.",
        ("memory.diagnostic_failed",),
    ),
    (PROCESSOR_POWER.lower(), 37): (
        "The PC's firmware limited the CPU's speed (power or temperature limit).",
        ("cpu.firmware_speed_limit",),
    ),
    ("display", 4101): (
        "The graphics driver stopped responding and Windows restarted it.",
        ("gpu.driver_timeout",),
    ),
}


def _int(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    return value


def describe(provider: Any, event_id: Any, message: Any = "") -> str | None:
    """One plain line for an event the analysis knows, else None."""
    name = str(provider or "").lower()
    number = _int(event_id)
    if number is None:
        return None
    if name == WHEA.lower():
        component = _WHEA_COMPONENT_BY_ID.get(number)
        where = f" ({component})" if component else ""
        if number in WHEA_FATAL_IDS:
            return f"A hardware error the PC could not recover from{where}."
        if number in WHEA_CORRECTED_IDS:
            return f"A hardware error that was corrected{where}: an early warning when it repeats."
        return None
    storage = _STORAGE_EVENTS.get(name, {}).get(number)
    if storage:
        meaning = storage[0]
        return f"Disk or file system: {meaning}."
    known = _KNOWN.get((name, number))
    if not known:
        return None
    text = known[0]
    if name == WER.lower() and number in (1000, 1001, 1006):
        match = _BUGCHECK_IN_TEXT.search(str(message or ""))
        if match:
            code = int(match.group(1), 16)
            entry = STOP_CODES.get(code)
            if entry:
                text += f" Stop code {entry.hex} {entry.name}: {entry.meaning}"
            else:
                text += f" Stop code {format_code(code)}."
    return text


def rule_codes(provider: Any, event_id: Any) -> tuple[str, ...]:
    """The checks that read this kind of event (empty when none does)."""
    name = str(provider or "").lower()
    number = _int(event_id)
    if number is None:
        return ()
    if name == WHEA.lower():
        if number in WHEA_FATAL_IDS:
            return ("hardware.whea_fatal",)
        if number in WHEA_CORRECTED_IDS:
            return ("hardware.whea_corrected",)
        return ()
    if number in _STORAGE_EVENTS.get(name, {}):
        return ("storage.io_errors",)
    known = _KNOWN.get((name, number))
    return known[1] if known else ()
