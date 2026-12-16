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
        "Memory test",
        "Save event logs",
        "Disk test",
        "Network test",
        "Monitor this PC",
        "CPU load test",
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


def test_update_menu_only_touches_controls_the_window_has():
    """Setting .Text or .Enabled on a control New-Window never made throws
    (and Invoke-Safely only logs it), which left the window half updated."""
    made = set(re.findall(r"\$ui\.(\w+) = ", _function("New-Window")))
    used = set(re.findall(r"\$script:ui\.(\w+)", TRAY)) - {"Count"}
    assert used <= made, used - made
    items = set(re.findall(r"\$script:items\.(\w+) = ", _function("New-Tray")))
    assert set(re.findall(r"\$script:items\.(\w+)", _function("Update-Menu"))) <= items


def test_every_run_says_what_kind_it_is():
    """Watch-Check picks the zip and the words by kind: a run without one
    took memory test zips as a check's result."""
    runs = re.findall(r"\$script:checkRun = @\{[^}]*\}", TRAY)
    assert len(runs) == 5
    assert all("kind = '" in run for run in runs), runs
    kinds = {re.search(r"kind = '(\w+)'", run).group(1) for run in runs}
    assert kinds == {"check", "memory", "disk", "network", "stress"}
    watch = _function("Watch-Check")
    assert "-notlike 'PCDoctor-stress-*'" in watch
    assert "(Get-ZipKind -Name $_.Name) -eq $job.kind" in watch


@pytest.mark.parametrize(
    ("kind", "prefix"),
    [
        ("memory", "PCDoctor-memtest-"),
        ("disk", "PCDoctor-disktest-"),
        ("network", "PCDoctor-nettest-"),
        ("stress", "PCDoctor-stress-"),
    ],
)
def test_each_kind_takes_only_its_own_zips(kind, prefix):
    """A check never takes a test's zip, and the tests never take each
    other's: Get-ZipKind names the kind of every zip by its prefix, and
    everything else is a check's."""
    zip_kind = _function("Get-ZipKind")
    assert f"if ($Name -like '{prefix}*') {{ return '{kind}' }}" in zip_kind
    assert "return 'check'" in zip_kind


@pytest.mark.parametrize(
    ("script", "prefix"),
    [
        ("Test-PCDoctorMemory.ps1", "PCDoctor-memtest-"),
        ("Test-PCDoctorDisk.ps1", "PCDoctor-disktest-"),
        ("Test-PCDoctorNetwork.ps1", "PCDoctor-nettest-"),
    ],
)
def test_the_zip_names_match_what_the_tests_write(script, prefix):
    collector = (LAUNCHER.parent / "collector" / script).read_text(encoding="ascii")
    assert f"$runName = '{prefix}' + " in collector


def test_the_disk_and_network_tests_start_like_the_memory_test():
    disk = _function("Start-DiskTest")
    assert "DiskTest.cmd" in disk and "-NonInteractive" in disk
    assert "$script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1'" in disk
    assert "progress = $diskProgressFile" in disk and "lastSign = Get-Date" in disk
    network = _function("Start-NetworkTest")
    assert "NetworkTest.cmd" in network and "-NonInteractive" in network
    assert "-Verb RunAs" not in network
    assert "progress = $networkProgressFile" in network
    assert "'disk-test-progress.txt'" in TRAY and "'network-test-progress.txt'" in TRAY


def test_a_new_run_never_replaces_one_taken_while_a_question_was_open():
    """The timer ticks while a question is open, and Watch-Monitor can hand a
    load test's zip to $script:checkRun meanwhile. Asked again after the last
    question, just before the run starts."""
    for name in (
        "Start-Check",
        "Start-MemoryTest",
        "Start-DiskTest",
        "Start-NetworkTest",
    ):
        body = _function(name)
        assert body.count("if (Test-CheckBusy) { return }") == 2, name
        last_busy = body.rindex("Test-CheckBusy")
        choice = re.search(r"Show-\w+TestChoice", body)
        last_question = max(
            body.rindex("MessageBox]::Show"), choice.start() if choice else -1
        )
        assert last_question < last_busy < body.index("Start-Process -FilePath"), name
    assert "Test-CheckBusy" in _function("Start-LoadTest")


def test_a_memory_test_whose_window_closed_does_not_lock_the_buttons_for_hours():
    watch = _function("Watch-Check")
    assert "$job.progress" in watch and "LastWriteTime -gt $job.lastSign" in watch
    for name in ("Start-MemoryTest", "Start-DiskTest", "Start-NetworkTest"):
        assert "lastSign = Get-Date" in _function(name), name


