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
import sys
from pathlib import Path

import pytest

LAUNCHER = Path(__file__).resolve().parent.parent
TRAY = (LAUNCHER / "PCDoctor-Tray.ps1").read_text(encoding="ascii")
BUILD = (LAUNCHER / "Build-Portable.ps1").read_text(encoding="ascii")
README = (LAUNCHER / "README.txt").read_text(encoding="ascii")
INSTALLER = LAUNCHER / "installer"
ISS = (INSTALLER / "PCDoctor.iss").read_text(encoding="ascii")
REPO = LAUNCHER.parent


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
    assert command[command.index("-File") + 1].endswith("PCDoctor-App.ps1")
    assert "-NoProfile" in command and "-STA" in command
    assert "-Start" not in command


def test_start_background_starts_nothing():
    start = load_start()
    assert start.starts_nothing(["--background"])
    assert not start.starts_nothing(["--background", "--diagnose"])
    assert not start.starts_nothing([])


def test_start_passes_on_only_its_own_switches():
    start = load_start()
    switches = start.launcher_switches
    assert switches([]) == []
    assert switches(["--diagnose"]) == ["-Start"]
    assert switches(["--background"]) == []
    assert switches(["--background", "--diagnose"]) == ["-Start"]
    assert switches(["--diagnose", "--diagnose"]) == ["-Start"]
    # Only the exact words: nothing else reaches PowerShell's command line.
    for other in (
        "--Diagnose",
        "-Diagnose",
        "--diagnose=1",
        "--diagnose ",
        "-Workup",
        "x; calc",
    ):
        assert switches([other]) == [], other
    command = start.launcher_command("x", ["--diagnose", "-Workup", "check"], {})
    assert command[-1] == "-Start"
    assert "-Workup" not in command and "check" not in command
    # Every switch is one the app script takes.
    app = (LAUNCHER / "PCDoctor-App.ps1").read_text(encoding="utf-8")
    params = re.search(r"^param\((.*?)^\)", app, re.MULTILINE | re.DOTALL).group(1)
    for switch in start.SWITCHES.values():
        assert f"[switch]${switch[1:]}" in params, switch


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


def test_the_bundle_downloads_no_python_packages():
    # The analysis needs only the standard library: it is copied in, and
    # nothing is installed from a package index.
    assert "-m pip install" not in BUILD
    assert "workers\\pcdoctor_analysis" in BUILD
    assert "'PCDoctor-Tray.ps1'" not in BUILD
    analysis = REPO / "workers" / "pcdoctor_analysis"
    for path in analysis.rglob("*.py"):
        for line in path.read_text(encoding="utf-8").splitlines():
            match = re.match(r"(?:from|import) ([a-z_]+)", line)
            if match and match.group(1) not in ("pcdoctor_analysis", "__future__"):
                assert match.group(1) in sys.stdlib_module_names, (path, line)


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
    """Every test goes through Start-BenchJob, which asks Get-BenchRefusal
    (the folder guard) before anything starts; the buttons ask it before
    their questions too."""
    start = _function("Start-BenchJob")
    assert start.index("Get-BenchRefusal -Kind $job.kind") < start.index(
        "Start-HiddenProcess"
    )
    refusal = _function("Get-BenchRefusal")
    assert (
        "$script:openFolder -and ($Kind -eq 'network' -or $env:PCDOCTOR_NO_ELEVATE -ne '1')"
        in refusal
    )
    check = _function("Start-Check")
    assert check.index("Show-BenchRefusal -Kind 'check'") < check.index("MessageBox")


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
        "Diagnose this PC",
        "Check this PC",
        "Game capture",
        "Memory test",
        "Save event logs",
        "Disk test",
        "Network test",
        "Full bench workup",
        "Monitor this PC",
        "CPU load test",
        "Let other PCs and phones",
        "Start PC Doctor when I sign in to Windows",
        "Open the data folder",
        "Open the log",
        "Quit PC Doctor",
        "Remove PC Doctor from this PC...",
        "Check for updates",
        "Download the update",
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
    assert "Show-BenchRefusal -Kind 'monitor'" in _function("Start-Monitor")
    assert "Show-BenchRefusal -Kind 'cpu'" in _function("Start-LoadTest")
    assert "return 'Watch-PCDoctor.ps1'" in _function("Get-BenchScriptName")
    command = _function("Get-BenchCommand")
    assert "'-LiveUrl ' + $script:direct + $Job.livePath" in command
    # The live page is opened by this window (not elevated), never by the
    # monitor: for the buttons, and for the power test (its graphics load).
    connect = _function("Connect-BenchJob")
    assert 'Start-Process "$script:url/live/$($Job.liveSession)"' in connect
    assert "$Job.origin -eq 'window' -or $Job.kind -eq 'power'" in connect
    # A check never picks up a load test's zip, and the monitor's zips are uploaded.
    assert "-notlike 'PCDoctor-stress-*'" in _function("Watch-Check")
    assert "PCDoctor-stress-*.zip" in _function("Watch-Monitor")
    assert "bench = $run.bench" in _function("Watch-Monitor")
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
    assert len(runs) == 2
    assert all("kind = " in run for run in runs), runs
    assert "kind = 'stress'" in _function("Watch-Monitor")
    assert "kind = $Job.command.zipKind" in _function("Connect-BenchJob")
    command = _function("Get-BenchCommand")
    kinds = set(re.findall(r"\$command\.zipKind = '(\w+)'", command))
    assert "zipKind = 'check'" in command  # the default: a check's
    assert kinds | {"check"} == {"check", "memory", "disk", "network", "stress"}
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
    command = _function("Get-BenchCommand")
    for script in (
        "Collect-PCDoctor.ps1",
        "Test-PCDoctorDisk.ps1",
        "Test-PCDoctorNetwork.ps1",
        "Test-PCDoctorMemory.ps1",
        "Watch-PCDoctor.ps1",
    ):
        assert f"$command.file = '{script}'" in command, script
    assert "' -NonInteractive'" in command
    # Only the network test runs without administrator rights.
    assert command.count("$command.elevated = $false") == 1
    network = command[command.index("'network' {") : command.index("'memory' {")]
    assert "$command.elevated = $false" in network
    # The progress file doubles as the sign of life Watch-Check reads.
    assert "progress = $Job.progressFile" in _function("Connect-BenchJob")
    assert "lastSign = Get-Date" in _function("Connect-BenchJob")
    # No .cmd (with its console and "press any key") is started any more.
    for cmd in ("PCDoctor.cmd'", "DiskTest.cmd", "NetworkTest.cmd", "MemoryTest.cmd"):
        assert f"Join-Path $collectorDir '{cmd}" not in TRAY


def test_a_new_run_never_replaces_one_taken_while_a_question_was_open():
    """The timer ticks while a question is open: a Test center request can
    start a test meanwhile. Asked again after the last question, just
    before the run starts (and Start-BenchJob asks once more)."""
    for name in (
        "Start-Check",
        "Start-MemoryTest",
        "Start-DiskTest",
        "Start-NetworkTest",
        "Start-Workup",
        "Start-LoadTest",
        "Start-Monitor",
    ):
        body = _function(name)
        body = body[: body.index("\n}\n")]
        assert body.count("if (Test-CheckBusy) { return }") == 2, name
        last_busy = body.rindex("Test-CheckBusy")
        question = max(
            body.rfind("MessageBox]::Show"),
            body.rfind("Choice"),
            body.rfind("Show-LoadTestDialog"),
            body.rfind("Read-TemperatureChoice"),
        )
        assert question < last_busy < body.index("Start-WindowJob"), name
    assert "$busy = Get-BusyReason" in _function("Start-BenchJob")
    busy = _function("Get-BusyReason")
    for state in (
        "$script:runningBenchJob",
        "$script:workupRun",
        "$script:monitorRun",
        "$script:checkRun",
    ):
        assert state in busy, state


