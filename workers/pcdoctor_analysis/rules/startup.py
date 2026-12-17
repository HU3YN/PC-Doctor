"""Rules about what starts with Windows, for the "my PC is slow" job.

The collector (PCDoctorStartup.psm1, collector 1.0.9) writes specs.json
``startup`` (docs/run-format.md): the Run and RunOnce keys, the Startup
folders, scheduled tasks that run at sign-in or start-up, and running
Automatic services that are not Microsoft's. Each item has its name, where it
starts from, whether it is on, the program's file name only, the kind of
folder it is in, its publisher and whether it is signed.

Nothing here calls a program bad. These rules point at items "worth a look"
and say why; the technician decides. :func:`look_reasons` is also what the
run page shows beside each item (api/pcdoctor_api/routers/runs.py).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

# The collector keeps at most 150 items; a little room for a hand-made file.
MAX_ITEMS = 200
SOURCES = frozenset({"run", "run_once", "startup_folder", "task", "service"})
# What runs when someone signs in (services start before that).
SIGN_IN_SOURCES = frozenset({"run", "run_once", "startup_folder", "task"})
FOLDERS = frozenset(
    {"temp", "windows", "program_files", "programdata", "appdata", "user_folder", "other"}
)
SOURCE_NAMES = {
    "run": "Run key",
    "run_once": "RunOnce key (runs once)",
    "startup_folder": "Startup folder",
    "task": "Scheduled task",
    "service": "Service",
}


@dataclass(frozen=True)
class Helper:
    """A kind of program that commonly starts with Windows without needing to."""

    label: str
    files: tuple[str, ...]  # program file names, lower case
    names: tuple[str, ...]  # start of the item's name, lower case
    why: str


# A short, cautious list: programs that work the same when opened by hand, so
# starting them with Windows only costs start-up time and memory. Nothing that
# keeps the PC safe or a device working is on it.
HELPERS: tuple[Helper, ...] = (
    Helper(
        "game store",
        (
            "steam.exe",
            "epicgameslauncher.exe",
            "battle.net.exe",
            "galaxyclient.exe",
            "eadesktop.exe",
            "origin.exe",
            "upc.exe",
        ),
        ("steam", "epicgameslauncher", "battle.net", "goggalaxy", "eadesktop", "ubisoft"),
        "a game store that sits in the background from sign-in; games and the store "
        "start fine when opened by hand",
    ),
    Helper(
        "chat or music app",
        ("spotify.exe", "discord.exe", "skype.exe"),
        ("spotify", "discord", "skype"),
        "opens with Windows to sit in the background; it works the same when opened by hand",
    ),
    Helper(
        "browser pre-launch",
        (),
        ("microsoftedgeautolaunch",),
        "starts Edge in the background at sign-in so it opens faster, and holds memory "
        "even when Edge is not used",
    ),
    Helper(
        "device helper",
        ("ituneshelper.exe",),
        ("ituneshelper",),
        "only opens iTunes when an iPhone or iPod is plugged in",
    ),
    Helper(
        "tray helper",
        ("acrotray.exe",),
        ("acrobat assistant", "acrotray"),
        "a tray helper for Acrobat's PDF printer; Acrobat works without it starting with Windows",
    ),
    Helper(
        "update checker",
        ("jusched.exe",),
        ("sunjavaupdatesched",),
        "checks for Java updates in the background; if nothing on the PC still needs "
        "Java, removing Java is better, and if something does, keep Java up to date",
    ),
    Helper(
        "download program",
        ("utorrent.exe", "bittorrent.exe", "qbittorrent.exe"),
        ("utorrent", "bittorrent", "qbittorrent"),
        "a download program that can use the connection and the disk in the background "
        "from sign-in",
    ),
)


@dataclass(frozen=True)
class Item:
    name: str | None
    source: str
    enabled: bool | None
    file: str | None
    folder: str
    found: bool | None
    signature: str | None
    publisher: str | None
    microsoft: bool

    @property
    def label(self) -> str:
        """What to call it in a sentence: its name, else its file name."""
        return self.name or self.file or "an unnamed item"

    @property
    def on(self) -> bool:
        """On unless Windows says it is off (no StartupApproved value means on)."""
        return self.enabled is not False


def _text(value: Any, limit: int = 120) -> str | None:
    if not isinstance(value, str):
        return None
    value = value.strip()
    return value[:limit] if value else None


def _flag(value: Any) -> bool | None:
    return value if isinstance(value, bool) else None


def item_from(entry: Any) -> Item | None:
    """One startup item from specs.json, every field checked; None when it is
    not an object or its source is unknown."""
    if not isinstance(entry, dict):
        return None
    # Text only: a list or object in these fields cannot be looked up in a set.
    source = entry.get("source")
    if not isinstance(source, str) or source not in SOURCES:
        return None
    folder = entry.get("folder")
    folder = folder if isinstance(folder, str) else None
    signature = entry.get("signature")
    signature = signature if isinstance(signature, str) else None
    return Item(
        name=_text(entry.get("name")),
        source=source,
        enabled=_flag(entry.get("enabled")),
        file=_text(entry.get("file")),
        folder=folder if folder in FOLDERS else "unknown",
        found=_flag(entry.get("found")),
        signature=signature if signature in ("valid", "none", "invalid") else None,
        publisher=_text(entry.get("publisher"), 64),
        microsoft=entry.get("microsoft") is True,
    )


def startup_items(run: RunData) -> list[Item] | None:
    """The startup items, or None when the run has no startup reading (older
    collectors, or the reading failed and listed nothing)."""
    startup = run.specs.get("startup") if run.specs else None
    if not isinstance(startup, dict):
        return None
    entries = startup.get("items")
    if not isinstance(entries, list):
        return None
    items = [item for item in map(item_from, entries[:MAX_ITEMS]) if item is not None]
    if not items and startup.get("error"):
        return None
    return items


def helper_for(item: Item) -> Helper | None:
    """The kind of commonly unneeded helper this item is, if any."""
    file = (item.file or "").casefold()
    name = (item.name or "").casefold()
    for helper in HELPERS:
        if file and file in helper.files:
            return helper
        if name and any(name.startswith(prefix) for prefix in helper.names):
            return helper
    return None


def look_reasons(item: Item) -> list[str]:
    """Why an item is worth a look, in short plain words (empty when none)."""
    reasons: list[str] = []
    if item.folder == "temp":
        reasons.append("Starts from a Temp folder, where installed programs do not live")
    elif item.folder == "user_folder":
        reasons.append("Starts from a user's own folder (such as Downloads), not an install folder")
    if item.found is False:
        reasons.append("The file it starts is not there any more")
    if item.signature == "none":
        reasons.append("Not signed by its publisher")
    elif item.signature == "invalid":
        reasons.append("Its signature does not check out")
    helper = helper_for(item)
    if helper is not None:
        reasons.append(f"Often not needed at start-up: {helper.why}")
    return reasons


def _names(items: list[Item], limit: int = 8) -> str:
    labels = []
    for item in items:
        label = item.label
        if item.file and item.file != item.name:
            label = f"{label} ({item.file})"
        if label not in labels:
            labels.append(label)
    shown = ", ".join(labels[:limit])
    more = len(labels) - limit
    return f"{shown} and {more} more" if more > 0 else shown


TURN_OFF = (
    "To stop one starting with Windows: Task Manager (Ctrl+Shift+Esc) > Startup apps, "
    "select it and choose Disable. It stays installed and still opens by hand; Enable "
    "puts it back."
)


@rule(
    "os.many_startup_items",
    "os",
    "Programs starting with Windows",
    "Many programs start when someone signs in (15 or more that are on, not counting "
    "Windows' own), which makes start-up slow and holds memory (a note); names the ones "
    "that are commonly not needed at start-up.",
    "the startup list from the collector (collector 1.0.9)",
)
def many_startup_items(run: RunData, t: Thresholds) -> list[Finding] | None:
    items = startup_items(run)
    if items is None:
        return None
    sign_in = [i for i in items if i.source in SIGN_IN_SOURCES and i.folder != "windows"]
    on = [i for i in sign_in if i.on]
    if len(on) < t.startup_items_note:
        return []
    helpers = [i for i in on if helper_for(i) is not None]
    services = [i for i in items if i.source == "service"]
    summary = (
        f"{len(on)} programs start when someone signs in to Windows (not counting Windows' "
        "own). Each one adds to the wait before the PC is usable and most stay in memory "
        "afterwards, so a long list is a common reason for a PC that is slow to start and "
        "slow for the first minutes."
    )
    if helpers:
        summary += (
            f" Commonly not needed at start-up: {_names(helpers)}. They work the same "
            "when opened by hand."
        )
    if services:
        summary += (
            f" Also {len(services)} services from other publishers than Microsoft run "
            "all the time; those are usually drivers' and security software's, so leave "
            "them unless one is clearly left over."
        )
    return [
        Finding(
            code="os.many_startup_items",
            category="os",
            severity=Severity.INFO,
            title=f"{len(on)} programs start with Windows",
            summary=summary,
            next_checks=[
                TURN_OFF,
                "Ask the owner which ones they use every day before turning anything off; "
                "keep security software, cloud backup and the touchpad, audio and "
                "graphics helpers.",
                "Uninstall programs nobody uses any more instead of only stopping them.",
            ],
            evidence={
                "sign_in_items_on": len(on),
                "sign_in_items_off": len(sign_in) - len(on),
                "services": len(services),
                "commonly_not_needed": [i.label for i in helpers][:10],
            },
        )
    ]


@rule(
    "os.startup_from_temp",
    "os",
    "Startup programs in a Temp folder",
    "Something that is on starts with Windows from a Temp folder, where installed "
    "programs do not live: worth a look (a warning). RunOnce entries are left out, since "
    "installers use them to finish after a restart.",
    "the startup list from the collector (collector 1.0.9)",
)
def startup_from_temp(run: RunData, t: Thresholds) -> list[Finding] | None:
    items = startup_items(run)
    if items is None:
        return None
    # A Temp entry whose file is gone cannot run: os.startup_missing_file
    # reports it as a harmless leftover, so it is not also a warning here.
    found = [
        i
        for i in items
        if i.folder == "temp" and i.on and i.source != "run_once" and i.found is not False
    ]
    if not found:
        return []
    return [
        Finding(
            code="os.startup_from_temp",
            category="os",
            severity=Severity.WARNING,
            title=(
                "A startup program runs from a Temp folder"
                if len(found) == 1
                else f"{len(found)} startup programs run from a Temp folder"
            ),
            summary=(
                f"{_names(found)} starts with Windows from a Temp folder. Programs that "
                "are installed properly do not run from there at every start: it is often "
                "left over from an installer that did not finish, and it is also a place "
                "unwanted software likes to use. Worth a look; it is not proof of anything "
                "on its own."
                if len(found) == 1
                else f"These start with Windows from a Temp folder: {_names(found)}. "
                "Programs that are installed properly do not run from there at every "
                "start: they are often left over from installers that did not finish, and "
                "it is also a place unwanted software likes to use. Worth a look; it is "
                "not proof of anything on its own."
            ),
            next_checks=[
                "Look it up in Task Manager > Startup apps (right-click > Open file "
                "location) and check what installed it and when.",
                "Scan the PC with Windows Security (a full scan) or another trusted "
                "scanner before removing anything.",
                "If it is left over from an installer, disable it, then run the installer "
                "again or remove the program properly.",
            ],
            evidence={
                "items": [i.label for i in found][:10],
                "sources": sorted({i.source for i in found}),
                "unsigned": sum(1 for i in found if i.signature in ("none", "invalid")),
            },
        )
    ]


@rule(
    "os.unsigned_startup",
    "os",
    "Unsigned startup programs",
    "Something that is on starts with Windows from a program file with no valid "
    "signature from its publisher: worth a look, often a small tool or a script (a note).",
    "the startup list from the collector (collector 1.0.9)",
)
def unsigned_startup(run: RunData, t: Thresholds) -> list[Finding] | None:
    items = startup_items(run)
    if items is None:
        return None
    if not any(i.signature is not None for i in items):
        # No signature was checked at all: nothing to judge.
        return None
    found = [i for i in items if i.on and i.signature in ("none", "invalid")]
    if not found:
        return []
    invalid = [i for i in found if i.signature == "invalid"]
    summary = (
        f"{len(found)} startup item(s) {'runs' if len(found) == 1 else 'run'} a file that is "
        f"not signed by its publisher: {_names(found)}. Most programs from known publishers "
        "are signed, so an unsigned one is worth a look. Plenty are harmless (small free "
        "tools, scripts, older drivers' helpers), so this is not a fault on its own."
    )
    if invalid:
        summary += (
            f" The signature of {_names(invalid, 4)} does not check out: the file was "
            "changed after it was signed, or the signer is not trusted on this PC."
        )
    return [
        Finding(
            code="os.unsigned_startup",
            category="os",
            severity=Severity.INFO,
            title=(
                "A startup program is not signed"
                if len(found) == 1
                else f"{len(found)} startup programs are not signed"
            ),
            summary=summary,
            next_checks=[
                "Check that each one is something the owner installed and still uses.",
                "If one is unknown, scan the PC with Windows Security (a full scan) "
                "before turning it off or removing it.",
                TURN_OFF,
            ],
            evidence={
                "items": [i.label for i in found][:10],
                "invalid_signature": [i.label for i in invalid][:10],
            },
        )
    ]


@rule(
    "os.startup_missing_file",
    "os",
    "Startup entries for missing files",
    "Something that is on starts with Windows from a file that is no longer there: a "
    "leftover of an uninstalled program, which can show an error at sign-in (a note).",
    "the startup list from the collector (collector 1.0.9)",
)
def startup_missing_file(run: RunData, t: Thresholds) -> list[Finding] | None:
    items = startup_items(run)
    if items is None:
        return None
    found = [i for i in items if i.on and i.found is False and i.source != "service"]
    if not found:
        return []
    return [
        Finding(
            code="os.startup_missing_file",
            category="os",
            severity=Severity.INFO,
            title=(
                "A startup entry points at a missing file"
                if len(found) == 1
                else f"{len(found)} startup entries point at missing files"
            ),
            summary=(
                f"Windows tries to start {_names(found)} at sign-in, but the file is not "
                "there any more. It is usually left over from a program that was removed "
                "or moved. It does no harm beyond a failed start, but it can show an error "
                "box at sign-in, and it means the program may not be working as the owner "
                "expects."
            ),
            next_checks=[
                "If the program is still wanted, reinstall it; otherwise disable the entry "
                "in Task Manager > Startup apps (or delete the scheduled task in Task "
                "Scheduler).",
            ],
            evidence={
                "items": [i.label for i in found][:10],
                "sources": sorted({i.source for i in found}),
            },
        )
    ]
