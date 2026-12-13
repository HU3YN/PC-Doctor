"""Starts the PC Doctor launcher (the PC Doctor window) with no console window.

Run by pythonw.exe from "PC Doctor.cmd" and the PC Doctor shortcuts.
pythonw has no console, and CREATE_NO_WINDOW keeps PowerShell from opening
one, so nothing flashes on screen; the window and its dialogs still show.
Pass --background (the "Start with Windows" shortcut) to skip the browser.

If PowerShell stops at once (on work or school PCs a policy can block
scripts), nothing would show at all; so this waits a few seconds and, if the
launcher has already exited with an error, says so in a message box.
"""

import ctypes
import os
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
home = os.environ.get("PCDOCTOR_HOME") or os.path.join(
    os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "PC Doctor"
)
os.makedirs(home, exist_ok=True)
errors = os.path.join(home, "launcher-start.log")

command = [
    os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
    "-NoProfile",
    "-STA",  # the clipboard and dialogs need a single-threaded apartment
    "-ExecutionPolicy",
    "Bypass",
    "-File",
    os.path.join(here, "PCDoctor-Tray.ps1"),
]
if "--background" in sys.argv[1:]:
    command.append("-Background")

with open(errors, "w", encoding="utf-8", errors="replace") as log:
    launcher = subprocess.Popen(
        command, stdout=log, stderr=log, creationflags=subprocess.CREATE_NO_WINDOW, close_fds=True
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
