"""Checks of the portable dashboard's launcher that run anywhere (no Windows
needed): start.pyw's command line, the pins in portable.json and how the
build and the tray script start Python. What only Windows can show (the
window, the server, Check this PC) is in PCDoctor-Tray.ps1 -Check, run by CI.

    python -m pytest launcher/tests
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import re
from pathlib import Path

import pytest

LAUNCHER = Path(__file__).resolve().parent.parent
TRAY = (LAUNCHER / "PCDoctor-Tray.ps1").read_text(encoding="ascii")
BUILD = (LAUNCHER / "Build-Portable.ps1").read_text(encoding="ascii")
README = (LAUNCHER / "README.txt").read_text(encoding="ascii")


def load_start():
    path = LAUNCHER / "start.pyw"
    loader = importlib.machinery.SourceFileLoader("pcdoctor_start", str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)  # main() runs only as __main__
    return module


def test_start_runs_powershell_from_system32():
    start = load_start()
    command = start.launcher_command(
        r"C:\b\app\launcher", [], {"SystemRoot": r"C:\Windows"}
    )
    assert command[0].startswith(r"C:\Windows")
    assert (
        command[0]
        .replace("\\", "/")
        .endswith("System32/WindowsPowerShell/v1.0/powershell.exe")
    )
    assert command[command.index("-File") + 1].endswith("PCDoctor-Tray.ps1")
    assert "-NoProfile" in command and "-STA" in command
    assert "-Background" not in command


def test_start_background_only_when_asked():
    start = load_start()
    assert start.launcher_command("x", ["--background"], {})[-1] == "-Background"
    assert "-Background" not in start.launcher_command("x", ["--other"], {})


def test_start_home_matches_the_tray():
    start = load_start()
    assert start.home_dir({"PCDOCTOR_HOME": "/h", "LOCALAPPDATA": "/l"}) == "/h"
    assert start.home_dir({"LOCALAPPDATA": "/l"}).replace("\\", "/") == "/l/PC Doctor"
    assert "Join-Path $env:LOCALAPPDATA 'PC Doctor'" in TRAY


def test_every_pin_is_complete_and_used():
    pins = json.loads((LAUNCHER / "portable.json").read_text(encoding="ascii"))
    names = [name for name in pins if not name.startswith("_")]
    assert names
    for name in names:
        pin = pins[name]
        assert pin["url"].startswith("https://"), name
        assert pin["version"] in pin["url"], name
        assert re.fullmatch(r"[0-9a-f]{64}", pin["sha256"]), name
        assert f"Get-Pinned $pins.{name} " in BUILD, (
            f"{name} is pinned but not downloaded"
        )
    # Every download goes through Get-Pinned (which checks the hash).
    assert BUILD.count("& curl.exe") == 1
    assert "Invoke-WebRequest -Uri" not in BUILD


def test_python_packages_come_from_the_hashed_lock():
    installs = [line for line in BUILD.splitlines() if "-m pip install" in line]
    assert installs
    block = BUILD[BUILD.index("-m pip install") :]
    assert "--require-hashes" in block.split("Invoke-Checked")[0]
    assert "requirements.lock" in block.split("Invoke-Checked")[0]
    # The second install is this repository's own packages only, no deps.
    second = block.split("Invoke-Checked")[1]
    assert "--no-deps" in second and "--no-build-isolation" in second


def test_bundled_python_always_runs_isolated():
    # Build: every run of the bundle's python.
    for line in BUILD.splitlines():
        if re.search(r"& \$python\b", line):
            assert "& $python -I " in line, line
    # Launcher: the server, the shortcuts and PC Doctor.cmd.
    assert "'\" -I -m pcdoctor_api --host '" in TRAY
    assert '$link.Arguments = "-I $Arguments"' in TRAY
    cmd = (LAUNCHER / "PC Doctor.cmd").read_bytes().decode("ascii")
    assert re.search(r'pythonw\.exe" -I "%~dp0app\\launcher\\start\.pyw"', cmd)


def test_server_is_local_unless_lan_is_on():
    assert "$bind = '127.0.0.1'" in TRAY
    assert "if ($script:settings.lan) { $bind = '0.0.0.0' }" in TRAY
    # Only a JSON true turns LAN access on.
    assert "if ($saved.$name -is [bool])" in TRAY
    # The browser is sent to 127.0.0.1, never "localhost" (which tries ::1 first).
    assert '$script:url = "http://127.0.0.1:$port"' in TRAY
    assert "http://localhost:$" not in TRAY


def test_elevated_check_refused_from_a_folder_others_can_change():
    start_check = TRAY[
        TRAY.index("function Start-Check") : TRAY.index("function Watch-Check")
    ]
    guard = start_check.index("$script:openFolder")
    assert guard < start_check.index("Start-Process -FilePath")


def test_single_address_is_not_unrolled():
    start = TRAY.index("function Copy-LanAddress")
    assert "$addresses = @(Get-LanAddresses)" in TRAY[start : start + 400]


def test_cmd_has_crlf_line_endings():
    data = (LAUNCHER / "PC Doctor.cmd").read_bytes()
    assert b"\r\n" in data
    assert re.search(rb"(?<!\r)\n", data) is None


@pytest.mark.parametrize(
    "path",
    sorted(
        p
        for p in LAUNCHER.iterdir()
        if p.is_file() and p.suffix in {".ps1", ".cmd", ".pyw", ".txt", ".json"}
    ),
    ids=lambda p: p.name,
)
def test_scripts_are_ascii(path):
    assert max(path.read_bytes(), default=0) < 128


@pytest.mark.parametrize(
    "label",
    [
        "Open PC Doctor",
        "Check this PC",
        "Game capture",
        "Save event logs",
        "Let other PCs and phones",
        "Start PC Doctor when I sign in to Windows",
        "Open the data folder",
        "Open the log",
        "Quit PC Doctor",
        "Remove PC Doctor from this PC...",
    ],
)
def test_readme_names_what_the_window_has(label):
    assert label in README
    assert label in TRAY


def _function(name: str) -> str:
    start = TRAY.index(f"function {name}")
    end = TRAY.find("\nfunction ", start + 1)
    return TRAY[start:end]


def test_the_launcher_key_goes_only_to_the_server():
    """The key that lets this window open a live session is given to the
    server process alone, never to the window's own environment (which the
    elevated monitor and the collector would inherit)."""
    assert (
        "$info.EnvironmentVariables['PCDOCTOR_LAUNCHER_KEY'] = $script:launcherKey"
        in TRAY
    )
    assert "$env:PCDOCTOR_LAUNCHER_KEY =" not in TRAY
    assert "X-PCDoctor-Launcher-Key" in _function("New-LiveSession")


def test_the_monitor_runs_elevated_only_from_a_safe_folder_and_opens_the_page_here():
    monitor = _function("Start-Monitor")
    assert "$script:openFolder" in monitor  # the same guard as Check this PC
    assert "-Verb RunAs" in monitor
    assert "Watch-PCDoctor.ps1" in monitor
    # The live page is opened by this window (not elevated), never by the monitor.
    assert 'Start-Process "$script:url/live/$id"' in monitor
    # A check never picks up a load test's zip, and the monitor's zips are uploaded.
    assert "-notlike 'PCDoctor-stress-*'" in _function("Watch-Check")
    assert "PCDoctor-stress-*.zip" in _function("Watch-Monitor")
    assert "Monitor this PC" in README and "CPU load test" in README
