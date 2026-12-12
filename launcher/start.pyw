"""Starts the PC Doctor tray launcher with no console window.

Run by pythonw.exe from "PC Doctor.cmd" and the PC Doctor shortcuts.
pythonw has no console, and CREATE_NO_WINDOW keeps PowerShell from opening
one, so nothing flashes on screen; the tray icon and its dialogs still show.
Pass --background (the "Start with Windows" shortcut) to skip the browser.
"""

import os
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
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
subprocess.Popen(command, creationflags=subprocess.CREATE_NO_WINDOW, close_fds=True)