def test_failures_are_seen_by_the_ci_check():
    """The -Check counts a lastCheck that starts with 'The ' as a failure,
    so every failure text must start that way (a verdict starts OK, WARNING
    or CRITICAL)."""
    texts = re.findall(r'\$script:lastCheck = ([\'"])(.*?)\1', TRAY)
    failures = [text for _, text in texts if not text.startswith("$(")]
    assert failures
    for text in failures:
        assert text.startswith(("The ", "$what ")), text
    assert re.search(r"\$what = 'The check'", TRAY)
    assert TRAY.count("$script:lastCheck -like 'The *'") == 2
    assert "-like 'The check*'" not in TRAY


def test_a_server_restart_tells_about_the_running_monitor():
    """Live sessions are in the server's memory: after a restart the running
    monitor's session is gone. The LAN switch asks first, and the window no
    longer opens the dead live page."""
    assert "$script:monitorRun.orphaned = $true" in _function("Start-Server")
    lan = _function("Switch-Lan")
    assert lan.index("Confirm-ServerRestart") < lan.index("Stop-Server")
    assert "$script:monitorRun.orphaned" in _function("Start-Monitor")
    assert "$script:monitorRun.orphaned" in _function("Update-Menu")


def test_quit_asks_while_something_runs():
    assert TRAY.count("if (Confirm-Quit) { Exit-Tray }") == 2
    assert "Invoke-Safely { Exit-Tray }" not in TRAY


def test_the_window_fits_the_screen():
    """Grown by AutoSize, the window ran off a 150% screen with no way to
    reach Quit: it is sized to the screen's working area and scrolls."""
    window = _function("New-Window")
    assert "$form.AutoSize = $true" not in window
    assert "$form.AutoScroll = $true" in window
    assert "$panel.add_SizeChanged({ Set-WindowFit })" in window
    assert "WorkingArea" in _function("Set-WindowFit")
    assert "Set-WindowFit" in _function("Show-Window")
    # Memory test and Save event logs share a row, as the check buttons do.
    assert "$ui.toolsRow.Controls.Add($ui.memory)" in window
    assert "$ui.toolsRow.Controls.Add($ui.eventLogs)" in window
    assert "$ui.testRow.Controls.Add($ui.disk)" in window
    assert "$ui.testRow.Controls.Add($ui.network)" in window


def test_plain_buttons_are_sized_for_the_screen():
    """A Button made without New-Button is 75 x 23 pixels at any DPI: its
    text was cut off at 125% and 150%."""
    for name in re.findall(
        r"\$(\w+) = New-Object System\.Windows\.Forms\.Button\b", TRAY
    ):
        if name == "button":  # New-Button sizes it with Px
            continue
        assert f"${name}.AutoSize = $true" in TRAY, name


def _network_module_ms(name: str) -> int:
    module = (LAUNCHER.parent / "collector" / "PCDoctorNetworkTest.psm1").read_text(
        encoding="ascii"
    )
    return int(re.search(rf"\$script:{name} = (\d+)", module).group(1))


def test_a_test_still_running_past_its_limit_is_not_given_up():
    """A 30-minute network test that loses pings to one server takes 1.5 s
    a round (the ping timeout), so 45 minutes for the pings alone: the
    window gave up at its 45-minute limit while the test still ran, and the
    result of exactly the run that mattered was never sent. A failing hard
    disk writing the 4 GB test file is the same. While the progress file is
    still written, the limit is doubled."""
    watch = _function("Watch-Check")
    # The progress is read even past the limit, and fresh signs keep it alive.
    assert "if (-not $gaveUp -and $job.progress" not in watch
    assert "if ($job.progress -and -not $job.zip)" in watch
    assert "$gaveUp = $quiet -gt 5 -or $minutes -gt 2 * $job.limit" in watch
    start = _function("Start-NetworkTest")
    extra = int(
        re.search(r"\$limit = \[int\]\(\$seconds / 60\) \+ (\d+)", start).group(1)
    )
    seconds = 1800
    limit = seconds // 60 + extra
    timeout = _network_module_ms("NetPingTimeoutMs") / 1000
    # One round waits for every ping, at most the timeout plus 1 s (WaitAll).
    assert "$TimeoutMs + 1000" in (
        LAUNCHER.parent / "collector" / "PCDoctorNetworkTest.psm1"
    ).read_text(encoding="ascii")
    slow = seconds * timeout / 60
    worst = seconds * (timeout + 1) / 60
    assert slow >= limit  # the bug: over the old limit with steady loss
    assert worst + 5 < 2 * limit


def test_a_result_zip_that_disappears_does_not_lock_the_buttons():
    """Compress-Archive deletes a zip it could not finish. Watch-Check had
    already taken it, and Get-Item threw on every tick until the limit."""
    watch = _function("Watch-Check")
    assert "(Get-Item -LiteralPath $job.zip).Length" not in watch
    assert (
        "$item = Get-Item -LiteralPath $job.zip -Force -ErrorAction SilentlyContinue"
        in watch
    )
    assert "if (-not $item) { $job.zip = $null; $job.size = -1; return }" in watch
