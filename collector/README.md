# Collector

A read-only PowerShell script that gathers a PC's hardware health and
performance data into one folder. It changes nothing on the PC, with one
exception: a capture can install a temperature driver, but only if you say
yes (or pass `-InstallTemperatureDriver`), and it removes it when the capture
ends (see "CPU temperature" below). It works from a USB stick, with no internet, on any Windows 10 or
11 PC (Windows PowerShell 5.1 or PowerShell 7).

## Use it

1. Copy this `collector` folder to the PC (or a USB stick). The zip from a
   release or from a PC Doctor server is this folder with PresentMon already
   inside.
2. Double-click **`PCDoctor.cmd`**. Windows asks for administrator rights -
   needed for disk health counters and frame times.
3. Choose:
   - **Quick health check** (well under a minute: 4 seconds on the owner's
     PC, 2026-11-15): specs, crash and hardware events from the last 30
     days, disk health, and what to know before a repair (BitLocker,
     activation, System Restore, TPM and Secure Boot; from 1.0.9).
   - **Performance capture** (5 minutes): the same, plus frame times and
     sensor readings while a game or stress test runs. Start the game first.
     If nothing is running, the collector says so and waits (see below).
4. When it finishes, the `runs` folder opens with the new
   `PCDoctor-run-....zip` already selected (from 1.0.5): drag it onto the
   dashboard or send it to whoever checks the PC.

Windows may warn about a downloaded script the first time ("Windows protected
your PC" > More info > Run anyway). The script is unsigned for now.

The console also prints the red flags straight away (blue-screen stop codes,
unexpected shutdowns, disk errors), so you get something even with no
dashboard to hand.

## Check your copy before running it

The collector asks for administrator rights, so make sure it is the real
one. Each collector release on GitHub (tags `collector-v...`) has an
attestation: a signed record that GitHub's release workflow built that exact
file from this repository.

```bash
gh attestation verify PCDoctor-collector.zip --repo HU3YN/PC-Doctor
```

Without `gh`, compare the file's hash with the one on the release page (open
the page over HTTPS yourself, not through a link from somewhere else):

```powershell
Get-FileHash .\PCDoctor-collector.zip -Algorithm SHA256
```

A PC Doctor server serves the same bytes for the same version, and its **Get
the collector** page shows the hash. (A server that does not have PresentMon
offers a zip without it, with a different hash; the page says so.)

The zip contains one program that is not ours: Intel's PresentMon, as
`tools\PresentMon-2.6.0-x64.exe`, unmodified, with Intel's licence (MIT) in
`PresentMon-LICENSE.txt`. The build puts it in only if its SHA-256 is the one
pinned in `Get-Tools.ps1`, and the collector runs it only if it carries
Intel's signature.

## For a capture: two tools

| For | Tool | Set-up |
|---|---|---|
| Frame times | Intel PresentMon | None: it is in the zip. A copy without it (a git checkout) fetches it at the first capture - see below |
| CPU temperature | LibreHardwareMonitor, or the temporary driver below | Either start LibreHardwareMonitor yourself (**Options > Remote Web Server > Run**, leave it running; the collector uses it first), or answer yes when the collector offers the temporary driver |

A graphics card's temperature needs nothing extra. An NVIDIA card's comes
from `nvidia-smi`, which the driver installs. The collector runs it only if
it is signed by NVIDIA, or signed through Microsoft's hardware program (the
WHQL catalog) with "NVIDIA Corporation" as its company. It looks in
`System32` and in the NVIDIA driver's folder in the driver store. When none
is usable, `collector.log` lists what was found, with its signature, on lines
starting `nvidia-smi:`. On AMD and Intel
graphics (or when `nvidia-smi` gives nothing) the collector reads the GPU
temperature, and the fan speed where the driver reports one, from Windows' own
graphics-adapter counters - the source of Task Manager's GPU temperature
(Windows 10 1803 or later, `D3DKMTQueryAdapterInfo` in gdi32.dll). It follows
the busiest adapter; a driver that reports 0 there gives no reading. Such runs
keep `sensors.source` = `windows`, so the source of `gpu_temp_c` is not named
in the manifest. Not yet proven on a real AMD or Intel GPU.