def test_a_memory_test_whose_window_closed_does_not_lock_the_buttons_for_hours():
    watch = _function("Watch-Check")
    assert "$job.progress" in watch and "LastWriteTime -gt $job.lastSign" in watch
    # A test whose process ended without a zip is over 20 seconds later.
    bench = _function("Watch-BenchJob")
    assert "((Get-Date) - $job.exitedAt).TotalSeconds -gt 20" in bench
    assert "$alive = -not $job.process.HasExited" in bench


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
    command = _function("Get-BenchCommand")
    network = command[command.index("'network' {") : command.index("'memory' {")]
    extra = int(
        re.search(
            r"\$command\.limit = \[int\]\(\$o\.seconds / 60\) \+ (\d+)", network
        ).group(1)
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


# ---- Full bench workup


def _workup_patterns() -> list[re.Pattern[str]]:
    """The step patterns ConvertFrom-WorkupPlan accepts, as Python regexes."""
    body = _function("ConvertFrom-WorkupPlan")
    found = re.findall(r"\$token -cmatch '([^']+)'", body)
    assert len(found) == 4
    patterns = [re.compile(p.replace("\\z", "\\Z")) for p in found]
    assert "if ($token -ceq 'check')" in body
    return [re.compile(r"check\Z"), *patterns]


def _workup_accepts(token: str) -> bool:
    return any(p.match(token) for p in _workup_patterns())


def test_the_workup_plan_the_dialog_makes_is_one_its_window_runs():
    plan = _function("Get-WorkupPlan")
    tokens = re.findall(r"\$tokens\.Add\((.*)\)", plan)
    assert len(tokens) == 5
    made = [
        "check",
        "disk:C:1024",
        "network:120",
        "cpu:300:temps",
        "cpu:300",
        "memory:Quick",
    ]
    for token in made:
        assert token.split(":")[0] in " ".join(tokens), token
        assert _workup_accepts(token), token
    assert '"disk:$($DiskDrive):1024"' in plan
    assert "'cpu:300:temps'" in plan and "'memory:Quick'" in plan


@pytest.mark.parametrize(
    "token",
    [
        "check ",
        "Check",
        "disk:c:1024",
        "disk:C:1024 -Mode",
        "disk:C:99999",
        "disk:CD:1024",
        "network:5",
        "network:120;calc",
        "cpu:300:temps:x",
        "cpu:5",
        "memory:UntilStopped",
        "memory:quick",
        "monitor",
        "",
    ],
)
def test_the_workup_window_refuses_anything_else(token):
    """The administrator window runs what the plan names: nothing outside
    the five steps and their fixed arguments."""
    assert not _workup_accepts(token)


def test_a_workup_step_appears_once_and_an_empty_plan_is_refused():
    body = _function("ConvertFrom-WorkupPlan")
    assert "if ($seen.ContainsKey($step.id)) { throw" in body
    assert "if (-not $Plan) { throw" in body
    assert "throw \"Not a workup step: '$token'\"" in body
    assert "return , $steps.ToArray()" in body


@pytest.mark.parametrize(
    ("script", "flags"),
    [
        ("Collect-PCDoctor.ps1", ["Mode", "NonInteractive"]),
        ("Test-PCDoctorDisk.ps1", ["Drive", "SizeMB", "NonInteractive"]),
        ("Test-PCDoctorNetwork.ps1", ["Seconds", "NonInteractive"]),
        (
            "Watch-PCDoctor.ps1",
            [
                "LoadTest",
                "LoadSeconds",
                "ExitAfterTest",
                "MaxSeconds",
                "InstallTemperatureDriver",
                "NoTemperatureDriver",
                "NonInteractive",
            ],
        ),
        ("Test-PCDoctorMemory.ps1", ["Duration", "NonInteractive"]),
    ],
)
def test_each_workup_step_runs_a_collector_script_with_its_own_parameters(
    script, flags
):
    body = _function("ConvertFrom-WorkupPlan")
    assert f"script = '{script}'" in body
    collector = (LAUNCHER.parent / "collector" / script).read_text(encoding="ascii")
    params = collector[collector.index("param(") :]
    params = params[: params.index("\n)\n")]
    for flag in flags:
        assert f"-{flag}" in body, flag
        assert re.search(rf"\]\${flag}\b", params), (script, flag)


def test_the_workup_steps_have_the_kinds_and_limits_of_the_buttons():
    body = _function("ConvertFrom-WorkupPlan")
    for step, kind in [
        ("check", "check"),
        ("disk", "disk"),
        ("network", "network"),
        ("cpu", "stress"),
        ("memory", "memory"),
    ]:
        assert f"id = '{step}'; kind = '{kind}'" in body, step
    # The same limits as Start-DiskTest, Start-NetworkTest and Start-MemoryTest.
    assert "limit = $(if ($size -gt 1024) { 90 } else { 45 })" in body
    assert "limit = [int]($seconds / 60) + 15" in body
    assert "limit = $(if ($quick) { 180 } else { 600 })" in body
    command = _function("Get-BenchCommand")
    assert "$command.limit = $(if ($o.size_mb -gt 1024) { 90 } else { 45 })" in command
    assert (
        "$command.limit = $(if ($o.duration -eq 'Standard') { 600 } else { 180 })"
        in command
    )
    # The estimates come from a real workup (Ryzen 9800X3D, 32 GB DDR5):
    # check 10 s, disk 1 GB 65 s, network and CPU their time plus seconds,
    # memory Quick 3 minutes. The dialog said about 32 minutes for what took
    # 9.5 (2026-12-18).
    assert "label = 'Check this PC'; minutes = 2;" in body
    assert "minutes = $(if ($size -gt 1024) { 5 } else { 2 })" in body
    assert body.count("minutes = [int]($seconds / 60) + 1;") == 2
    assert "minutes = $(if ($quick) { 4 } else { 16 })" in body
    # The ids the state file may name are exactly the steps.
    ids = set(re.findall(r"id = '(\w+)'", body))
    state = _function("Read-WorkupState")
    assert "(started|ended|skipped) (check|disk|network|cpu|memory)\\b" in state
    assert ids == {"check", "disk", "network", "cpu", "memory"}


def test_the_workup_window_starts_before_anything_of_the_launcher():
    """As administrator the script runs the steps and exits: no data folder,
    settings, server, mutex or window of the launcher."""
    dispatch = TRAY.index(
        "if ($Workup) { exit (Invoke-WorkupRunner -Plan $Workup -Job $BenchJob) }"
    )
    assert dispatch < TRAY.index("New-Item -ItemType Directory -Path $dataDir")
    assert dispatch < TRAY.index("$script:settings = Read-Settings")
    assert dispatch < TRAY.index("function Start-Server")
    # Modules only from Windows' and Program Files' folders, first of all.
    hardening = TRAY.index("$env:PSModulePath = [Environment]::SystemDirectory")
    assert hardening < TRAY.index("$bundle = Split-Path")
    assert "[string]$Workup = ''" in TRAY and ".PARAMETER Workup" in TRAY


def test_the_workup_asks_for_administrator_once():
    command = _function("Get-BenchCommand")
    assert "'\" -Workup \"' + $Job.plan + '\"'" in command
    assert "' -BenchJob \"' + $Job.dir + '\"'" in command
    assert "Join-Path $PSScriptRoot 'PCDoctor-Tray.ps1'" in command
    # Elevated once, through the one hidden start.
    assert "$info.Verb = 'runas'" in _function("Start-HiddenProcess")
    assert "$env:PCDOCTOR_NO_ELEVATE -ne '1'" in _function("Test-RunElevated")
    start = _function("Start-Workup")
    # The same guard as the other elevated buttons, before the dialog.
    assert start.index("Show-BenchRefusal -Kind 'workup'") < start.index(
        "Show-WorkupChoice"
    )
    # Busy asked again after the last question, as for the buttons.
    assert start.count("if (Test-CheckBusy) { return }") == 2
    last_busy = start.rindex("Test-CheckBusy")
    assert start.index("Show-WorkupChoice") < last_busy
    assert last_busy < start.index("Start-WindowJob")
    # The monitor and a workup never run side by side (one job at a time).
    assert "$script:monitorRun" in _function("Get-BusyReason")
    runner = _function("Invoke-WorkupRunner")
    assert "-Verb RunAs" not in runner
    assert "-NoNewWindow" in runner
    assert "Start-Process -FilePath $powershell" in runner
    assert "WaitForExit([int](2 * $step.limit * 60000))" in runner


def test_stop_runs_no_further_step():
    runner = _function("Invoke-WorkupRunner")
    loop = runner[runner.index("foreach ($step in $steps)") :]
    assert loop.index("Test-Path -LiteralPath $workupStopFile") < loop.index(
        'Write-WorkupState "started'
    )
    assert 'Write-WorkupState "skipped $($step.id)"' in loop
    assert "Stop-BenchJob" in _function("Stop-Workup")
    stop = _function("Stop-BenchJob")
    assert "Set-Content -LiteralPath $workupStopFile" in stop
    assert "$script:workupRun.stopping = $true" in stop
    # The running step stops early too: the job's stop file, per step.
    assert "$jobStop = Join-Path $Job 'stop'" in runner
    assert "($jobStop -and (Test-Path -LiteralPath $jobStop))" in runner
    # Quitting PC Doctor stops it too: nobody would send its results.
    assert "Set-Content -LiteralPath $workupStopFile" in _function("Exit-Tray")
    assert "if ($script:runningBenchJob) { Stop-BenchJob }" in _function("Exit-Tray")
    # A new workup starts without an old stop or state file.
    start = _function("Start-Workup")
    assert "@($workupStopFile, $workupStateFile)" in _function("Start-BenchJob")
    # The button is its Stop button.
    assert "if ($script:workupRun) { Stop-Workup; return }" in start
    menu = _function("Update-Menu")
    assert "'Stop the workup'" in menu and "'Full bench workup'" in menu


def test_each_workup_step_is_uploaded_like_the_buttons_and_listed_at_the_end():
    step = _function("Start-WorkupStep")
    assert "$script:checkRun = $job" in step
    assert "kind = $step.kind; workup = $true" in step
    assert "since = $w.started" in step and "before = $w.before" in step
    assert "if ($w.index -ge $w.steps.Count) { Complete-Workup; return }" in step
    watch = _function("Watch-Check")
    # Nothing opens for each step; the outcome is kept for the summary.
    assert "if (-not $job.workup) {" in watch
    assert "if (-not $job.workup) { Start-Process explorer.exe" in watch
    assert "$job.outcome = [string]$answer.run.verdict" in watch
    assert "$job.outcome = 'none'" in watch and "$job.outcome = 'unsent'" in watch
    # Zips since the workup started, and the load test step takes its own.
    assert "if ($job.since) { $since = $job.since }" in watch
    assert "($job.kind -eq 'stress' -or $_.Name -notlike 'PCDoctor-stress-*')" in watch
    assert "Watch-Monitor; Watch-Check; Watch-Workup" in _function("Watch-Server")
    done = _function("Complete-Workup")
    # The health summary of its check (or last result) opens, not the run list.
    assert "Open-Page (Get-WorkupResultPath -Steps $w.steps)" in done
    assert "Format-WorkupSummary" in done and "Show-Window" in done


def test_every_workup_result_is_named_in_the_summary():
    watch = _function("Watch-Workup")
    statuses = set(re.findall(r"\$step\.status = '(\w+)'", watch))
    statuses |= set(re.findall(r"'\w+' \{ '(\w+)' \}", watch))
    assert statuses == {"passed", "warning", "critical", "unsent", "none", "skipped"}
    summary = _function("Format-WorkupSummary")
    for status in statuses - {"none"}:
        assert f"'{status}' {{" in summary, status
    assert "default { $failed++" in summary
    assert "passed, $failed failed, $skipped skipped." in summary
    # A step the administrator window ended or skipped does not wait for
    # its whole limit; a process that cannot be asked counts as running.
    assert "$gone = $false" in watch
    assert "(Read-WorkupState)[$step.id]" in watch
    assert "[object]::ReferenceEquals($script:checkRun, $job)" in watch


def test_the_workup_dialog_shows_the_time_and_needs_a_step():
    choice = _function("Update-WorkupChoice")
    assert "Get-WorkupMinutes -Plan $plan" in choice
    assert "$parts.start.Enabled = [bool]$plan" in choice
    dialog = _function("Show-WorkupChoice")
    for text in (
        "Check this PC",
        "Disk test, 1 GB",
        "Network test, 2 minutes",
        "CPU load test, 5 minutes",
        "Memory test, quick",
    ):
        assert text in dialog, text
    assert "(about 2 minutes, needs 8 GB free)" in dialog
    assert "whole passes for 3 minutes (about 4 minutes)" in dialog
    # The README's total is the dialog's sum for every step: 2+2+3+6+4.
    readme = " ".join((LAUNCHER / "README.txt").read_text(encoding="ascii").split())
    assert "(about 17 minutes for all)" in readme
    assert "Windows asks to allow it once" in dialog
    assert "$box.AutoCheck = $true" in _function("New-WorkupBox")
    assert "ConvertFrom-WorkupPlan -Plan $plan" in TRAY[TRAY.index("if ($Check) {") :]


def test_a_workup_step_is_timed_from_when_its_window_starts_it():
    # The window gives up on a step at its limit while the administrator
    # window still runs it (up to twice the limit). The next step's limits
    # must not start counting until it starts there, or it was given up (15
    # minutes without progress) before it began, and so were the rest: the
    # workup "ended" while its tests still ran, with nobody to send them.
    watch = _function("Watch-Workup")
    waiting = watch[
        watch.index("$step.status = 'none'") : watch.index("$script:checkRun = $null")
    ]
    assert "if ($state -ne 'started') {" in waiting
    assert "$job.started = Get-Date" in waiting
    assert "if ($job.progress) { $job.lastSign = Get-Date }" in waiting
    # Watch-Check times a step from these two.
    check = _function("Watch-Check")
    assert "$minutes = ((Get-Date) - $job.started).TotalMinutes" in check
    assert "$quiet = ((Get-Date) - $job.lastSign).TotalMinutes" in check


def test_no_second_workup_runs_beside_one_still_running():
    # Quit in the middle of a workup and started again, PC Doctor deleted
    # the stop file the old administrator window had not read yet: both ran
    # their tests side by side, and the old one's "ended"/"skipped" lines
    # landed in the new workup's state file.
    runner = _function("Invoke-WorkupRunner")
    take = runner.index(
        "[System.IO.File]::Open($workupLockFile, 'OpenOrCreate', 'ReadWrite', 'None')"
    )
    assert take < runner.index("foreach ($step in $steps)")
    assert "return 3" in runner[take:]
    assert runner.index("$lock.Dispose()") > runner.index("Write-WorkupState 'done'")
    held = _function("Test-WorkupWindowOpen")
    assert "[System.IO.File]::Open($workupLockFile, 'Open', 'Read', 'None')" in held
    # A missing file is an IOException too: it is caught first.
    assert held.index("catch [System.IO.FileNotFoundException]") < held.index(
        "catch [System.IO.IOException] {\n        return $true"
    )
    refusal = _function("Get-BenchRefusal")
    assert "$Kind -eq 'workup' -and (Test-WorkupWindowOpen)" in refusal
    assert "$workupLockFile = Join-Path $workupRuns 'workup-lock.txt'" in TRAY
    # The CI check holds the lock and sees it.
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert "if (-not (Test-WorkupWindowOpen)) { $failures.Add(" in check


def test_a_key_pressed_in_one_workup_step_does_not_stop_the_next():
    # The steps share one console. Q pressed in the CPU load test (which
    # reads no keys) waited in it and stopped the memory test the moment it
    # began; the test modules read keys from their first second.
    runner = _function("Invoke-WorkupRunner")
    loop = runner[runner.index("foreach ($step in $steps)") :]
    flush = loop.index("try { $Host.UI.RawUI.FlushInputBuffer() } catch { }")
    assert loop.index('Write-WorkupState "started') < flush
    assert flush < loop.index("Start-Process -FilePath $powershell")
    assert "-NoNewWindow" in loop
    for module, key in (
        ("PCDoctorDiskTest.psm1", "Test-PCDoctorDiskStopKey"),
        ("PCDoctorMemoryTest.psm1", "Test-PCDoctorMemoryStopKey"),
        ("PCDoctorNetworkTest.psm1", "Test-PCDoctorNetworkStopKey"),
    ):
        text = (LAUNCHER.parent / "collector" / module).read_text(encoding="ascii")
        assert f"function {key}" in text and "[Console]::KeyAvailable" in text


# ---------------------------------------------------------------- Setup


@pytest.mark.parametrize(
    "path",
    sorted(p for p in INSTALLER.iterdir() if p.is_file()),
    ids=lambda p: p.name,
)
def test_installer_files_are_ascii(path):
    assert max(path.read_bytes(), default=0) < 128


def _iss_section(name: str) -> str:
    start = ISS.index(f"[{name}]")
    end = ISS.find("\n[", start + 1)
    return ISS[start : end if end > 0 else None]


def test_setup_installs_for_this_user_only_where_the_folder_guard_passes():
    setup = _iss_section("Setup")
    assert "PrivilegesRequired=lowest" in setup
    assert "PrivilegesRequiredOverridesAllowed" not in setup
    assert r"DefaultDirName={localappdata}\Programs\PC Doctor" in setup
    assert "DisableDirPage=yes" in setup
    # A fixed AppId: an update finds the copy it replaces.
    assert re.search(r"^AppId=\{\{[0-9A-F-]{36}\}$", setup, re.MULTILINE)
    assert "OutputBaseFilename=PCDoctor-Setup-{#AppVersion}" in setup
    assert "UninstallDisplayName=PC Doctor" in setup


def test_setup_shortcuts_are_the_ones_the_launcher_would_make():
    """Same names and target as Get-ShortcutPaths and Set-Shortcut, so an
    install replaces a zip copy's shortcuts instead of adding a pair."""
    icons = _iss_section("Icons")
    assert r'Name: "{userprograms}\PC Doctor"' in icons
    assert r'Name: "{userdesktop}\PC Doctor"' in icons
    assert "Tasks: desktopicon" in icons
    assert icons.count(r'Filename: "{app}\python\pythonw.exe"') == 2
    assert icons.count(r'Parameters: "-I ""{app}\app\launcher\start.pyw"""') == 2
    assert (
        "Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Doctor.lnk'" in TRAY
    )
    assert "Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Doctor.lnk'" in TRAY
    assert '$link.Arguments = "-I $Arguments"' in TRAY
    run = _iss_section("Run")
    assert 'Description: "Diagnose this PC now (about 15 minutes)"' in run
    assert "postinstall" in run and "skipifsilent" in run


def test_setup_marks_the_copy_installed_and_the_launcher_reads_it():
    assert 'Source: "INSTALLED.txt"; DestDir: "{app}"' in ISS
    assert (INSTALLER / "INSTALLED.txt").is_file()
    assert "$installedMarker = Join-Path $bundle 'INSTALLED.txt'" in TRAY
    assert "$script:installed = Test-Path -LiteralPath $installedMarker" in TRAY


def test_setup_closes_the_running_launcher_by_its_own_names():
    mutex = re.search(r"TrayMutex = '([^']+)'", ISS).group(1)
    event = re.search(r"QuitEventName = '([^']+)'", ISS).group(1)
    assert f"'{mutex}', [ref]$created" in TRAY
    assert f"'{event}')" in TRAY
    assert "if not ClosePCDoctor then" in _iss_function("PrepareToInstall")
    uninstall = _iss_function("CurUninstallStepChanged")
    assert "usAppMutexCheck" in uninstall and "ClosePCDoctor" in uninstall
    # The launcher quits when asked, as for Quit (server stopped first).
    watch = _function("Watch-Server")
    assert "$script:quitEvent.WaitOne(0)" in watch
    assert watch.index("$script:quitEvent") < watch.index("Exit-Tray")
    # Made only by the launcher that holds the mutex.
    main = TRAY[TRAY.index("$mutex = New-Object System.Threading.Mutex") :]
    assert main.index("exit 0") < main.index("$script:quitEvent = New-Object")


def test_only_one_setup_runs_at_a_time():
    assert re.search(
        r"^SetupMutex=PCDoctorSetup-\S+$", _iss_section("Setup"), re.MULTILINE
    )


def test_setup_waits_for_a_launcher_that_is_just_starting():
    """The launcher holds its mutex a moment before it makes the quit event:
    Setup must not call that a copy too old to be asked."""
    close = _iss_function("ClosePCDoctor")
    assert close.count("OpenEvent(EVENT_MODIFY_STATE, False, QuitEventName)") == 2
    loop = close[close.index("while (Handle = 0)") :]
    assert loop.index("OpenEvent(") < loop.index("if Handle = 0 then")
    main = TRAY[TRAY.index("$mutex = New-Object System.Threading.Mutex") :]
    assert main.index("[ref]$created") < main.index("$script:quitEvent = New-Object")


def test_setup_points_a_zip_copys_start_with_windows_shortcut_here():
    """Upgrading from the zip: the start-with-Windows shortcut started the old
    copy, which then held the mutex, so the installed copy never ran."""
    assert "PointStartupShortcutHere" in _iss_function("CurStepChanged")
    assert "ssPostInstall" in _iss_function("CurStepChanged")
    point = _iss_function("PointStartupShortcutHere")
    assert r"ExpandConstant('{userstartup}\PC Doctor.lnk')" in point
    assert "if not FileExists(Link) then" in point  # never made if there was none
    assert r"ExpandConstant('{app}\python\pythonw.exe')" in point
    assert (
        """'-I "' + ExpandConstant('{app}\\app\\launcher\\start.pyw') + '" --background'"""
        in point
    )
    # The same arguments the window's own start-with-Windows shortcut has.
    assert 'Set-Shortcut $path "`"$startPyw`" --background"' in _function(
        "Switch-Startup"
    )
    test = (INSTALLER / "Test-Installer.ps1").read_text(encoding="ascii")
    assert "the start-with-Windows shortcut now starts the installed copy" in test
    assert "@($menu, $desktop, $startup)" in test


def _iss_function(name: str) -> str:
    start = re.search(rf"^(function|procedure) {name}\b", ISS, re.MULTILINE).start()
    end = ISS.find("\nend;\n", start)
    return ISS[start:end]


def test_uninstall_keeps_the_data_unless_asked_and_deletes_only_its_folders():
    uninstall = _iss_function("CurUninstallStepChanged")
    assert r"ExpandConstant('{localappdata}\PC Doctor')" in uninstall
    assert "not UninstallSilent" in uninstall  # a silent uninstall keeps it
    assert "MB_YESNO or MB_DEFBUTTON2" in uninstall  # No is the default
    assert uninstall.index("MsgBox(") < uninstall.index("DelTree(")
    deletes = _iss_section("UninstallDelete")
    names = re.findall(r'Name: "([^"]+)"', deletes)
    assert names and all(n.startswith("{app}\\") and len(n) > 6 for n in names)
    assert all(re.findall(r'Name: "([^"]+)"', _iss_section("InstallDelete")))
    for name in re.findall(r'Name: "([^"]+)"', _iss_section("InstallDelete")):
        assert name.startswith("{app}\\") and "runs" not in name, name
    # The start-with-Windows shortcut only if it starts this copy.
    assert r"{userstartup}\PC Doctor.lnk" in _iss_function("RemoveStartupShortcut")
    assert "Pos(Target, Contents)" in _iss_function("RemoveStartupShortcut")


def test_an_installed_copy_leaves_its_shortcuts_to_setup():
    shortcuts = _function("Update-Shortcuts")
    assert "if (-not $script:installed)" in shortcuts
    # Start with Windows is still the window's to manage.
    assert shortcuts.rindex("$paths.startup") > shortcuts.index(
        "if (-not $script:installed)"
    )
    assert "Test-InstalledShortcut" in shortcuts


def test_remove_runs_the_uninstaller_for_an_installed_copy():
    remove = _function("Remove-PCDoctor")
    installed = remove[: remove.index("$warning = ")]
    assert "if ($script:installed)" in installed
    assert "-Filter 'unins*.exe'" in installed
    assert "ms-settings:appsfeatures" in installed
    assert "Settings > Apps" in installed
    assert "Remove-Data" not in installed


def test_the_setup_build_uses_the_zips_files_and_its_version():
    build = (INSTALLER / "Build-Installer.ps1").read_text(encoding="ascii")
    assert "ExtractToDirectory($Zip, $work)" in build
    assert '"/DAppVersion=$version"' in build and '"/DBundleDir=$bundle"' in build
    # The version line Build-Portable writes, read the same way here and
    # by the update check.
    assert "'PC Doctor dashboard $version $commit'" in BUILD.replace('"', "'")
    pattern = r"'^PC Doctor dashboard (\d{1,9}(?:\.\d{1,9}){0,3})(?:\s|\z)'"
    assert pattern in build
    assert pattern in _function("Get-BundleVersion")
    # The runner's own Inno Setup 6, else Chocolatey's; only version 6 passes.
    pin = (INSTALLER / "Install-InnoSetup.ps1").read_text(encoding="ascii")
    assert "Inno Setup 6\\ISCC.exe" in pin


def test_ci_and_the_release_build_and_try_the_setup():
    ci = (REPO / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
    release = (REPO / ".github" / "workflows" / "release-dashboard.yml").read_text(
        encoding="utf-8"
    )
    for workflow in (ci, release):
        assert "./launcher/installer/Install-InnoSetup.ps1" in workflow
        assert "./launcher/installer/Build-Installer.ps1" in workflow
        assert "./launcher/installer/Test-Installer.ps1" in workflow
        assert "PCDoctor-Setup-*.exe" in workflow
    assert "Test-Installer.ps1 -Setup $setup.FullName\n" in ci  # with -Check
    attest = release[release.index("attest-build-provenance") :]
    assert "dist/PCDoctor-Setup-*.exe" in attest[: attest.index("- name:")]
    assert "$setupSum" in release and "gh release create" in release
    assert "docs/release-notes/$($env:TAG).md" in release


def test_the_release_version_is_one_number():
    pyproject = (REPO / "api" / "pyproject.toml").read_text(encoding="utf-8")
    init = (REPO / "api" / "pcdoctor_api" / "__init__.py").read_text(encoding="utf-8")
    version = re.search(r'^version = "(.+)"', pyproject, re.MULTILINE).group(1)
    assert f'__version__ = "{version}"' in init
    assert (REPO / "docs" / "release-notes" / f"dashboard-v{version}.md").is_file()


# ---------------------------------------------------------------- update check


def test_the_update_check_asks_github_and_sends_nothing_else():
    assert (
        "$updateApi = 'https://api.github.com/repos/HU3YN/PC-Doctor/releases?per_page=100'"
        in TRAY
    )
    start = _function("Start-UpdateCheck")
    assert "$request.UserAgent = 'PC-Doctor-update-check'" in start
    assert "$request.Timeout = 15000" in start
    assert "BeginInvoke()" in start  # never on the window's own thread
    for leak in ("Authorization", "Headers.Add", "Cookie", "$env:", "COMPUTERNAME"):
        assert leak not in start, leak
    assert "Tls12" in start


def test_the_update_check_opens_only_a_release_page_of_this_repository():
    select = _function("Select-NewerRelease")
    # The page of the release the line names, not another one.
    assert (
        '$url -cne "https://github.com/HU3YN/PC-Doctor/releases/tag/dashboard-v$version"'
        in select
    )
    assert "$release.draft -ne $false" in select
    assert "$release.prerelease -ne $false" in select
    assert "'^dashboard-v(" in select
    assert (
        "'^https://github\\.com/HU3YN/PC-Doctor/releases/tag/dashboard-v[0-9.]+\\z'"
        in select
    )
    assert "Compare-Version" in select
    assert "Start-Process $script:update.url" in _function("New-Window")


def test_the_update_check_is_a_setting_on_by_default_and_daily():
    read = _function("Read-Settings")
    assert "checkUpdates = $true" in read
    assert "'checkUpdates'" in read  # only a real true/false counts
    watch = _function("Watch-Updates")
    assert "$script:settings.checkUpdates" in watch
    assert "AddDays(1)" in watch
    assert "Watch-Updates" in _function("Watch-Server")
    assert "Save-Settings" in _function("Switch-UpdateCheck")
    # A failure is written to the log only, as its kind (never "error:",
    # which CI reads as a launcher error).
    assert (
        "Show-Balloon"
        not in watch[
            watch.index("$status -cne 'ok'") : watch.index(
                "return", watch.index("$status -cne 'ok'")
            )
        ]
    )
    assert "error:" not in watch and "error:" not in _function("Start-UpdateCheck")


def test_the_update_logic_is_covered_by_the_ci_check():
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert "Compare-Version $case[0] $case[1]" in check
    assert "Select-NewerRelease -Releases $answer -Current '1.0.0'" in check
    assert "dashboard-v1.10.0" in check and "dashboard-v1.9.0" in check
    assert '"draft":true' in check and '"prerelease":true' in check
    assert "https://example.com/" in check
    assert '"tag_name":"dashboard-v1.30.0"' in check  # its page is another one's
    assert "dashboard-v1.0.0-rc1" in check
    assert "@('1.0.10', '1.0.9', 1)" in check
    assert '"failed`nHTTP 403"' in check


def test_a_failed_update_check_is_tried_again_in_an_hour():
    """A PC started with Windows is often not online 15 seconds after sign-in,
    and GitHub's limit for requests without a token is per hour: a failure
    must not wait a whole day."""
    watch = _function("Watch-Updates")
    failed = watch[watch.index("$status -cne 'ok'") :]
    failed = failed[: failed.index("return")]
    assert "$script:updateNextAt = (Get-Date).AddHours(1)" in failed
    timeout = watch[watch.index("TotalSeconds -gt 60") :]
    assert "$script:updateNextAt = (Get-Date).AddHours(1)" in timeout


def test_the_update_check_is_documented():
    privacy = (REPO / "docs" / "privacy.md").read_text(encoding="utf-8")
    assert "api.github.com/repos/HU3YN/PC-Doctor/releases" in privacy
    assert "PC-Doctor-update-check" in privacy
    assert "api.github.com" in README
    threat = (REPO / "docs" / "threat-model.md").read_text(encoding="utf-8")
    assert "The update check" in threat and "PC Doctor's Setup" in threat


# ---------------------------------------------------------------- Test center


def test_the_bench_folder_is_the_contracts_and_only_the_server_is_told():
    assert "$benchDir = Join-Path $homeDir 'bench'" in TRAY
    assert "$benchRequests = Join-Path $benchDir 'requests'" in TRAY
    assert "$benchJobs = Join-Path $benchDir 'jobs'" in TRAY
    assert "$benchStatusFile = Join-Path $benchDir 'status.json'" in TRAY
    assert (
        "if ($script:benchReady) { $info.EnvironmentVariables['PCDOCTOR_BENCH_DIR'] = $benchDir }"
        in _function("Start-Server")
    )
    assert "$env:PCDOCTOR_BENCH_DIR" not in TRAY
    # Made by the launcher, user-only from the start, never a link and never
    # open to other accounts; otherwise the Test center stays off.
    init = _function("Initialize-BenchFolder")
    assert "foreach ($folder in @($benchDir, $benchRequests, $benchJobs))" in init
    assert "New-UserOnlyFolder $folder" in init
    assert "ReparsePoint" in init and "Test-FolderOpenToOthers -Folder $folder" in init
    folder = _function("New-UserOnlyFolder")
    assert "SetAccessRuleProtection($true, $false)" in folder
    assert "'S-1-5-18', 'S-1-5-32-544'" in folder
    assert "[System.IO.Directory]::CreateDirectory($Path, $security)" in folder
    # Tests left running hidden by a launcher that was killed are stopped,
    # only by the one launcher (after the mutex), before its server starts.
    assert "'stop'), 'stop')" in init
    main = TRAY[TRAY.index("$mutex = New-Object System.Threading.Mutex") :]
    assert (
        main.index("exit 0")
        < main.index("Initialize-BenchFolder")
        < main.index("Start-Server")
    )
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert check.index("Initialize-BenchFolder") < check.index("Start-Server")


def test_old_job_folders_are_removed_file_by_file():
    """PowerShell 5.1's Remove-Item -Recurse can follow a link: only the
    files a job writes are removed, then the empty folder."""
    remove = _function("Remove-BenchJobFolder")
    assert "-Recurse" not in remove
    assert "[System.IO.Directory]::Delete($Path, $false)" in remove


def _ps_list(body: str, start: str) -> list[str]:
    line = body[body.index(start) :].split("\n", 1)[0]
    return re.findall(r"'([^']+)'", line.split("@(", 1)[1])


def test_requests_take_only_the_contracts_kinds_and_options():
    assert _ps_list(TRAY, "$benchKinds = @(") == [
        "check",
        "disk",
        "network",
        "cpu",
        "power",
        "memory",
        "workup",
        "monitor",
    ]
    assert _ps_list(TRAY, "$benchSteps = @(") == [
        "check",
        "disk",
        "network",
        "cpu",
        "memory",
    ]
    options = _function("ConvertTo-BenchOptions")
    allowed = dict(re.findall(r"'(\w+)' \{ \$allowed = @\(([^)]*)\) \}", options))
    allowed = {k: re.findall(r"'(\w+)'", v) for k, v in allowed.items()}
    assert allowed == {
        "disk": ["drive", "size_mb"],
        "network": ["seconds"],
        "cpu": ["seconds", "temps"],
        "power": ["seconds", "temps"],
        "memory": ["duration"],
        "workup": ["steps", "temps"],
        # Not in the first contract: the monitor reads temperatures only
        # with the driver, so it takes temps too.
        "monitor": ["temps"],
    }
    # check takes no options at all: nothing else is allowed.
    assert "$allowed = @()" in options
    assert "Get-JsonExtraName $Options $allowed" in options
    # The values the Test center offers, nothing else, with exact types.
    assert "@(1024, 4096) -notcontains $size" in options
    assert "@(120, 600, 1800) -notcontains $seconds" in options
    assert "@(60, 120, 300, 600, 900, 1800) -notcontains $seconds" in options
    assert "Get-BenchEnum $duration @('Quick', 'Standard')" in options
    assert "$drive -cnotmatch '^[A-Za-z]\\z'" in options
    assert "$temps -isnot [bool]" in options
    assert "Test-IsJsonInteger $size" in options
    assert "if ($index -le $last)" in options  # in order, each once
    # Field names are matched with their case.
    assert "$property.Name -ceq $Name" in _function("Get-JsonValue")
    assert "$Allowed -cnotcontains $property.Name" in _function("Get-JsonExtraName")


def test_a_request_is_read_once_recent_and_by_its_own_name():
    request = _function("ConvertFrom-BenchRequest")
    assert "$id -cnotmatch $benchIdPattern" in request
    assert (
        "$benchIdPattern = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\z'"
        in TRAY
    )
    assert "$version -ne 1" in request and "$Text.Length -gt 4096" in request
    assert "TotalMinutes) -gt 2" in request
    # A stop has only v, id and action; a start may add kind and options.
    assert "$allowed = @('v', 'id', 'action', 'requested_at')" in request
    assert "$allowed += @('kind', 'options')" in request
    watch = _function("Watch-Requests")
    # The server's .<id>.tmp files are never read; only <id>.json.
    pattern = re.search(r"\$_\.Name -cmatch '([^']+)'", watch).group(1)
    regex = re.compile(pattern.replace("\\z", "\\Z"))
    assert regex.match("6f1c2b8e-3d1a-4f5e-9b7c-1a2b3c4d5e6f.json")
    assert not regex.match(".6f1c2b8e-3d1a-4f5e-9b7c-1a2b3c4d5e6f.tmp")
    assert not regex.match(".6f1c.json")
    assert not regex.match("a.json.tmp")
    # Age by the file's own time (stop requests carry no requested_at).
    assert "($now - $file.LastWriteTimeUtc).TotalMinutes) -gt 2" in watch
    assert watch.index("Remove-Item -LiteralPath $file.FullName") < watch.index(
        "Invoke-BenchRequest"
    )
    assert "ReparsePoint" in watch and "$file.Length -le 4096" in watch
    # The start request's id is the job's id.
    invoke = _function("Invoke-BenchRequest")
    assert "-Id $Request.id -Origin 'app'" in invoke
    assert "Add-BenchRefused" in invoke


def test_no_test_shows_a_console_window():
    hidden = _function("Start-HiddenProcess")
    assert (
        "$info.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden" in hidden
    )
    assert "$info.CreateNoWindow = $true" in hidden
    assert "$info.UseShellExecute = $false" in hidden
    assert "$info.FileName = $powershellExe" in hidden
    # Every test, the workup and the event logs start there.
    assert "Start-HiddenProcess -Arguments $job.command.arguments" in _function(
        "Start-BenchJob"
    )
    assert "Start-HiddenProcess -Arguments $command" in _function("Save-EventLogs")
    # Nothing else starts PowerShell or a .cmd with a window: the only other
    # PowerShell start is the workup's steps, in its own hidden console.
    starts = re.findall(r"Start-Process[^\n]*", TRAY)
    for line in starts:
        assert ".cmd" not in line, line
        if "$powershell" in line or "powershell" in line.lower():
            assert "-NoNewWindow" in line, line
    assert "-Verb RunAs" not in TRAY


def test_the_status_file_has_the_contracts_shape():
    status = _function("Write-BenchStatus")
    keys = re.findall(
        r"^\s+(\w+) = ", status[status.index("$status = [ordered]@{") :], re.MULTILINE
    )
    assert keys[:6] == ["v", "updated_at", "app_version", "busy", "job", "history"]
    assert "-Depth 12 -Compress" in status
    assert "[System.IO.File]::Replace($temporary, $benchStatusFile, $null)" in status
    assert "$every = $(if ($busy) { 0.9 } else { 4.9 })" in status
    job = _function("ConvertTo-BenchJobStatus")
    for key in (
        "id",
        "kind",
        "label",
        "started_at",
        "state",
        "progress",
        "run_id",
        "run_url",
        "error",
        "steps",
    ):
        assert f"{key} = " in job, key
    assert '"/runs/$($Job.runId)"' in job
    assert "'^[A-Za-z0-9_-]{1,64}\\z'" in _function("Test-RunId")
    assert "Test-RunId $answer.run.id" in _function("Watch-Check")
    history = _function("Complete-BenchJob")
    for key in ("id", "kind", "label", "finished_at", "state", "run_id", "run_url"):
        assert f"{key} = " in history, key
    assert "$script:benchHistory.Count -gt 10" in history
    steps = _function("Update-BenchSteps")
    for key in ("id", "label", "state", "run_id", "progress"):
        assert f"{key} = " in steps, key
    states = set(re.findall(r"\{ '(\w+)' \}", steps)) | {"failed"}
    assert states == {"pending", "running", "passed", "skipped", "failed"}
    assert "\"yyyy-MM-dd'T'HH:mm:ss'Z'\"" in _function("Format-BenchTime")
    # Job states: exactly the contract's.
    used = set(re.findall(r"-State '(\w+)'", TRAY)) | set(
        re.findall(r"\$job\.state = '(\w+)'", TRAY)
    )
    used |= set(re.findall(r"'(stopped|done)' \}", TRAY))
    assert used <= {
        "waiting_for_admin",
        "running",
        "uploading",
        "done",
        "failed",
        "stopped",
    }
    assert {"waiting_for_admin", "running", "uploading", "failed", "stopped"} <= used


def test_progress_files_pass_on_only_known_fields():
    live = _function("ConvertTo-BenchLive")
    for name in (
        "mb_s",
        "iops",
        "errors",
        "wifi_signal_pct",
        "last_ms",
        "loss_pct",
        "median_ms",
        "pass",
        "passes_min",
        "pattern",
        "gb_s",
        "gb_tested",
        "threads",
        "units_per_s",
        "cpu_temp_c",
        "cpu_power_w",
        "cpu_clock_mhz",
        "load",
        "step",
        "test",
    ):
        assert f"'{name}'" in live, name
    assert "@('router', '1.1.1.1', '8.8.8.8')" in live
    progress = _function("ConvertTo-BenchProgress")
    assert "Get-PlainText (Get-JsonValue $Object 'phase') 120" in progress
    assert "Get-PlainText (Get-JsonValue $Object 'message') 300" in progress
    assert "'^PCDoctor-[A-Za-z0-9_.-]{1,100}\\.zip\\z'" in progress
    assert "@('ok', 'stopped', 'error')" in progress
    number = _function("Get-BenchNumber")
    assert "IsNaN" in number and "IsInfinity" in number
    read = _function("Read-BenchProgress")
    assert "$item.Length -gt 65536" in read and "ReparsePoint" in read


def test_stop_uses_the_stop_file_and_quitting_stops_a_hidden_test():
    stop = _function("Stop-BenchJob")
    assert "[System.IO.File]::WriteAllText($job.stopFile, 'stop')" in stop
    command = _function("Get-BenchCommand")
    assert (
        "' -ProgressJson \"' + $Job.progressFile + '\" -StopFile \"' + $Job.stopFile + '\"'"
        in command
    )
    assert "Test-ScriptTakesProgress -Path $path" in command
    # The tests never delete the stop file: the launcher does at the end.
    assert "Remove-Item -LiteralPath $Job.stopFile" in _function("Complete-BenchJob")
    assert "if ($script:runningBenchJob) { Stop-BenchJob }" in _function("Exit-Tray")
    assert "-not $script:runningBenchJob" in _function("Confirm-Quit")
    # A hidden monitor never runs for ever.
    assert "-MaxSeconds 43200" in command


def test_the_collector_scripts_take_the_test_center_parameters_when_merged():
    """Test-ScriptTakesProgress looks for these exact declarations; a
    collector from before them runs without live progress."""
    takes = _function("Test-ScriptTakesProgress")
    assert "'\\[string\\]\\$ProgressJson\\b'" in takes
    assert "'\\[string\\]\\$StopFile\\b'" in takes


def test_the_window_is_a_small_launcher_with_the_test_center():
    window = _function("New-Window")
    assert "$ui.diagnose = New-Button 'Diagnose this PC' $true" in window
    assert "$ui.quick = New-Button 'Check this PC' $false" in window
    assert "$ui.open = New-Button 'Open PC Doctor' $false" in window
    assert "$ui.bench = New-Button 'Open the Test center' $false" in window
    assert 'Start-Process "$script:url/bench"' in window
    assert "$ui.stop = New-Button 'Stop the test' $false" in window
    order = window[window.index("foreach ($control in @($title") :]
    assert (
        order.index("$ui.diagnose")
        < order.index("$ui.checkRow")
        < order.index("$ui.workup")
        < order.index("$ui.checkNote")
    )
    assert "Confirm-BenchStop" in window
    assert "Open the Test center" in README


def test_the_ci_check_drives_the_test_center():
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert "ConvertFrom-BenchRequest -Text $text -Now $now" in check
    assert "ConvertTo-BenchProgress (ConvertFrom-Json" in check
    assert "Write-BenchStatus -Force" in check
    for kind in (
        '"kind":"check"',
        '"kind":"workup"',
        '"kind":"cpu"',
        '"kind":"network"',
        '"kind":"monitor"',
    ):
        assert kind in check, kind
    assert '"action":"stop"' in check
    assert "Test-CheckWindowVisible $job.process" in check


def test_a_job_has_its_id_label_and_start_from_the_first_moment():
    """CI, 2026-12-20: the first job's label and start time read empty, so
    the status crashed and the busy message named nobody. Each field is set
    on its own line, and the CI check asserts them right after the start."""
    job = _function("New-BenchJob")
    for key in ("id", "kind", "mode", "label", "origin", "started", "state"):
        assert f"$job['{key}'] = " in job, key
    assert "return @{" not in job
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert (
        "-not $script:runningBenchJob.label -or -not $script:runningBenchJob.started"
        in check
    )


def test_a_job_that_was_never_followed_does_not_stay_busy_for_ever():
    """With no tracker, ReferenceEquals($script:checkRun, $null) is true
    while no check runs: the job never ended and the Test center stayed
    busy. Watch-BenchJob follows it (or fails it) first."""
    bench = _function("Watch-BenchJob")
    guard = bench.index("if (-not $job.tracker) {")
    assert guard < bench.index("[object]::ReferenceEquals($script:checkRun, $tracker)")
    assert "Connect-BenchJob $job" in bench[guard:]
    assert "'PC Doctor lost track of it.'" in bench
    # Connect-BenchJob picks by plain comparisons (no switch on the kind).
    connect = _function("Connect-BenchJob")
    assert "switch" not in connect
    assert "$Job.tracker = $script:checkRun" in connect
    # No answer to the Windows question for 15 minutes: the job fails.
    assert "TotalMinutes -gt 15" in bench and "BeginStop" in bench


def test_hidden_starts_cannot_wait_on_a_prompt():
    for line in re.findall(r"'-NoProfile[^']*-File", TRAY):
        assert line.startswith("'-NoProfile -NonInteractive "), line
    hidden = _function("Start-HiddenProcess")
    # Nothing to wait for without the Windows question: started at once;
    # the runspace only for the elevated start (and the CI check of it).
    assert "if (-not $Elevated -and -not $InRunspace) {" in hidden
    assert "return @{ answer = $answer }" in hidden
    assert "if ($Launch.answer) { return $true }" in _function(
        "Test-HiddenProcessReady"
    )
    assert "Test-HiddenProcessReady $job.launch" in _function("Watch-BenchJob")
    assert "Test-HiddenProcessReady $run.launch" in _function("Watch-EventLogs")
    assert ".launch.handle.IsCompleted" not in TRAY
    # The exit code is kept: the handle is read as soon as it starts.
    assert "$null = $answer.process.Handle" in _function("Receive-HiddenProcess")
    bench = _function("Watch-BenchJob")
    assert "$job.exitCode = $job.process.ExitCode" in bench
    assert "process ended (exit code $($job.exitCode))" in bench


def test_a_failed_test_center_step_tells_ci_what_happened():
    check = TRAY[TRAY.index("if ($Check) {") :]
    diagnosis = check[check.index("function Write-CheckDiagnosis") :]
    diagnosis = diagnosis[: diagnosis.index("function Invoke-CheckTick")]
    for part in (
        "$benchStatusFile",  # status.json
        "Join-Path $benchJobs $Id",  # the job folder
        "progress*.json",  # with its progress files
        "exit code $($j.exitCode)",
        "$launcherLog 40",
        "'collector.log'",
        "$collectorRuns",
        "$logFile 20",
        "Win32_Process",
    ):
        assert part in diagnosis, part
    assert check.count("Write-CheckDiagnosis -Id") >= 3
    assert "Reset-CheckBench -Id $Id" in check
    # The runspace start the elevated tests use is tried on its own.
    assert "-Elevated $false -InRunspace" in check
    # @($null).Count is 1: arrays from the status are counted safely.
    assert "@($status.job.steps).Count" not in check
    assert "Get-CheckCount" in check


def test_no_script_variable_shares_a_name_with_a_script_parameter():
    # PowerShell names are not case-sensitive, and a script parameter is a
    # script-scope variable: [string]$BenchJob made $script:benchJob a string,
    # so every Test center job turned into "System.Collections.Hashtable"
    # (Windows CI, 2026-12-24).
    params = re.search(r"^param\((.*?)^\)", TRAY, re.MULTILINE | re.DOTALL).group(1)
    names = {n.lower() for n in re.findall(r"\$([A-Za-z_][A-Za-z0-9_]*)", params)}
    used = {n.lower() for n in re.findall(r"\$script:([A-Za-z_][A-Za-z0-9_]*)", TRAY)}
    assert names, "the script's param block was not found"
    assert not (names & used), sorted(names & used)


def test_stop_clicked_while_a_whole_result_is_sent_does_not_make_it_stopped():
    """A test whose progress file says how it ended is believed: Stop
    clicked while its finished result was being sent (the "uploading"
    state) used to mark that whole result "stopped"."""
    bench = _function("Watch-BenchJob")
    assert (
        "$stopped = $job.stopping -or ($job.progress -and $job.progress.outcome -eq 'stopped')"
        not in bench
    )
    assert (
        "if ($job.progress -and $job.progress.done) { $stopped = ($job.progress.outcome -eq 'stopped') }"
        in bench
    )
    # A workup is stopped only when a step was cut short or not run.
    assert "-State $(if ($job.stopping) { 'stopped' } else { 'done' })" not in bench
    assert "$_.state -eq 'skipped'" in bench
    assert (
        "-State $(if ($job.stopping -and $cut) { 'stopped' } else { 'done' })" in bench
    )


def test_a_workup_shows_its_steps_while_windows_asks():
    """The Test center shows a workup's steps while it waits for the
    Windows question (the web's waiting_for_admin view has a stepper);
    the job used to have no steps until its process ran."""
    start = _function("Start-BenchJob")
    plan = start.index("$job.plan = Get-WorkupPlan")
    steps = start.index("$job.steps = $pending.ToArray()")
    assert plan < steps < start.index("$job.launch = Start-HiddenProcess")
    assert "state = 'pending'; run_id = $null; progress = $null" in start
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert "the workup's steps at its start read" in check


def test_a_question_answered_after_the_job_gave_up_does_not_run_a_hidden_test():
    """After 15 minutes without an answer the job fails, but Windows can
    still start it if the question is answered later, with nobody following
    it: the stop file is left so it stops at once."""
    bench = _function("Watch-BenchJob")
    gave_up = bench.index("'Nobody answered the Windows question within 15 minutes.'")
    rest = bench[gave_up : bench.index("return", gave_up)]
    assert "[System.IO.File]::WriteAllText($job.stopFile, 'stop')" in rest
    assert "Set-Content -LiteralPath $workupStopFile" in rest


# ---- Diagnose this PC (the main button, and Setup's tick box)


def test_setup_offers_to_diagnose_the_pc_at_once():
    run = _iss_section("Run")
    lines = [line for line in run.splitlines() if line.startswith("Filename:")]
    assert len(lines) == 1
    (diagnose,) = lines
    assert 'Description: "Diagnose this PC now (about 15 minutes)"' in diagnose
    assert 'start.pyw"" --diagnose"' in diagnose
    for line in lines:
        # Ticked (no "unchecked"), never in a silent install, Setup does not wait.
        assert "Flags: postinstall nowait skipifsilent" in line
        assert "unchecked" not in line
        assert 'Filename: "{app}\\python\\pythonw.exe"' in line
    assert "--diagnose" in load_start().SWITCHES


def test_the_diagnosis_is_the_workup_with_the_usual_settings():
    steps = _function("Get-DiagnoseSteps")
    assert "@('check', 'disk', 'network', 'cpu', 'memory')" in steps
    assert "@('check', 'network', 'cpu', 'memory')" in steps
    start = _function("Start-Diagnosis")
    assert (
        "Start-BenchJob -Mode 'workup' -Options @{ steps = $steps; temps = $true; diagnose = $true } -Origin 'window'"
        in start
    )
    assert "Get-DiagnoseSteps -DiskReady (Test-SystemDriveTestable)" in start
    # The disk step only with the room the disk test needs.
    assert "-ge [int64]8GB" in _function("Test-SystemDriveTestable")
    # The steps are ones the Test center's workup takes, in its order.
    order = ["check", "disk", "network", "cpu", "memory"]
    for found in re.findall(r"@\(('[a-z]+'(?:, '[a-z]+')*)\)", steps):
        names = [name.strip("'") for name in found.split(", ")]
        assert names == [name for name in order if name in names]
    # Its name in the window and the Test center.
    assert "if ($Options.diagnose) { return 'PC diagnosis' }" in _function(
        "Get-BenchLabel"
    )
    # A Test center request cannot make itself a diagnosis.
    assert "'workup' { $allowed = @('steps', 'temps') }" in _function(
        "ConvertTo-BenchOptions"
    )


def test_the_diagnosis_asks_only_when_clicked():
    start = _function("Start-Diagnosis")
    auto = start[start.index("if ($Auto) {") : start.index("} else {")]
    assert "MessageBox" not in auto and "Test-CheckBusy" not in auto
    assert "Get-BusyReason" in auto and "Get-BenchRefusal -Kind 'workup'" in auto
    clicked = start[start.index("} else {") : start.index("$steps = Get-DiagnoseSteps")]
    assert "Show-BenchRefusal -Kind 'workup'" in clicked
    assert "[System.Windows.Forms.DialogResult]::OK" in clicked
    # Started by itself and refused: said in the window, no dialog waits.
    failed = start[start.index("if ($problem) {") :]
    assert "$script:diagnoseProblem = [string]$problem" in failed
    assert "$script:diagnoseProblem" in _function("Update-Menu")
    # Running already: show it, never a second one.
    assert start.index(
        "if (Test-DiagnoseJob $script:runningBenchJob) { Open-Page '/bench'; return $null }"
    ) < start.index("Start-BenchJob")
    assert "Open-Page '/bench?diagnosing=1'" in start


def test_setup_diagnose_starts_once_the_server_answers():
    params = re.search(r"^param\((.*?)^\)", TRAY, re.MULTILINE | re.DOTALL).group(1)
    assert "[switch]$Diagnose" in params
    main = TRAY[TRAY.index("$mutex = New-Object System.Threading.Mutex") :]
    assert "if ($Diagnose) { $script:diagnosePending = $true }" in main
    assert "if (-not $Background -or $Diagnose) { Show-Window }" in main
    watch = _function("Watch-Server")
    assert "if ($script:diagnosePending -and $script:state -eq 'running') {" in watch
    assert "$null = Start-Diagnosis -Auto" in watch
    # It opens the Test center, not the dashboard's front page as well.
    assert "-and -not $script:diagnosePending) { Open-Dashboard }" in watch
    # A second start with -Diagnose asks the running one, by the event the
    # running one makes right after taking the mutex.
    name = "'Local\\PCDoctorDiagnose'"
    assert (
        f"[System.Threading.EventWaitHandle]::TryOpenExisting({name}, [ref]$existing)"
        in main
    )
    made = main.index(f"[System.Threading.EventResetMode]::AutoReset, {name})")
    assert main.index("exit 0") < made < main.index("New-Tray")
    assert "$script:diagnoseEvent.WaitOne(0)" in watch
    assert watch.index("$script:diagnoseEvent.WaitOne(0)") < watch.index(
        "$script:diagnosePending -and"
    )


def test_the_end_of_a_diagnosis_opens_the_health_summary():
    path = _function("Get-HealthPath")
    assert '"/r/$ShareKey/health?sent=1"' in path
    assert '"/runs/$RunId/health"' in path
    assert "'^[A-Za-z0-9_-]{16,200}\\z'" in path and "Test-RunId $RunId" in path
    result = _function("Get-WorkupResultPath")
    assert "if ($step.id -eq 'check') { break }" in result
    assert "return '/'" in result
    # Every result keeps its customer link (the window sends without a
    # sign-in), and each workup step carries it to the end.
    watch = _function("Watch-Check")
    assert "$job.shareKey = [string]$answer.share_key" in watch
    assert "$step.shareKey = [string]$job.shareKey" in _function("Watch-Workup")
    # The window's own Check this PC opens the summary too; its tests and
    # the game capture still open their run.
    assert (
        "if ($job.bench -and $job.bench.mode -eq 'check') { Open-Page (Get-HealthPath"
        in watch
    )
    # Nothing opens in the browser during the CI check.
    assert (
        "if ($Check.IsPresent) { $script:checkOpened.Add($Path); return }"
        in _function("Open-Page")
    )
    assert "-or $Check) { return }" in _function("Show-Window")


def test_the_window_says_when_the_browser_needs_the_account_first():
    note = _function("Get-DiagnoseNote")
    assert "if (Test-AccountNeeded)" in note
    assert "once you have made your account" in note
    assert "Test-DiagnoseJob $job" in _function("Get-BenchNote")
    account = _function("Test-AccountNeeded")
    assert "/api/auth/status" in account and ".setup_needed" in account
    assert "-lt 20" in account


def test_the_ci_check_starts_and_stops_a_diagnosis():
    check = TRAY[TRAY.index("if ($Check) {") :]
    for text in (
        "Start-Diagnosis -Auto",
        "Get-HealthPath -RunId",
        "Get-WorkupResultPath -Steps $resultSteps",
        "'/bench?diagnosing=1'",
        "Test-CheckJob -Id $diagnosis.id",
        "once you have made your account",
    ):
        assert text in check, text
    # After the Test center's tests run without elevation.
    assert check.index("$env:PCDOCTOR_NO_ELEVATE = '1'") < check.index(
        "Start-Diagnosis -Auto"
    )


def test_the_readmes_start_with_the_download():
    readme = (REPO / "README.md").read_text(encoding="utf-8")
    top = readme[: readme.index("## How it works")]
    assert "## Download" in top
    assert "https://github.com/HU3YN/PC-Doctor/releases/latest" in top
    assert "Diagnose this PC now" in top and "More info" in top
    assert "DOWNLOAD AND DIAGNOSE" in README[: README.index("INSTALL WITH SETUP")]
    assert "Diagnose this PC now" in README


def test_a_workup_steps_uploads_carry_the_workups_id_as_session():
    """The server groups the runs of one workup or diagnosis by the upload's
    session field; anything but its format is a 422 that fails the upload."""
    assert "'^[0-9a-f-]{36}\\z'" in _function("Get-UploadSession")
    step = _function("Start-WorkupStep")
    assert (
        "if ($w.bench) { $job.session = Get-UploadSession ([string]$w.bench.id) }"
        in step
    )
    watch = _function("Watch-Check")
    assert "$session = Get-UploadSession ([string]$job.session)" in watch
    assert (
        "if ($session) { $content.Add((New-Object System.Net.Http.StringContent($session)), 'session') }"
        in watch
    )
    assert (
        watch.index("$content.Add($file, 'file'")
        < watch.index("'session')")
        < watch.index("PostAsync(")
    )
    check = TRAY[TRAY.index("if ($Check) {") :]
    assert "Get-UploadSession $sessionId" in check
