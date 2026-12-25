"""The health summary: one PC's recent runs turned into a verdict per part.

The rules say what they found; a customer wants to know which part to
replace, which to repair, what to update or change, what is fine and what
was not tested. :func:`build_verdict` answers that from the stored results
of one PC's runs (a check plus any disk, network, memory or CPU test, or a
game capture), without reading any raw file again.

Each fault type maps to a part and an action in ``MAPPINGS`` (a test fails
when a rule has no mapping). The judgement follows a few plain principles:

* "replace" comes only from the part's own report or a PC Doctor test of
  it (SMART health or wear, disk test or memory test errors, Windows Memory
  Diagnostic, CPU calculation errors, battery capacity), never from an
  event-log history or a note alone. A history of errors is "repair":
  something to look at, with steps.
* A note (an "info" finding) never raises more than a low-confidence
  "settings" or "update", and most notes only travel with the part.
* When the newest run that ran a check disagrees with an older one, the
  newest wins: a fixed problem does not linger.
* When a history of errors and a clean test of the same part disagree, the
  verdict says so and lowers its confidence.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from typing import Any

from .rules.memtest import MIN_TESTED_BYTES

GIB = 1024**3

ACTIONS = ("replace", "repair", "update", "settings", "ok", "not_tested")
# Higher is worse; the page colours the headline by the worst one.
ACTION_RANK = {action: len(ACTIONS) - index for index, action in enumerate(ACTIONS)}
CONFIDENCES = ("low", "medium", "high")
CONFIDENCE_RANK = {word: index for index, word in enumerate(CONFIDENCES)}
SEVERITY_RANK = {"critical": 3, "warning": 2, "info": 1}

PARTS = (
    "storage",
    "memory",
    "cpu",
    "cooling",
    "gpu",
    "power_supply",
    "motherboard_bios",
    "battery",
    "network_adapter",
    "windows",
    "startup_software",
    "drivers",
    "display",
)

# A part counts as fine only after a real test of it: Windows' records
# saying nothing about the RAM is not a memory test.
NEEDS_A_TEST = frozenset({"memory", "cpu", "cooling", "network_adapter"})

# The test that would cover a part, in the Test center's words (bench kinds).
SUGGESTED_TEST = {
    "storage": "disk",
    "memory": "memory",
    "cpu": "cpu",
    "cooling": "cpu",
    "network_adapter": "network",
    "gpu": None,
    "power_supply": "check",
    "motherboard_bios": "check",
    "battery": "check",
    "windows": "check",
    "startup_software": "check",
    "drivers": "check",
    "display": "check",
}

NOT_TESTED_TEXT = {
    "storage": "This drive was not tested.",
    "memory": "The memory itself was not tested.",
    "cpu": "The processor was not tested under full load.",
    "cooling": "Temperatures were not measured under load.",
    "network_adapter": "The network connection was not tested.",
    "gpu": "Nothing in these runs tested the graphics card. A game capture reads its "
    "temperatures and load.",
    "power_supply": "Nothing in these runs said anything about the power supply.",
    "motherboard_bios": "Nothing in these runs said anything about the motherboard or BIOS.",
    "battery": "The battery was not read.",
    "windows": "Windows was not checked.",
    "startup_software": "The programs that start with Windows were not read.",
    "drivers": "The drivers were not checked.",
    "display": "The screen settings were not read.",
}

NOT_TESTED_STEP = {
    "disk": "Run the disk test from the Tests page.",
    "memory": "Run the memory test from the Tests page.",
    "cpu": "Run the CPU test from the Tests page, with temperatures.",
    "network": "Run the network test from the Tests page.",
    "check": "Run Check this PC.",
}

# How each run kind is named in "tested_by".
TEST_OF_MODE = {
    "quick": "check",
    "capture": "game_capture",
    "disk_test": "disk_test",
    "network_test": "network_test",
    "memory_test": "memory_test",
    "stress": "cpu_test",
}


# ------------------------------------------------------------------ mapping


@dataclass(frozen=True)
class Mapping:
    """How one fault type reads in the health summary.

    part:       a key of PARTS, or "by_category" (WHEA errors and blue
                screens name the component in the finding's category).
    action:     what a warning or critical finding of this code asks for.
    confidence: (critical, warning) confidence of that action.
    info:       what an "info" finding of this code is: "clean" (a test that
                passed), "note" (worth knowing, no action), "advice" (a
                low-confidence version of ``action``), or "never" (the rule
                never writes one).
    source:     "health" (the part's own report), "test" (a PC Doctor
                test), "history" (the event log), "setup" (how the PC is
                set up), or "measured" (readings during the run).
    passed:     what a passed check of this code says about its part, as a
                phrase for "why" (None: a pass says nothing worth showing).
    quality:    how much a pass is worth: "high" (a test of the part),
                "medium" (the part's own report), "low" (only no news).
    test:       the PC Doctor test this code belongs to, for "tested_by".
    """

    part: str
    action: str
    confidence: tuple[str, str] = ("high", "medium")
    info: str = "never"
    source: str = "setup"
    passed: str | None = None
    quality: str = "low"
    test: str | None = None
    covers: tuple[str, ...] = ()  # parts a pass covers, when not just ``part``


M = Mapping
MAPPINGS: dict[str, Mapping] = {
    # --- battery (battery report)
    "power.battery_wear_fast": M("battery", "settings", ("medium", "medium"), source="health"),
    "power.battery_cycles_high": M("battery", "settings", info="note", source="health"),
    "power.battery_calibration": M("battery", "settings", info="advice", source="health"),
    "power.battery_drain_high": M("battery", "settings", info="advice", source="health"),
    "power.battery_worn": M(
        "battery",
        "replace",
        ("high", "high"),
        info="note",
        source="health",
        passed="the battery still holds most of its design capacity",
        quality="high",
    ),
    # --- PC Doctor disk test
    "storage.slow_disk": M("storage", "repair", info="clean", source="test", test="disk_test"),
    "storage.disk_test_errors": M(
        "storage", "replace", ("high", "high"), info="note", source="test", test="disk_test"
    ),
    # --- event log
    "hardware.whea_fatal": M(
        "by_category",
        "repair",
        ("medium", "medium"),
        source="history",
        passed="no hardware errors in Windows' event log",
        covers=("cpu", "memory", "motherboard_bios"),
    ),
    "hardware.whea_corrected": M(
        "by_category",
        "repair",
        ("medium", "low"),
        source="history",
        passed="no hardware errors in Windows' event log",
        covers=("cpu", "memory", "motherboard_bios"),
    ),
    "power.unexpected_shutdown": M(
        "power_supply",
        "repair",
        ("medium", "low"),
        source="history",
        passed="no sudden power losses in Windows' event log",
    ),
    "stability.bluescreen": M(
        "by_category",
        "repair",
        ("medium", "low"),
        source="history",
        passed="no blue screens in Windows' event log",
        covers=("windows",),
    ),
    "gpu.driver_timeout": M(
        "gpu",
        "update",
        ("medium", "medium"),
        source="history",
        passed="no graphics driver crashes in Windows' event log",
    ),
    "storage.io_errors": M(
        "storage",
        "repair",
        ("high", "medium"),
        source="history",
        passed="no disk errors in Windows' event log",
    ),
    "memory.diagnostic_failed": M(
        "memory",
        "replace",
        ("high", "high"),
        source="test",
        passed="Windows Memory Diagnostic found no errors",
        quality="high",
        test="windows_memory_diagnostic",
    ),
    "cpu.firmware_speed_limit": M(
        "cpu",
        "settings",
        ("medium", "medium"),
        info="note",
        source="history",
        passed="the firmware did not hold the processor back",
    ),
    # --- PC Doctor memory test
    "memory.test_errors": M(
        "memory", "replace", ("high", "high"), info="clean", source="test", test="memory_test"
    ),
    # --- PC Doctor network test
    "network.packet_loss": M(
        "network_adapter",
        "repair",
        ("high", "medium"),
        info="clean",
        source="test",
        test="network_test",
    ),
    "network.high_latency": M(
        "network_adapter",
        "repair",
        ("medium", "medium"),
        source="test",
        test="network_test",
        passed="replies came back quickly and evenly",
        quality="high",
    ),
    "network.weak_wifi": M(
        "network_adapter",
        "repair",
        ("medium", "medium"),
        source="measured",
        test="network_test",
        passed="the Wi-Fi signal was good",
        quality="high",
    ),
    "network.old_adapter_driver": M(
        "network_adapter",
        "update",
        ("medium", "medium"),
        info="advice",
        source="setup",
        test="network_test",
        passed="its driver is recent",
    ),
    # --- game capture
    "performance.stutter": M("windows", "settings", ("low", "low"), source="measured"),
    "performance.long_freezes": M(
        "windows", "settings", ("low", "low"), info="note", source="measured"
    ),
    "performance.composed_presentation": M(
        "display", "settings", ("low", "low"), info="note", source="measured"
    ),
    "performance.gpu_limited": M("gpu", "settings", ("low", "low"), info="note"),
    "performance.cpu_limited": M("cpu", "settings", ("low", "low"), info="note"),
    # --- before the repair
    "safety.bitlocker_on": M(
        "windows", "settings", info="note", passed="drive encryption is not in the way"
    ),
    "safety.windows_not_activated": M(
        "windows",
        "settings",
        ("medium", "medium"),
        info="note",
        passed="Windows is activated",
        quality="medium",
    ),
    "safety.no_restore_point": M("windows", "settings", info="note"),
    # --- startup programs
    "os.many_startup_items": M(
        "startup_software",
        "settings",
        ("medium", "medium"),
        info="advice",
        passed="few programs start with Windows",
        quality="high",
    ),
    "os.startup_from_temp": M(
        "startup_software",
        "settings",
        ("medium", "medium"),
        passed="nothing starts from a Temp folder",
        quality="high",
    ),
    "os.unsigned_startup": M(
        "startup_software",
        "settings",
        info="advice",
        passed="every startup program is signed by its publisher",
        quality="high",
    ),
    "os.startup_missing_file": M(
        "startup_software",
        "settings",
        info="advice",
        passed="no startup entry points at a missing file",
        quality="high",
    ),
    # --- drives (disks.json)
    "storage.disk_unhealthy": M(
        "storage",
        "replace",
        ("high", "medium"),
        source="health",
        passed="the drive reports itself healthy",
        quality="medium",
    ),
    "storage.ssd_worn": M(
        "storage",
        "replace",
        ("high", "medium"),
        source="health",
        passed="its wear is low",
        quality="medium",
    ),
    "storage.drive_hot": M(
        "storage",
        "repair",
        ("medium", "medium"),
        source="measured",
        passed="it runs at a safe temperature",
    ),
    "storage.low_space": M(
        "storage",
        "settings",
        ("high", "high"),
        info="note",
        passed="it has room to spare",
    ),
    "storage.windows_on_hdd": M("storage", "update", info="note"),
    # --- CPU load test
    "cpu.stress_errors": M(
        "cpu", "replace", ("medium", "medium"), info="clean", source="test", test="cpu_test"
    ),
    # --- how the PC is set up
    "memory.single_channel": M(
        "memory", "settings", ("medium", "medium"), info="advice", passed=None
    ),
    "memory.slow_speed": M("memory", "settings", ("medium", "medium"), info="advice"),
    "memory.mixed_modules": M("memory", "settings", ("low", "low"), info="note"),
    "memory.ram_exhausted": M(
        "memory", "settings", ("medium", "low"), info="note", source="measured"
    ),
    "gpu.vram_exhausted": M("gpu", "settings", ("medium", "low"), info="note", source="measured"),
    "driver.gpu_missing": M(
        "drivers",
        "update",
        ("high", "high"),
        passed="a real graphics driver is installed",
        quality="medium",
    ),
    "driver.gpu_old": M(
        "drivers",
        "update",
        ("medium", "medium"),
        info="advice",
        passed="the graphics driver is recent",
        quality="medium",
    ),
    "os.power_saver_plan": M(
        "windows",
        "settings",
        ("high", "high"),
        passed="the power plan does not slow the processor",
        quality="medium",
    ),
    "display.refresh_below_max": M(
        "display",
        "settings",
        ("high", "high"),
        info="note",
        passed="it runs at its full refresh rate",
        quality="medium",
    ),
    "cpu.raptor_lake_bios": M(
        "motherboard_bios",
        "update",
        ("high", "high"),
        passed="the BIOS has no known processor fix missing",
    ),
    "os.windows_10_end_of_support": M(
        "windows",
        "update",
        ("medium", "medium"),
        info="note",
        passed="this Windows still gets security updates",
        quality="medium",
    ),
    "driver.device_problem": M(
        "drivers",
        "update",
        ("medium", "medium"),
        info="advice",
        passed="Device Manager shows no device with a problem",
        quality="medium",
    ),
    "os.no_page_file": M(
        "windows",
        "settings",
        ("high", "high"),
        passed="it has a page file",
        quality="medium",
    ),
    "os.long_uptime": M("windows", "settings", info="note"),
    "os.restart_pending": M("windows", "update", info="note"),
    # --- temperatures
    "thermal.cpu_hot": M(
        "cooling",
        "repair",
        ("high", "medium"),
        source="measured",
        passed="the processor stayed cool enough under load",
        quality="high",
    ),
    "thermal.cpu_throttling": M(
        "cooling",
        "repair",
        ("medium", "medium"),
        source="measured",
        passed="the processor did not slow down from heat",
        quality="high",
    ),
    "thermal.gpu_hot": M(
        "cooling",
        "repair",
        ("high", "medium"),
        source="measured",
        passed="the graphics card stayed cool enough",
        quality="medium",
        covers=("cooling", "gpu"),
    ),
    "thermal.gpu_throttling": M(
        "cooling",
        "repair",
        ("medium", "medium"),
        source="measured",
        passed="the graphics card did not slow down from heat",
        quality="medium",
    ),
    "thermal.shutdown": M(
        "cooling",
        "repair",
        ("high", "high"),
        source="history",
        passed="no shutdowns from heat in Windows' event log",
    ),
}

# The finding's category names the component for WHEA errors and blue screens.
CATEGORY_PART = {
    "cpu": "cpu",
    "memory": "memory",
    "storage": "storage",
    "gpu": "gpu",
    "motherboard": "motherboard_bios",
    "power": "power_supply",
    "driver": "drivers",
    "os": "windows",
    "thermal": "cooling",
    "peripheral": "display",
    "network": "network_adapter",
}

THERMAL_UNDER_LOAD = frozenset({"thermal.cpu_hot", "thermal.cpu_throttling"})
# The graphics card works hard only in a game: a CPU test leaves it idle.
THERMAL_IN_A_GAME = frozenset({"thermal.gpu_hot", "thermal.gpu_throttling"})


# ------------------------------------------------------------------- inputs


def disks_from_json(document: Any) -> list[dict[str, Any]]:
    """The drives of a run (disks.json) in the few fields the summary uses:
    number, name, bus, the drive letters on it and whether Windows is on it.
    Anything not of the expected type is left out."""
    if not isinstance(document, dict):
        return []
    disks = document.get("physical_disks")
    volumes = document.get("volumes")
    letters: dict[int, list[str]] = {}
    system: set[int] = set()
    for volume in volumes if isinstance(volumes, list) else []:
        if not isinstance(volume, dict):
            continue
        number = volume.get("disk_number")
        letter = volume.get("drive_letter")
        if not isinstance(number, int) or isinstance(number, bool):
            continue
        if isinstance(letter, str) and re.fullmatch(r"[A-Za-z]", letter.strip()):
            letters.setdefault(number, []).append(letter.strip().upper())
        if volume.get("is_system") is True:
            system.add(number)
    out: list[dict[str, Any]] = []
    for disk in disks[:32] if isinstance(disks, list) else []:
        if not isinstance(disk, dict):
            continue
        number = disk.get("number")
        number = number if isinstance(number, int) and not isinstance(number, bool) else None
        name = disk.get("name")
        bus = disk.get("bus_type")
        out.append(
            {
                "number": number,
                "name": name.strip()[:120] if isinstance(name, str) and name.strip() else None,
                "bus": bus.strip()[:20] if isinstance(bus, str) else None,
                "letters": sorted(set(letters.get(number, []))) if number is not None else [],
                "system": number in system,
            }
        )
    return out


def _disk_order(disk: dict[str, Any]) -> tuple[int, int]:
    number = disk.get("number")
    return (0, number) if isinstance(number, int) else (1, 0)


def _time(value: Any) -> float:
    if isinstance(value, datetime):
        moment = value if value.tzinfo else value.replace(tzinfo=UTC)
        return moment.timestamp()
    if isinstance(value, str) and value:
        try:
            moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return 0.0
        return (moment if moment.tzinfo else moment.replace(tzinfo=UTC)).timestamp()
    return 0.0


def _text(value: Any) -> str:
    return value.strip() if isinstance(value, str) else ""


# ------------------------------------------------------------------ helpers


def first_sentences(text: str, count: int = 1, limit: int = 320) -> str:
    """The first ``count`` sentences of a rule's summary, cut at ``limit``."""
    parts = re.split(r"(?<=[.!?])\s+(?=[A-Z0-9])", text.strip())
    out = " ".join(parts[:count]).strip()
    if len(out) > limit:
        out = out[: limit - 3].rsplit(" ", 1)[0].rstrip(",;:") + "..."
    return out


def lead(title: str, summary: str) -> str:
    """The finding's title as a sentence, then its summary's first sentence
    unless that only says the title again."""
    first = first_sentences(summary)
    head = title.rstrip(".") + "." if title else ""
    if not head:
        return first
    if not first or first[:12].lower() == title[:12].lower():
        return head
    return f"{head} {first}"


def _join(phrases: list[str]) -> str:
    if not phrases:
        return ""
    body = phrases[0] if len(phrases) == 1 else ", ".join(phrases[:-1]) + " and " + phrases[-1]
    return body[0].upper() + body[1:] + ("" if body.endswith(".") else ".")


def _lower(confidence: str) -> str:
    return CONFIDENCES[max(0, CONFIDENCE_RANK[confidence] - 1)]


@dataclass
class _Problem:
    code: str
    action: str
    confidence: str
    severity: str
    source: str
    finding: dict[str, Any]
    run_id: str
    tested_by: str
    why: str = ""


@dataclass
class _Cover:
    phrase: str
    quality: str
    run_id: str
    tested_by: str
    code: str
    from_finding: bool = False


@dataclass
class _Part:
    key: str
    problems: list[_Problem] = field(default_factory=list)
    covers: list[_Cover] = field(default_factory=list)
    notes: list[tuple[str, str, str, str]] = field(default_factory=list)  # text, code, run, by
    conflicts: list[str] = field(default_factory=list)
    weak: list[str] = field(default_factory=list)  # passive passes on a part needing a test


class _Context:
    """What is known about the PC across the runs: device, drives, adapter."""

    def __init__(self, runs: list[dict[str, Any]]) -> None:
        self.device: dict[str, Any] = {}
        self.disks: list[dict[str, Any]] = []
        self.adapter: str | None = None
        known: dict[str, dict[str, Any]] = {}
        for run in runs:  # oldest first: the newest wins
            device = run.get("device")
            if isinstance(device, dict) and any(device.values()):
                self.device = device
            disks = run.get("disks")
            disks = [d for d in disks if isinstance(d, dict)] if isinstance(disks, list) else []
            twins: dict[str, int] = {}
            for disk in sorted(disks, key=_disk_order):
                # Every drive seen in any run; a newer run's view wins. Two
                # drives of one model in a run are two drives.
                name = str(disk.get("name") or disk.get("number"))
                twins[name] = twins.get(name, 0) + 1
                known[f"{name}#{twins[name]}"] = disk
            facts = run.get("facts") if isinstance(run.get("facts"), dict) else {}
            adapter = facts.get("network_adapter")
            for finding in run.get("findings") or []:
                if (
                    isinstance(finding, dict)
                    and finding.get("code") == "network.old_adapter_driver"
                ):
                    evidence = finding.get("evidence")
                    if isinstance(evidence, dict) and not adapter:
                        adapter = evidence.get("adapter")
            if isinstance(adapter, str) and adapter.strip():
                self.adapter = adapter.strip()[:120]
        self.disks = list(known.values())
        self.laptop = _text(self.device.get("type")).lower() == "laptop"

    # --- storage keys
    def internal_disks(self) -> list[dict[str, Any]]:
        return [d for d in self.disks if (d.get("bus") or "").upper() not in ("USB", "SD", "MMC")]

    def _shared_name(self, disk: dict[str, Any]) -> bool:
        name = disk.get("name")
        return bool(name) and sum(1 for d in self.disks if d.get("name") == name) > 1

    def disk_key(self, disk: dict[str, Any]) -> str:
        if disk.get("letters"):
            return "storage:" + disk["letters"][0]
        if disk.get("name") and not self._shared_name(disk):
            return "storage:" + disk["name"]
        return f"storage:disk{disk.get('number')}"

    def disk_label(self, disk: dict[str, Any]) -> str:
        name = disk.get("name") or "a drive"
        usb = (disk.get("bus") or "").upper() == "USB"
        letters = disk.get("letters") or []
        if letters:
            where = "Drives " if len(letters) > 1 else "Drive "
            where += " and ".join(f"{letter}:" for letter in letters)
            return f"{'USB ' if usb else ''}{where} {name}".replace("USB Drive", "USB drive")
        if self._shared_name(disk):
            name += f" (disk {disk.get('number')})"
        return f"USB drive {name}" if usb else f"Drive {name}"

    def key_for_number(
        self, number: Any, disks: list[dict[str, Any]] | None = None
    ) -> tuple[str, str]:
        # A disk number means a drive in the run that wrote it: Windows can
        # number the drives differently in another run (a USB drive plugged in).
        for disk in disks or self.disks:
            if disk.get("number") == number and number is not None:
                return self.disk_key(disk), self.disk_label(disk)
        return f"storage:disk{number}", f"Disk {number} (not in this PC now)"

    def key_for_name(self, name: str) -> tuple[str, str]:
        found = [d for d in self.disks if name and d.get("name") == name]
        if len(found) > 1:
            # Two drives of the same model: the finding names only the model.
            where = " or ".join(
                f"{d['letters'][0]}:" if d.get("letters") else f"disk {d.get('number')}"
                for d in sorted(found, key=_disk_order)
            )
            return f"storage:{name}", f"One of the {len(found)} {name} drives ({where})"
        for disk in found:
            return self.disk_key(disk), self.disk_label(disk)
        return f"storage:{name or 'unknown'}", f"Drive {name}" if name else "A drive"

    def key_for_letter(self, letter: str, name: str = "") -> tuple[str, str]:
        for disk in self.disks:
            if letter and letter in (disk.get("letters") or []):
                return self.disk_key(disk), self.disk_label(disk)
        label = f"Drive {letter}:" + (f" {name}" if name else "")
        return f"storage:{letter}", label

    def all_storage(self) -> list[tuple[str, str]]:
        disks = self.internal_disks()
        if not disks:
            return [("storage:drives", "Drives")]
        return [(self.disk_key(d), self.disk_label(d)) for d in disks]

    # --- other labels
    def label(self, part: str) -> str:
        device = self.device
        cpu = _text(device.get("cpu"))
        gpu = _text(device.get("gpu"))
        board = _text(device.get("motherboard"))
        system = _text(device.get("system"))
        if part == "memory":
            ram = device.get("ram_gb")
            modules = device.get("ram_modules")
            size = f"{ram} GB" if isinstance(ram, int) and ram else ""
            sticks = (
                f"{modules} module{'s' if modules != 1 else ''}"
                if isinstance(modules, int) and modules
                else ""
            )
            detail = ", ".join(x for x in (size, sticks) if x)
            return "Memory (RAM)" + (f": {detail}" if detail else "")
        if part == "cpu":
            return f"Processor: {cpu}" if cpu else "Processor"
        if part == "cooling":
            return "Cooling: fans, heatsinks and thermal paste"
        if part == "gpu":
            return f"Graphics: {gpu}" if gpu else "Graphics"
        if part == "power_supply":
            return "Charger and power delivery" if self.laptop else "Power supply"
        if part == "motherboard_bios":
            where = system if self.laptop and system else board or system
            return "Motherboard and BIOS" + (f": {where}" if where else "")
        if part == "battery":
            return "Battery"
        if part == "network_adapter":
            return f"Network: {self.adapter}" if self.adapter else "Network connection"
        if part == "windows":
            os_name = _text(device.get("os"))
            return f"Windows: {os_name}" if os_name else "Windows"
        if part == "startup_software":
            return "Programs that start with Windows"
        if part == "drivers":
            return "Drivers"
        if part == "display":
            return "Screen"
        return part


# ----------------------------------------------------------------- reading


def _classify(finding: dict[str, Any], mapping: Mapping) -> str:
    """'problem', 'clean', 'note' or 'advice' for one finding."""
    severity = finding.get("severity")
    if severity in ("critical", "warning"):
        return "problem"
    code = finding.get("code")
    evidence = finding.get("evidence") if isinstance(finding.get("evidence"), dict) else {}
    if mapping.info == "clean":
        if code == "storage.slow_disk":
            # Normal speed, judged: clean. Busy with BitLocker or a kind of
            # drive the test cannot judge: a note.
            if evidence.get("kind") and not evidence.get("slow") and not evidence.get("bitlocker"):
                return "clean"
            return "note"
        if code == "memory.test_errors":
            tested = evidence.get("gb_tested")
            if (evidence.get("errors_total") or 0) == 0 and (
                isinstance(tested, (int, float)) and tested * GIB >= MIN_TESTED_BYTES
            ):
                return "clean"
            return "note"
        return "clean"
    if mapping.info in ("note", "advice"):
        return mapping.info
    return "note"


def _clean_quality(finding: dict[str, Any]) -> str:
    code = finding.get("code")
    evidence = finding.get("evidence") if isinstance(finding.get("evidence"), dict) else {}
    if code == "cpu.stress_errors" and evidence.get("stopped_early"):
        return "medium"
    if code == "memory.test_errors" and not evidence.get("passes_completed"):
        return "medium"
    return "high"


def _storage_targets(
    finding: dict[str, Any], ctx: _Context, run_disks: list[dict[str, Any]] | None = None
) -> list[tuple[str, str]]:
    """The drives a storage finding is about; ``run_disks``: the drives of
    the run it came from."""
    evidence = finding.get("evidence") if isinstance(finding.get("evidence"), dict) else {}
    code = finding.get("code")
    if code in ("storage.slow_disk", "storage.disk_test_errors"):
        return [
            ctx.key_for_letter(
                _text(evidence.get("drive_letter")), _text(evidence.get("disk_name"))
            )
        ]
    if code == "storage.low_space":
        return [ctx.key_for_letter(_text(evidence.get("drive")))]
    if code == "storage.io_errors":
        numbers = evidence.get("disk_numbers")
        if isinstance(numbers, list) and numbers:
            return [ctx.key_for_number(n, run_disks) for n in numbers[:8]]
        return [("storage:unknown", "A drive (Windows did not say which)")]
    if code == "storage.windows_on_hdd" and isinstance(evidence.get("disk_number"), int):
        return [ctx.key_for_number(evidence["disk_number"], run_disks)]
    name = _text(evidence.get("disk"))
    if name:
        return [ctx.key_for_name(name)]
    for disk in ctx.internal_disks():
        if disk.get("system"):
            return [(ctx.disk_key(disk), ctx.disk_label(disk))]
    return [("storage:drives", "Drives")]


def _part_targets(
    finding: dict[str, Any],
    mapping: Mapping,
    ctx: _Context,
    run_disks: list[dict[str, Any]] | None = None,
) -> list[tuple[str, str]]:
    part = mapping.part
    if part == "by_category":
        part = CATEGORY_PART.get(_text(finding.get("category")), "motherboard_bios")
    if part == "storage":
        return _storage_targets(finding, ctx, run_disks)
    return [(part, ctx.label(part))]


def _disk_test_scope(run: dict[str, Any]) -> str:
    for finding in run.get("findings") or []:
        if isinstance(finding, dict) and finding.get("code") in (
            "storage.slow_disk",
            "storage.disk_test_errors",
        ):
            evidence = finding.get("evidence") or {}
            letter = _text(evidence.get("drive_letter")) if isinstance(evidence, dict) else ""
            if letter:
                return letter.upper()
    facts = run.get("facts") if isinstance(run.get("facts"), dict) else {}
    return _text(facts.get("disk_test_drive")).upper() or "*"


def _statuses(run: dict[str, Any]) -> dict[str, str]:
    """code -> "found" / "passed" for the checks this run made."""
    out: dict[str, str] = {}
    for check in run.get("checks") or []:
        if isinstance(check, dict) and check.get("status") in ("found", "passed"):
            out[str(check.get("code"))] = str(check["status"])
    for finding in run.get("findings") or []:
        if isinstance(finding, dict) and finding.get("code"):
            out[str(finding["code"])] = "found"
    return out


def _run_disks(run: dict[str, Any]) -> list[dict[str, Any]]:
    disks = run.get("disks")
    return [d for d in disks if isinstance(d, dict)] if isinstance(disks, list) else []


def _run_storage_keys(run: dict[str, Any], ctx: _Context) -> list[str]:
    # Every drive the run read, USB ones too: a newer check of a USB drive
    # replaces an older finding about it. Only internal drives are listed.
    return [ctx.disk_key(d) for d in _run_disks(run)]


def _scopes(run: dict[str, Any], code: str, ctx: _Context) -> set[str]:
    """What a run's check of ``code`` looked at: "*" (the whole PC), or the
    drives (part keys) for the drive checks and the disk test."""
    mapping = MAPPINGS.get(code)
    if mapping is None or mapping.part != "storage":
        return {"*"}
    keys = {
        key
        for finding in run.get("findings") or []
        if isinstance(finding, dict) and finding.get("code") == code
        for key, _ in _storage_targets(finding, ctx, _run_disks(run))
    }
    if mapping.test == "disk_test":
        letter = _disk_test_scope(run)
        if not keys and letter != "*":
            keys = {ctx.key_for_letter(letter)[0]}
        return keys or {"*"}
    return keys | set(_run_storage_keys(run, ctx)) or {"*"}


def _loaded(code: str, mode: str) -> bool:
    """Whether a run of ``mode`` put the load on that a temperature check
    of ``code`` needs (every other check: always)."""
    if code in THERMAL_UNDER_LOAD:
        return mode in ("stress", "capture")
    if code in THERMAL_IN_A_GAME:
        return mode == "capture"
    return True


def _tested_by(code: str, mode: str) -> str:
    mapping = MAPPINGS.get(code)
    if mapping and mapping.test:
        return mapping.test
    if code in THERMAL_UNDER_LOAD or code.startswith(("thermal.", "performance.")):
        return TEST_OF_MODE.get(mode, "check")
    return "check"


# -------------------------------------------------------------- the verdict


def build_verdict(runs: Iterable[dict[str, Any]]) -> dict[str, Any]:
    """The health summary of one PC from its recent runs.

    Each run is a dict: ``id``, ``mode`` ("quick", "disk_test", ...),
    ``started_at`` (ISO time or datetime), ``findings`` and ``checks`` (as
    the analysis stores them), ``device``, and optionally ``disks`` (from
    :func:`disks_from_json`) and ``facts`` (``network_adapter``: the tested
    adapter's name; ``disk_test_drive``: the drive letter a disk test used).
    """
    ordered = sorted(
        (r for r in runs if isinstance(r, dict)), key=lambda r: _time(r.get("started_at"))
    )
    ctx = _Context(ordered)
    parts: dict[str, _Part] = {}
    labels: dict[str, str] = {}

    def part(key: str, label: str) -> _Part:
        labels.setdefault(key, label)
        return parts.setdefault(key, _Part(key))

    # The newest run that ran a check decides it: per drive for the drive
    # checks and the disk test, so a test of D: does not undo one of C:.
    # A temperature check passed with the PC idle does not undo one made
    # under load: a hot CPU in the CPU test stays after a later quick check.
    scopes = [{code: _scopes(run, code, ctx) for code in _statuses(run)} for run in ordered]
    newest: dict[tuple[str, str], int] = {}
    for index, run_scopes in enumerate(scopes):
        statuses = _statuses(ordered[index])
        mode = str(ordered[index].get("mode") or "")
        for code, keys in run_scopes.items():
            idle_pass = statuses[code] == "passed" and not _loaded(code, mode)
            for key in keys:
                before = newest.get((code, key))
                if (
                    idle_pass
                    and before is not None
                    and _loaded(code, str(ordered[before].get("mode") or ""))
                ):
                    continue
                newest[(code, key)] = index

    for index, run in enumerate(ordered):
        run_id = str(run.get("id") or "")
        mode = str(run.get("mode") or "")
        for code, status in _statuses(run).items():
            mapping = MAPPINGS.get(code)
            if mapping is None:
                continue
            current = {key for key in scopes[index][code] if newest[(code, key)] == index}
            if not current:
                continue  # a newer run ran this check again
            by = _tested_by(code, mode)
            if status == "passed":
                _add_pass(code, mapping, mode, run_id, by, ctx, part, current)
                continue
            for finding in run.get("findings") or []:
                if isinstance(finding, dict) and finding.get("code") == code:
                    _add_finding(finding, mapping, run_id, by, ctx, part, current, _run_disks(run))

    # Every part a PC has, so "not tested" is said out loud.
    expected = [p for p in PARTS if p != "storage" and (p != "battery" or ctx.laptop)]
    for key in expected:
        part(key, ctx.label(key))
    for key, label in ctx.all_storage():
        part(key, label)

    _cross_checks(parts, labels)
    built = [_finish(p, labels[p.key]) for p in parts.values()]
    built.sort(
        key=lambda p: (
            -ACTION_RANK[p["action"]],
            -p.pop("_severity"),
            -CONFIDENCE_RANK[p["confidence"]],
            p["label"].lower(),
        )
    )
    return _overall(built)


def _add_pass(
    code: str,
    mapping: Mapping,
    mode: str,
    run_id: str,
    by: str,
    ctx: _Context,
    part: Callable[[str, str], _Part],
    current: set[str],
) -> None:
    if mapping.test == "disk_test":
        return  # the disk test's verdict comes with its findings (slow_disk)
    if code in THERMAL_UNDER_LOAD and mode not in ("stress", "capture"):
        return
    if code in THERMAL_IN_A_GAME and mode != "capture":
        return
    if mapping.passed is None:
        return
    targets = mapping.covers or (mapping.part,)
    for target in targets:
        if target != "storage":
            keys = [(target, ctx.label(target))]
        elif "*" in current:
            keys = ctx.all_storage()
        else:
            keys = [(k, lab) for k, lab in ctx.all_storage() if k in current]
        quality = mapping.quality
        if code in THERMAL_UNDER_LOAD and mode == "stress":
            quality = "high"
        for key, label in keys:
            entry = part(key, label)
            cover = _Cover(mapping.passed, quality, run_id, by, code)
            if target in NEEDS_A_TEST and quality == "low":
                entry.weak.append(mapping.passed)
                continue
            entry.covers.append(cover)


def _add_finding(
    finding: dict[str, Any],
    mapping: Mapping,
    run_id: str,
    by: str,
    ctx: _Context,
    part: Callable[[str, str], _Part],
    current: set[str],
    run_disks: list[dict[str, Any]] | None = None,
) -> None:
    kind = _classify(finding, mapping)
    severity = str(finding.get("severity") or "info")
    code = str(finding.get("code"))
    title = _text(finding.get("title"))
    evidence = finding.get("evidence") if isinstance(finding.get("evidence"), dict) else {}
    for key, label in _part_targets(finding, mapping, ctx, run_disks):
        if "*" not in current and key not in current:
            continue  # a newer run checked this drive again
        entry = part(key, label)
        if kind == "clean":
            entry.covers.append(_Cover(title, _clean_quality(finding), run_id, by, code, True))
            if code == "cpu.stress_errors" and evidence.get("kind") == "power":
                psu = part("power_supply", ctx.label("power_supply"))
                psu.covers.append(_Cover(title, "medium", run_id, by, code, True))
            continue
        if kind == "note":
            entry.notes.append((title, code, run_id, by))
            continue
        action = mapping.action
        if kind == "advice":
            # A note never asks for more than a low-confidence setting or update.
            action = action if action in ("settings", "update") else "settings"
            confidence = "low"
        else:
            confidence = mapping.confidence[0 if severity == "critical" else 1]
        source = mapping.source
        why = lead(title, _text(finding.get("summary")))
        if code == "storage.io_errors":
            action, confidence, why = _io_errors(finding, action, confidence, why, key, label)
        elif code == "stability.bluescreen" and key == "drivers":
            action = "update"
        elif code == "network.packet_loss" and evidence.get("where") == "internet":
            confidence = "low"
            why += (
                " The pings were lost beyond the router: the modem, the line or the internet "
                "provider, more likely than this PC."
            )
        elif code == "network.high_latency" and evidence.get("where") == "internet":
            confidence = "low"
        elif code == "cpu.stress_errors":
            why += (
                " That is the processor or its settings (an overclock or undervolt), or the "
                "memory or power behind it."
            )
        elif code == "memory.test_errors":
            why += (
                " That is a memory stick or slot, or memory settings this PC cannot run (XMP/EXPO)."
            )
        entry.problems.append(
            _Problem(code, action, confidence, severity, source, finding, run_id, by, why)
        )


def _io_errors(
    finding: dict[str, Any], action: str, confidence: str, why: str, key: str, label: str
) -> tuple[str, str, str]:
    evidence = finding.get("evidence") if isinstance(finding.get("evidence"), dict) else {}
    age = evidence.get("newest_age_days")
    if isinstance(age, int) and age >= 1:
        why += f" The newest is {age} day{'s' if age != 1 else ''} old."
    if evidence.get("absent_only") and key.startswith("storage:disk"):
        why += (
            f" They are about {label.split(' (')[0]}, which is not in this PC now (often a "
            "USB drive or card reader that was unplugged)."
        )
        confidence = "low"
    elif evidence.get("removable_only"):
        why += " They are about a USB drive or memory card, not a drive inside the PC."
        confidence = "low"
    return action, confidence, why


def _cross_checks(parts: dict[str, _Part], labels: dict[str, str]) -> None:
    """Say so when two kinds of evidence about one part disagree: a history
    of errors or one test against a clean test, or a drive's own failure
    report against a clean disk test."""
    clean_disk_tests = [
        key
        for key, p in parts.items()
        for c in p.covers
        if key.startswith("storage:") and c.tested_by == "disk_test" and c.quality == "high"
    ]
    for key, entry in parts.items():
        # A clean test only disagrees when it is another test: the network
        # test's passed Wi-Fi check does not contradict its own lost pings.
        found = {p.code for p in entry.problems}
        by = {p.tested_by for p in entry.problems}
        tests = [
            c
            for c in entry.covers
            if c.quality == "high" and c.tested_by not in ("check", *by) and c.code not in found
        ]
        names = " and the ".join(sorted({_test_name(c.tested_by) for c in tests}))
        history = [p for p in entry.problems if p.source == "history"]
        tested = [p for p in entry.problems if p.source == "test"]
        health = [p for p in entry.problems if p.source == "health"]
        if tests and history:
            entry.conflicts.append(
                f"But the {names} ran clean, so the errors may be old or come from something else."
            )
            for problem in history:
                problem.confidence = _lower(problem.confidence)
        if tests and tested:
            entry.conflicts.append(
                f"But the {names} ran clean: run the tests again to be sure which is right."
            )
            for problem in tested:
                problem.confidence = _lower(problem.confidence)
        if tests and health:
            entry.conflicts.append(
                f"The {names} ran clean, but a part that reports itself failing can stop "
                "without warning."
            )
        if not tests and history and key.startswith("storage:"):
            others = sorted({labels[k] for k in clean_disk_tests if k != key})
            if others:
                tested_names = " and ".join(o.replace("Drive ", "", 1) for o in others)
                sentence = f"The disk test of {tested_names} ran clean"
                if key == "storage:unknown":
                    entry.conflicts.append(sentence + ".")
                else:
                    entry.conflicts.append(sentence + "; these errors are not about that drive.")


def _test_name(tested_by: str) -> str:
    return {
        "disk_test": "disk test",
        "memory_test": "memory test",
        "cpu_test": "CPU test",
        "network_test": "network test",
        "game_capture": "game capture",
        "windows_memory_diagnostic": "Windows Memory Diagnostic",
    }.get(tested_by, "check")


def _dedupe(items: Iterable[str]) -> list[str]:
    seen: set[str] = set()
    out = []
    for item in items:
        if item and item not in seen:
            seen.add(item)
            out.append(item)
    return out


def _finish(entry: _Part, label: str) -> dict[str, Any]:
    kind = entry.key.split(":", 1)[0]
    suggested = SUGGESTED_TEST.get(kind)
    out: dict[str, Any] = {
        "part": entry.key,
        "label": label,
        "action": "not_tested",
        "confidence": "low",
        "why": "",
        "steps": [],
        "finding_codes": [],
        "run_ids": [],
        "tested_by": [],
        "notes": _dedupe(n[0] for n in entry.notes),
        "suggested_test": None,
        "_severity": 0,
    }
    problems = sorted(
        entry.problems,
        key=lambda p: (
            -ACTION_RANK[p.action],
            -SEVERITY_RANK.get(p.severity, 1),
            -CONFIDENCE_RANK[p.confidence],
        ),
    )
    if problems:
        top = problems[0]
        worst = [p for p in problems if p.action == top.action]
        why = top.why
        more = _dedupe(_text(p.finding.get("title")) for p in problems[1:])
        more = [m for m in more if m != _text(top.finding.get("title"))]
        if more:
            why += " Also: " + "; ".join(more[:2]) + "."
        if entry.conflicts:
            why += " " + " ".join(entry.conflicts)
        steps: list[str] = []
        for problem in problems:
            steps += [s for s in problem.finding.get("next_checks") or [] if isinstance(s, str)]
        out.update(
            action=top.action,
            confidence=max((p.confidence for p in worst), key=CONFIDENCE_RANK.__getitem__),
            why=why.strip(),
            steps=_dedupe(steps)[:6],
            _severity=SEVERITY_RANK.get(top.severity, 1),
        )
    elif entry.covers:
        best = max((c.quality for c in entry.covers), key=CONFIDENCE_RANK.__getitem__)
        phrases = _dedupe(
            c.phrase for c in sorted(entry.covers, key=lambda c: -CONFIDENCE_RANK[c.quality])
        )
        out.update(action="ok", confidence=best, why=_join(phrases[:4]))
        if kind in NEEDS_A_TEST and best == "low":
            out.update(action="not_tested", confidence="low")
    elif out["notes"] and kind not in NEEDS_A_TEST and kind != "storage":
        # Only notes, such as a battery that has lost a little of its
        # capacity: the part was read and needs nothing, so it is not
        # "not tested". A drive or a part that needs a test still is.
        out.update(action="ok", confidence="low", why=_join(out["notes"][:2]))
    if out["action"] == "not_tested":
        out["why"] = NOT_TESTED_TEXT.get(kind, "Not tested.")
        if entry.weak or entry.covers:
            seen = _join(_dedupe(entry.weak + [c.phrase for c in entry.covers])[:2])
            out["why"] += " So far: " + seen[0].lower() + seen[1:]
        out["suggested_test"] = suggested
        if suggested:
            out["steps"] = [NOT_TESTED_STEP[suggested]]
    # Only codes with a finding on the run page (a passed check has none).
    out["finding_codes"] = _dedupe(
        [p.code for p in problems]
        + [n[1] for n in entry.notes]
        + [c.code for c in entry.covers if c.from_finding]
    )
    out["checks_passed"] = _dedupe(c.code for c in entry.covers if not c.from_finding)
    out["run_ids"] = _dedupe(
        [p.run_id for p in problems]
        + [c.run_id for c in entry.covers]
        + [n[2] for n in entry.notes]
    )
    out["tested_by"] = sorted(
        set(
            [p.tested_by for p in problems]
            + [c.tested_by for c in entry.covers]
            + [n[3] for n in entry.notes]
        )
    )
    return out


def _short(label: str) -> str:
    """The part's name for the headline: "the battery", "drive C:"."""
    if label.startswith("Drive"):
        return "d" + label[1:]
    if label.startswith(("USB drive", "Disk ")):
        return label
    if label.startswith(("A ", "One of ")):
        return label[0].lower() + label[1:]  # "a drive (Windows did not say which)"
    head = label.split(":", 1)[0]
    if head == "Windows":
        return head  # a name: not "the windows"
    return "the " + head[0].lower() + head[1:]


def _overall(parts: list[dict[str, Any]]) -> dict[str, Any]:
    counts = {action: 0 for action in ACTIONS}
    for entry in parts:
        counts[entry["action"]] += 1
    worst = max((p["action"] for p in parts), key=ACTION_RANK.__getitem__, default="not_tested")

    def names(action: str) -> str:
        chosen = [_short(p["label"]) for p in parts if p["action"] == action]
        if len(chosen) > 3:
            return ", ".join(chosen[:3]) + f" and {len(chosen) - 3} more"
        return chosen[0] if len(chosen) == 1 else ", ".join(chosen[:-1]) + " and " + chosen[-1]

    def plural(n: int, one: str, many: str) -> str:
        return f"{n} {one if n == 1 else many}"

    replace, repair = counts["replace"], counts["repair"]
    fixes = counts["update"] + counts["settings"]
    if replace:
        sure = any(p["action"] == "replace" and p["confidence"] == "high" for p in parts)
        verb = (
            ("likely needs" if replace == 1 else "likely need")
            if sure
            else ("may need" if replace == 1 else "may need")
        )
        headline = f"{plural(replace, 'part', 'parts')} {verb} replacing: {names('replace')}"
    elif repair:
        headline = (
            f"{plural(repair, 'part needs', 'parts need')} a repair or a closer look: "
            + names("repair")
        )
    elif fixes:
        headline = f"No broken parts found. {plural(fixes, 'thing', 'things')} to update or change"
    elif counts["ok"]:
        headline = "No problems found in the parts that were tested"
    else:
        headline = "Nothing could be checked yet"

    bits = []
    if replace and repair:
        bits.append(
            f"Also {plural(repair, 'part', 'parts')} to repair or look at: {names('repair')}."
        )
    if (replace or repair) and fixes:
        bits.append(f"{plural(fixes, 'thing', 'things')} to update or change.")
    if counts["ok"]:
        bits.append(f"{plural(counts['ok'], 'part', 'parts')} tested fine.")
    if counts["not_tested"]:
        bits.append(f"Not tested: {names('not_tested')}.")
    summary = " ".join(bits)
    return {
        "headline": headline,
        "summary": summary,
        "worst_action": worst,
        "counts": counts,
        "parts": parts,
    }
