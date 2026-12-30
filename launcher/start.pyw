"""Starts PC Doctor (PCDoctor-App.ps1, the one-window diagnosis) with no console window.

Run by pythonw.exe from "PC Doctor.cmd" and the PC Doctor shortcuts.
pythonw has no console, and CREATE_NO_WINDOW keeps PowerShell from opening
one, so nothing flashes on screen; the window and its dialogs still show.
Pass --diagnose (Setup's "Diagnose this PC now") to start the diagnosis at
once. --background (an old "Start with Windows" shortcut) starts nothing:
PC Doctor no longer runs in the background. Nothing else on the command line
is passed on.

If PowerShell stops at once (on work or school PCs a policy can block
scripts), nothing would show at all; so this waits a few seconds and, if the
launcher has already exited with an error, says so in a message box.
"""

from __future__ import annotations

import os
import subprocess
import sys
import time


def home_dir(environ: dict[str, str]) -> str:
    """The PC Doctor folder, as PCDoctor-Tray.ps1 works it out."""
    return environ.get("PCDOCTOR_HOME") or os.path.join(
        environ.get("LOCALAPPDATA", os.path.expanduser("~")), "PC Doctor"
    )


def launcher_command(here: str, args: list[str], environ: dict[str, str]) -> list[str]:
    """Windows PowerShell from System32 (never looked up on the PATH or in
    the current folder), running the tray script next to this file."""
    command = [
        os.path.join(
            environ.get("SystemRoot", r"C:\Windows"),
            "System32",
            "WindowsPowerShell",
            "v1.0",
            "powershell.exe",
        ),
        "-NoProfile",
        "-STA",  # the clipboard and dialogs need a single-threaded apartment
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        os.path.join(here, "PCDoctor-App.ps1"),
    ]
    command.extend(launcher_switches(args))
    return command


# What start.pyw passes on to the tray script, each only as this exact word.
SWITCHES = {"--diagnose": "-Start"}


def launcher_switches(args: list[str]) -> list[str]:
    """The app's switches for these arguments. Only the exact words in
    SWITCHES count; anything else is dropped, never passed on."""
    return [SWITCHES["--diagnose"]] if "--diagnose" in args else []


def starts_nothing(args: list[str]) -> bool:
    """An old "Start with Windows" shortcut: nothing to start."""
    return "--background" in args and "--diagnose" not in args


def main() -> None:
    import ctypes

    if starts_nothing(sys.argv[1:]):
        return
    here = os.path.dirname(os.path.abspath(__file__))
    home = home_dir(dict(os.environ))
    os.makedirs(home, exist_ok=True)
    errors = os.path.join(home, "launcher-start.log")
    command = launcher_command(here, sys.argv[1:], dict(os.environ))

    with open(errors, "w", encoding="utf-8", errors="replace") as log:
        launcher = subprocess.Popen(
            command,
            stdout=log,
            stderr=log,
            creationflags=subprocess.CREATE_NO_WINDOW,
            close_fds=True,
        )
        for _ in range(16):  # a running launcher keeps going; a blocked one stops at once
            time.sleep(0.25)
            if launcher.poll() is not None:
                break

    # A second start exits 0 at once (the running one shows its window): fine.
    if launcher.returncode not in (None, 0):
        try:
            with open(errors, encoding="utf-8", errors="replace") as log:
                detail = log.read().strip()[-600:]
        except OSError:
            detail = ""
        text = (
            "PC Doctor could not start.\n\n"
            "On a work or school PC, Windows may be set to block scripts; then PC Doctor "
            "cannot run there.\n\n"
            f"Details ({errors}):\n{detail or 'none'}"
        )
        ctypes.windll.user32.MessageBoxW(None, text, "PC Doctor", 0x10)


if __name__ == "__main__":
    main()