### CPU temperature: the temporary driver

Windows does not give CPU temperature to ordinary programs. When
LibreHardwareMonitor is not running and the collector runs as administrator
in Capture mode, it can read it through a driver:

- If PawnIO is already installed on the PC, the collector uses it and leaves it
  alone.
- Otherwise it asks: "Install it for this capture? [y/N]". The default is no.
  Close games with anti-cheat first.
- A copy from git has the pins but not the files. After a yes, the collector
  fetches them itself (`Get-TemperatureTools.ps1`): PawnIO's installer from
  github.com and the libraries from nuget.org, every file pinned by SHA-256.
  Nothing about the PC is sent. `-NoDownload` switches this off. A release
  zip already has the files and fetches nothing.
- `-InstallTemperatureDriver` installs without asking (for unattended runs).
  `-NoTemperatureDriver` never offers it.

What is used: PawnIO 2.2.0.0 by namazso (`tools\PawnIO_setup.exe`, GPL-2.0,
unmodified) and LibreHardwareMonitorLib 0.9.6 with 13 other libraries
(`tools\lhm`, MPL-2.0; licences in `licences\`). Every file is pinned by
SHA-256 in `temperature-tools.json` and checked again before use, and the
installer must also carry namazso's signature. If any check fails, none of
them is used. Sensors are read in a separate Windows PowerShell 5.1 process.

When the capture ends (also on Ctrl+C) the collector removes what it
installed: PawnIO's own uninstaller, then the leftover driver package and the
stopped service (`pnputil`, `sc delete`), and checks nothing is left. If the
window is closed mid-capture, a marker in the registry
(`HKLM\SOFTWARE\PCDoctor\PawnIOInstalledByCollector`, written before the
installer starts, writable only by administrators) lets the next run as
administrator remove it. The installer, the libraries, the reader and
PresentMon run only from copies in a folder that only administrators can
open, checked again there. The manifest records what happened in
`capture.temperature_driver`.

Every capture also measures its own cost (CPU time and memory of the
collector, PresentMon and the temperature reader) and prints it at the end; it
is recorded in `capture.overhead`.

To remove it by hand: Settings > Apps > Installed apps > PawnIO > Uninstall.

Proven on the owner's PC (2026-12-01, a Ryzen 7 9800X3D with Memory
Integrity on): the driver installed, the CPU temperature was read (46.5-54.0
C) and the driver was removed, with nothing left. Not yet proven: games with
anti-cheat, and Intel CPUs. See
[docs/testing.md](../docs/testing.md#what-only-the-owner-can-prove) and
[docs/threat-model.md](../docs/threat-model.md).

Without them a capture still records what Windows itself can report (CPU and
GPU load, CPU speed, RAM use, the GPU temperature where Windows' adapter
counters have one, and an NVIDIA card's temperature and power) and
says clearly what is missing.

### When PresentMon is not in the folder

A copy from git has no `tools\PresentMon-...-x64.exe`. At the first capture
the collector runs `Get-Tools.ps1` itself: one download from github.com
(Intel's release), kept only if its SHA-256 is the pinned one and it carries
Intel's signature, given up after 60 seconds. The file stays in `tools\` and
travels with the folder. With no internet the capture goes ahead without
frame times and says so. `-NoDownload` switches the download off. You can
still run `Get-Tools.ps1` by hand beforehand, but you do not have to.

### What happens when a capture starts

After the countdown the collector takes three load readings. The PC counts as
under load when the graphics card is at 30% or more, or the CPU at 50% or
more (the middle reading of the three), or when a program (not a Windows
shell process, the console or a game launcher) is drawing with the graphics
card at 1% or more of its 3D engine - a game capped at 60 fps can sit at 5%
load and still be running. From 1.0.3, while a program is drawing, it must
also be the window in front in most readings: a game loading behind the
console window does not start the capture, whatever the load. From 1.0.5
there are exceptions: a busy CPU with a quiet graphics card counts as a
stress test even while something draws behind it, and with no window in
front (a locked PC) or a Store app's window in front, which window is in
front counts as not known and the check is skipped. If it is idle,
or the game is not in front, the collector says so
and waits up to 3 minutes for a game or stress test to start or for the game
to come to the front, showing the time left; press Enter only to capture
anyway. A game behind the console window can look idle (GTA V stops drawing
there), so switch to it during the countdown. If the PC is still idle, the run carries a warning, because
the performance checks then have nothing to judge. With `-NonInteractive`
nothing waits. The readings are saved in `manifest.json` under
`capture.load_at_start`.

You do not pick the game. After the capture, the collector keeps the frames
of the program that kept the GPU busiest (PresentMon's GPU time per frame,
added up) and is not part of the Windows shell or a game launcher or overlay
such as SocialClubHelper.exe, Steam or Discord (`-Process game.exe` names it
yourself). Not the program with the most frames: a game held to 165 FPS draws
fewer frames than a browser redrawing at a 360 Hz refresh rate, and until
2026-12-02 the browser won. When PresentMon recorded no GPU time, the most
frames decides. It also stores, per second, only a
yes/no for whether the game's window was in front, so alt-tabbing is not
mistaken for a freeze.

## Memory test

Double-click **`MemoryTest.cmd`** (or use **Memory test** in the PC Doctor
window). Like `PCDoctor.cmd` it asks Windows for administrator rights. Then
choose:

- **Quick**: whole passes of every pattern until at least 3 minutes have run
  (one pass over 14 GB takes under 10 seconds on a DDR5 desktop, too short
  to be good evidence).
- **Standard**: whole passes until at least 15 minutes and three passes have
  run.
- **Until I stop it**: passes until you press Q, Esc or Ctrl+C.
- **Windows memory test at next restart**: opens Windows Memory Diagnostic
  (`mdsched.exe`). It has no documented switch to book the test without its
  window, so PC Doctor explains its two buttons: "Restart now and check for
  problems" restarts at once, "Check for problems the next time I start my
  computer" waits. F1 during that test offers the Extended test. The result
  shows after you sign in and goes to the event log, where the next check
  reads it (`memory.diagnostic_failed`).

What the test from Windows does (`Test-PCDoctorMemory.ps1`, the test itself
in C# in `PCDoctorMemoryTest.psm1`, compiled when it starts; nothing is
downloaded):

- It keeps 1 GB or 15% of the RAM free, whichever is larger, and takes the
  rest of the free memory in 64 MB chunks. It writes to every page at once
  and tries to lock the chunks in RAM so none of them goes to the page file
  (Windows may refuse; the result says whether it worked). If another program
  needs memory while it runs and free memory falls under half the reserve, it
  gives chunks back.
- Each pass runs these patterns over every chunk, on every CPU thread, and
  reads each one back: solid zeros, solid ones, checkerboard (0101... and
  1010... in alternate 64-bit words) and its inverse, walking ones and
  walking zeros (one bit set or clear per word, moving one place per word and
  per pass), own address (each word holds its own offset) and its inverse,
  moving inversions (fill, then upward read-and-invert, downward
  read-and-invert, final read; the starting value changes by pass), and a
  seeded random pattern written in one sweep and checked in a second.
- Every failed read is counted; the first 200 are kept with the pass,
  pattern, value written, value read, the bits that differ and the offset in
  the test area.
- The console shows percent, pass, pattern, speed (GB/s) and errors so far;
  the PC Doctor window shows the same line.

The result is a run like any other (`manifest.json` with `memory_test`, see
[docs/run-format.md](../docs/run-format.md), and `specs.json` for the RAM
modules and their speeds) in the `runs` folder, as
`PCDoctor-memtest-....zip`. From the PC Doctor window it is sent to the
dashboard and opens in the browser; from `MemoryTest.cmd` it is sent only if
the copy has a `send-to.txt` and you say yes, or with `-UploadUrl`.

What a result means: errors are strong evidence of a bad stick or slot, or of
memory settings the PC cannot run (XMP/EXPO, an overclock). A clean result is
good evidence, not proof: a test inside Windows cannot reach the memory
Windows itself is using, so it can miss a fault there. Windows Memory
Diagnostic at the next restart covers that part.

How long it takes depends on the RAM size and speed; it has not been timed
on a real PC yet. `-MaxMegabytes 2048` tests less, for a quick look.

```powershell
.\Test-PCDoctorMemory.ps1 -Duration Quick
.\Test-PCDoctorMemory.ps1 -Duration Standard -UploadUrl http://192.168.1.20:8080
.\Test-PCDoctorMemory.ps1 -BootTest                    # Windows Memory Diagnostic
```

## Disk test

Double-click **`DiskTest.cmd`** (or use **Disk test** in the PC Doctor
window, which asks for the drive and 1 GB or 4 GB). Like `PCDoctor.cmd` it asks Windows for administrator rights
(the drive's wear, temperature and error counters need them; the speed test
also runs without). It lists the drives and asks which one to test (Enter
for the Windows drive).

What it does (`Test-PCDoctorDisk.ps1`, the test itself in C# in
`PCDoctorDiskTest.psm1`, compiled when it starts; nothing is downloaded):

- It reads the PC specs and every disk's health, as a check does (the same
  functions), and shows the chosen drive's model, kind (SSD or hard disk,
  NVMe, SATA or USB), temperature, wear, hours and error counters.
- It refuses a drive with less free space than three times the test file
  plus 5 GB (then only the health is in the run), a network drive and a
  CD/DVD drive.
- It creates a new folder `PCDoctor-disktest-<random>` at the root of the
  drive and one new file in it (1 GB, `-SizeMB` to change), and writes the
  file once. It never opens a file it did not create: the file is created
  new (an existing one makes it stop), only ever reached through its own
  handles afterwards, and opened so that Windows deletes it when it is
  closed, so even closing the window or killing the process leaves no test
  file. The empty folder is removed at the end, or by the next disk test.
- Then six tests, 10 seconds each (`-Seconds`): sequential read and write in
  1 MiB blocks, random 4 KiB reads and writes one at a time (QD1), and the
  same with 32 at a time (QD32, one thread each; `-NoQueueDepth32` leaves
  them out). Every read and write bypasses Windows' file cache and every
  write goes straight to the drive, so the drive itself is measured; that
  makes writes slower than a benchmark that lets the drive cache them. Each
  test gives MB/s, IOPS and latency (median and 99th percentile).
- Every 4 KiB block of the file starts with a tag made from its place in the
  file, and every read checks it: a drive that returns the wrong data is
  caught.
- Q or Esc stops early; the result so far is kept.

The result is a run (`manifest.json` with `disk_test`, see
[docs/run-format.md](../docs/run-format.md), `specs.json`, `disks.json`) in
the `runs` folder, as `PCDoctor-disktest-....zip`. It is sent only if the
copy has a `send-to.txt` and you say yes, or with `-UploadUrl`; then the
diagnosis opens in the browser. The diagnosis compares the speeds with what
the slowest working drive of that kind does (`storage.slow_disk`), reports
wrong data or a drive that refused a request (`storage.disk_test_errors`),
and the usual health checks read `disks.json`. The run page shows the
numbers in a "Disk test" table.

```powershell
.\Test-PCDoctorDisk.ps1 -Drive D
.\Test-PCDoctorDisk.ps1 -Drive C -SizeMB 4096 -Seconds 20 -UploadUrl http://192.168.1.20:8080
```

It has not been run on a real PC yet (only in CI on GitHub's runner).

## Network test

For "my internet is slow" and "the Wi-Fi drops" jobs. Double-click
**`NetworkTest.cmd`**. It needs no administrator rights, so Windows does not
ask. Choose 2 minutes (a quick look), 10 or 30 minutes (to catch drops that
come and go), or pass `-Seconds`.

What it does (`Test-PCDoctorNetwork.ps1`, the functions in
`PCDoctorNetworkTest.psm1`; nothing is downloaded):

- Once a second it pings, at the same time, the router (the PC's default
  gateway) and `1.1.1.1` and `8.8.8.8` (Cloudflare's and Google's public DNS
  servers, by IP address), with `System.Net.NetworkInformation.Ping`. A reply
  slower than 1.5 s counts as lost. Per target it keeps sent, lost, minimum,
  median, 95th percentile and maximum time, jitter (the average change from
  one reply to the next) and the runs of lost pings in a row.
- At the end it times 5 DNS lookups of `www.msftconnecttest.com` (the name
  Windows' own internet check asks for), sent straight to the PC's DNS
  server so Windows' cache does not answer them.
- It reads the adapter that carries the default route: Wi-Fi or Ethernet,
  model, link speed, driver version and date (`Get-NetAdapter`, or
  `Win32_PnPSignedDriver` on older Windows). For Wi-Fi it reads
  `netsh wlan show interfaces` (from System32) every 10 seconds: signal %,
  RSSI (newer Windows), band, channel, radio type, link rate, and how often
  the PC changed access point.
- netsh is translated into the language of Windows. Its lines are read by
  their English names; on Windows in another language only the signal % is
  read, and the result says so. On Windows 11 24H2 and later netsh only
  gives Wi-Fi details to programs allowed to use the location: if it gives
  none, the result says to turn on Settings > Privacy & security > Location
  and "Let desktop apps access your location".
- It contacts the router, the two public hosts and the PC's DNS server and
  nothing else. The result never holds the Wi-Fi network's name (SSID), the
  access point's address (BSSID), the MAC address or any IP address.
- Q or Esc stops it early; the result so far is kept.

The result is a run (`manifest.json` with `network_test`, see
[docs/run-format.md](../docs/run-format.md), and `specs.json`) in the `runs`
folder as `PCDoctor-nettest-....zip`. It is sent only if the copy has a
`send-to.txt` and you say yes, or with `-UploadUrl`; it then opens in the
browser (the window is not elevated, so it opens the link itself).

What a result means: lost pings or slow replies to the router are a problem
inside the house (Wi-Fi signal, a cable, the adapter or its driver); a clean
router with losses to the internet points at the modem, the line or the ISP.
The diagnosis on the dashboard gives the steps and the numbers to quote to
the ISP.

```powershell
.\Test-PCDoctorNetwork.ps1                      # asks how long
.\Test-PCDoctorNetwork.ps1 -Seconds 600 -UploadUrl http://192.168.1.20:8080
.\Test-PCDoctorNetwork.ps1 -Seconds 120 -NonInteractive -NoSpecs
```

In the PC Doctor window, **Network test** asks 2, 10 or 30 minutes, starts
`NetworkTest.cmd -Seconds N -NonInteractive` (not elevated), shows the line
in `runs\network-test-progress.txt` while it runs, and sends the new
`PCDoctor-nettest-*.zip` to the dashboard, where the diagnosis opens.

## The live monitor and the CPU load test

`Watch-PCDoctor.ps1` (from 1.0.9) shows this PC's temperatures, loads,
clocks and power once a second, like NZXT CAM, until you press Q, press
Ctrl+C or close the window. It reads the sensors the same way as a capture
(LibreHardwareMonitor, the temporary driver after a yes, or Windows' own
counters) and removes the driver when it stops. Closing the window also
removes it: a hidden helper started with the monitor waits for it to end.

The portable dashboard's PC Doctor window starts it with **Monitor this PC**
(as administrator, like Check this PC) and opens the live page in the
browser; the monitor sends the readings there (`-LiveUrl`): the named
readings every second, the full sensor list every 2 seconds.

Keys in its window: **L** starts a CPU load test, **P** a power test, **S**
stops a test early, **Q** quits. The load test puts every CPU thread at full
load with arithmetic whose answer is known and checks every result: a wrong
answer means the CPU (or its overclock, undervolt, memory or power) is not
stable. The power test is the same while you run the graphics load test on
the live page, and records the CPU and GPU power peaks. When the test ends
(5 minutes by default, `-LoadSeconds`), it is saved as a run,
`runs\PCDoctor-stress-<date>.zip` (mode `stress`, no frame times), with the
score (work units per second, in all and per thread) and the error count in
`manifest.json` (`stress_test`, see docs/run-format.md). The PC Doctor window
uploads it and opens the diagnosis: the heat and throttling checks judge the
readings, and `cpu.stress_errors` the errors. The score and the error count
also appear on the dashboard's Monitor page, under the session's load test
results. The load (version 2, from 2026-12-19) keeps every floating-point
unit busy: each thread turns 1024 pairs of numbers and mixes 2048 integers
in its own 16 KB, with the widest vector instructions this PowerShell can
use (`vector`: `Vector<T>`, 8 numbers per instruction with AVX2; `vector4`:
SSE, 4; `scalar`: plain code), and the monitor names the one it uses when
the test starts. Windows PowerShell 5.1 (the PC Doctor window) has no
`Vector<T>` of its own: from 1.0.10 it takes it from
`tools\lhm\System.Numerics.Vectors.dll`, which the zip already carries for the
temperature reader (package 4.6.1, MIT), after checking it against its
SHA-256 in `temperature-tools.json`. A copy without it (from git, before the
temperature files are fetched) runs `vector4`. The score is only comparable between runs of the same load
test version and kernel (`load_version` and `load` in `stress_test`).

```powershell
.\Watch-PCDoctor.ps1                                         # readings in this window only
.\Watch-PCDoctor.ps1 -LoadTest Cpu -LoadSeconds 600 -UploadUrl http://192.168.1.20:8080
```

The monitor never opens a browser (it may run as administrator).

## Sending the result back

A collector downloaded from a PC Doctor dashboard on another PC has a
`send-to.txt` with that dashboard's address. It asks "Send the result to
... ? [Y/n]" before it starts; with a yes it uploads the run at the end and
the private diagnosis opens in the browser. The browser is opened by the
first `PCDoctor.cmd` window, which is not elevated, never by the
administrator window. No `send-to.txt`, a no, or `-NonInteractive`: nothing
is sent, and the zip stays in the `runs` folder.

## From the command line

```powershell
.\Collect-PCDoctor.ps1 -Mode Quick
.\Collect-PCDoctor.ps1 -Mode Capture -Seconds 300 -Label "after repaste" -Process game.exe
.\Collect-PCDoctor.ps1 -Mode Quick -UploadUrl http://192.168.1.20:8080   # send it straight to the dashboard
.\Collect-PCDoctor.ps1 -Mode Capture -NoDownload                         # never fetch PresentMon, even if it is missing
.\Collect-PCDoctor.ps1 -Mode Capture -InstallTemperatureDriver           # install the temperature driver without asking
.\Collect-PCDoctor.ps1 -Mode Capture -NoTemperatureDriver                # never offer it
.\Watch-PCDoctor.ps1 -InstallTemperatureDriver                            # live readings, with CPU temperature
Get-Help .\Collect-PCDoctor.ps1 -Full
```

## From the PC Doctor window (hidden window, progress in the app)

The PC Doctor window's Test center starts each test with a hidden window and
shows its progress itself, so no console appears (Windows still asks for
administrator rights where a test needs them). It passes two parameters that
every test script takes; they do nothing when left out:

- `-ProgressJson <file>`: where the test is, written about once a second as a
  small JSON file (only fixed words and numbers; never a name, path or
  address). The last write says how it ended and names the zip. The format is
  in docs/run-format.md, "Progress file".
- `-StopFile <file>`: once that file exists the test stops as if its stop key
  was pressed, and the result so far is still saved.

```powershell
.\Test-PCDoctorDisk.ps1 -Drive C -NonInteractive -ProgressJson $env:TEMP\p.json -StopFile $env:TEMP\stop
.\Watch-PCDoctor.ps1 -LoadTest Cpu -LoadSeconds 300 -ExitAfterTest -NonInteractive -ProgressJson $env:TEMP\p.json -StopFile $env:TEMP\stop
```

With `-NonInteractive` nothing reads the keyboard in a way that can fail or
wait in a hidden window.

## More from the event log (only when you ask)

The normal run reads only the hardware events listed in
[docs/privacy.md](../docs/privacy.md). Two options read more (from 1.0.9):

```powershell
.\PCDoctor.cmd -AllEvents                           # also every error and warning, in the run
.\PCDoctor.cmd -Mode Quick -ExportEventLogs         # also save the full logs as .evtx, kept on this PC
.\PCDoctor.cmd -EventLogsOnly -WholeEventLogs       # only save the full logs, no run
```

- **`-AllEvents`** puts `events_all.json` in the run: every critical, error
  and warning event from the System, Application and Setup logs in the last
  `-EventDays` days (at most 2,000, the newest), messages scrubbed of paths
  and names and cut to 600 characters. The run page shows them under **Event
  log**, closed by default, with filters, counts per source and id, a plain
  line for events PC Doctor knows and a mark on the ones the diagnosis used.
  It is uploaded with the run.
- **`-ExportEventLogs`** saves the System, Application and Setup logs as
  `.evtx` files (open them in Event Viewer: Action > Open Saved Log) into a
  new `PCDoctor-eventlogs-<date>-<time>` folder in the `runs` folder, which
  opens afterwards. The last `-EventDays` days (30), or the whole logs with
  `-WholeEventLogs`. `-EventLogsOnly` does only that. The PC Doctor window's
  **Save event logs** button runs `-EventLogsOnly`.
- The `.evtx` files are Windows' own, not scrubbed: they hold user names,
  program and file paths and more. They stay on the PC: never in the zip,
  never uploaded. Delete them when the job is done. The Security log is not
  saved.

## What it reads

On a laptop, a check also runs Windows' own battery report
(`powercfg /batteryreport /xml`, through `PCDoctorBattery.psm1`), keeps the
battery's numbers and deletes the report; the serial number and the
computer name in it are never kept.

Every check also lists what starts with Windows (Run and RunOnce keys,
Startup folders, logon and boot tasks, non-Microsoft Automatic services) and
the busiest programs over one second, through `PCDoctorStartup.psm1`. Only
program file names are kept, never a folder, command line or user name.

Exactly what is listed in [docs/privacy.md](../docs/privacy.md) - and never a
computer name, user name, serial number or the name of anyone's file
(program file names of startup items and busy programs are kept). Every output file is
plain text you can open in Notepad.

## Working on it

```powershell
Invoke-Pester collector/tests                                # unit tests
collector/tests/Invoke-IntegrationTest.ps1 -Mode Quick       # runs the real collector and checks the output
Invoke-ScriptAnalyzer -Path collector -Recurse -Settings collector/PSScriptAnalyzerSettings.psd1
```

Keep the scripts plain ASCII: Windows PowerShell 5.1 misreads UTF-8 without a
byte-order mark. CI checks this, and runs all of the above on real Windows.
