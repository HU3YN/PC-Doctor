# Collector v1.0.0 - release notes (DRAFT)

DRAFT. Not approved for release. The owner has not yet decided to publish.
The text below is the human part to paste above (or extend) the notes that
`.github/workflows/release-collector.yml` generates (SHA-256, verify command,
PresentMon and temperature-tool paragraphs). Before tagging:

- The workflow refuses a tag that does not match `$script:CollectorVersion`
  in `collector/PCDoctorCollector.psm1`, which is still `0.1.0`. Bump it to
  `1.0.0` first, or change the tag.
- Update "Tested on" below after the owner's next capture.

---

## What it is

The PC Doctor collector is a read-only PowerShell script for Windows 10 and
11 (Windows PowerShell 5.1 or PowerShell 7). You run it on a PC you are
checking. It writes a folder and a zip of plain-text files that you take to
the master PC (the PC Doctor dashboard) for a diagnosis. It works from a USB
stick with no internet.

This first release is for a technician who wants to decide whether to run it
on someone else's PC. The rest of this page is written for that decision.

## What the one download gives

`PCDoctor-collector.zip` is everything needed; nothing else has to be
installed or downloaded.

- Frame times (stutter, frame rate) through Intel's PresentMon, bundled
  unmodified.
- CPU temperature through a temporary driver (PawnIO) and
  LibreHardwareMonitorLib, also bundled. Used only after a yes, and removed
  afterwards. If you already run LibreHardwareMonitor with its web server on,
  the collector uses that instead and installs nothing.
- GPU temperature: from `nvidia-smi` on an NVIDIA card (only if it is signed
  by NVIDIA), otherwise from Windows' own graphics-adapter counters.
- Screens: resolution, refresh rate in use, and the modes Windows offers (so
  a 360 Hz monitor running at 60 Hz shows up).
- Disks (health, wear, temperature, error counts), memory modules (size,
  speed, channel labels), CPU, GPU, board and BIOS versions, driver versions.
- Hardware events from the last 30 days: hardware errors, unexpected
  shutdowns, blue-screen stop codes, disk errors, graphics driver resets.
- Load, clock speed, RAM use and (where available) power and fan speed during
  a capture.
- A load check at the start of a capture: it waits up to 3 minutes for a game
  or stress test to start, and warns in the run if the PC stayed idle.
- Its own overhead, measured on every capture and recorded in the run.
- A `PCDoctor-run-....zip` in the `runs` folder, to drop on the dashboard.

Two modes: Quick health check (about 20 seconds, no frame times or sensors)
and Performance capture (5 minutes, start the game first).

## What it changes on the PC

Nothing, with one exception: the temporary driver.

- During a capture run as administrator, it may install PawnIO (a kernel
  driver, used only to read sensors). It asks "Install it for this capture?
  [y/N]"; the default is no. `-InstallTemperatureDriver` installs without
  asking (unattended runs); `-NoTemperatureDriver` never offers it.
- If PawnIO was already on the PC, it is used and left alone.
- When the capture ends (also on Ctrl+C) the collector runs PawnIO's own
  uninstaller, then removes the driver package and the stopped service that
  the uninstaller leaves behind, and checks nothing is left. The run records
  what happened in `capture.temperature_driver`.
- If the window is closed or the PC loses power mid-capture, the driver stays
  until the next run of the collector as administrator, which finds a marker
  in the registry (`HKLM\SOFTWARE\PCDoctor`, written before the installer
  starts) and removes it. To remove it by hand: Settings > Apps > Installed apps > PawnIO >
  Uninstall.
- The marker file is the only thing left on the PC, and only while the driver
  is installed.

It runs no fixes and changes no settings. It needs administrator rights (disk
health counters, frame times). Close games with anti-cheat before saying yes
to the driver.

## What it sends over the network

- From this release zip: nothing is fetched. PresentMon and the temperature
  tools are inside.
- It uploads only if you give it your own server (`-UploadUrl`); it sends the
  run zip there. Otherwise the zip stays on the PC or the stick.
- Fetches happen only in a git copy of the repository (not this zip): the
  first capture fetches PresentMon from github.com, and, after a yes, the
  temperature files from github.com and nuget.org. Each file is kept only if
  it matches its pinned SHA-256 (and carries Intel's or namazso's signature).
  Nothing about the PC is sent; the host sees the PC's IP address like any
  download. `-NoDownload` switches fetching off.

## What it never collects

No computer name, user name or Windows owner; no serial numbers (PC, board,
disks, memory); no IP or MAC addresses or Wi-Fi names; no file names or
folders; no list of running or installed programs (PresentMon sees every
program that draws; only the tested program's rows are kept, the rest are
deleted before saving); no volume labels. Event text is scrubbed of user
paths, serials, computer and user names. CI runs the collector on a real
Windows machine and fails if the computer name, user name or a serial number
appears in the output. Every file is plain text; open them in Notepad. Full
list: `docs/privacy.md`.

## Verify the download

The collector asks for administrator rights, so check it first.

    gh attestation verify PCDoctor-collector.zip --repo HU3YN/PC-Doctor

This proves GitHub's release workflow built that exact file from this
repository. Without `gh`, compare the SHA-256 on this release page (open the
page yourself over HTTPS):

    Get-FileHash .\PCDoctor-collector.zip -Algorithm SHA256

The script is not code-signed, so Windows may say "Windows protected your
PC" the first time (More info > Run anyway). That is why the check above
matters.

## Tested on

Proven:

- GitHub's Windows runner (virtual machine): lint, unit tests on Windows
  PowerShell 5.1 and PowerShell 7, a quick run and a capture run, and a
  check that the output holds no computer name, user name or serial number.
  PawnIO installed, loaded under the vulnerable-driver blocklist, was read,
  and was removed there (including the driver package and service the
  uninstaller leaves). Defender reported nothing. A VM has no real CPU
  sensors.
- The owner's PC (AMD Ryzen 7 9800X3D, NVIDIA RTX 5080, 32 GB DDR5, Windows
  11 Pro): a quick check, and a 5-minute GTA V capture with frame times,
  both screens' refresh rates, RAM channel labels, GPU temperature from
  Windows' counters, and overhead of 0.15% of the CPU. That capture used a
  git copy (collector 0.1.0), not this release zip.
- The release build: a dry run built the zip, the same commit gave the same
  SHA-256 locally, and the attestation named this repository and workflow.

Not yet proven (to be updated after the owner's next capture):

- A real CPU temperature on real hardware. The runner's VM reads 0 C; the
  owner's first game capture never offered the driver (a git copy lacked the
  files - since fixed).
- Memory Integrity (HVCI) switched on with the driver. The owner has it on;
  it has not been tested with the driver.
- Games with anti-cheat, with the driver installed.
- GPU temperature on AMD and Intel cards (Windows' adapter counters; only an
  NVIDIA card has been seen).
- The `nvidia-smi` signature change: a WHQL-signed `nvidia-smi` is now
  accepted and refusals are logged, but on the owner's PC `nvidia-smi` was
  not used in the last capture and the fix is untested on NVIDIA.

## Known limitations

- Windows only. Needs administrator rights.
- The script is unsigned (see above).
- Frame times cover one program, the busiest non-shell program on screen
  (`-Process game.exe` to name it). Alt-tabs are recorded as game in front or
  not, so they are not mistaken for freezes.
- The load check can only judge a PC that is actually under load; an idle
  capture gives few findings and says so.
- Windows reports some 60 Hz modes as 59 Hz; this is normal.
- Without the temperature driver or LibreHardwareMonitor, CPU temperature is
  missing and the run says so.
- If PawnIO is not accepted (for example blocked by security software), the
  capture goes on without CPU temperature.
- A kernel driver is more access than anything else the collector does. It is
  short-lived, asked for, pinned by SHA-256 and signature-checked, but a bug
  in the driver would affect the PC while it is loaded (threat model #21).
- Diagnosis accuracy on real faults is not yet measured. The collector gathers
  data; the dashboard's rules judge it.

## Licences of bundled parts

The zip contains third-party programs, unmodified. Licence texts are in
`collector/licences/` (and `PresentMon-LICENSE.txt`).

| Part | Version | Licence |
|---|---|---|
| Intel PresentMon (`tools/PresentMon-2.6.0-x64.exe`) | 2.6.0 | MIT |
| PawnIO installer (`tools/PawnIO_setup.exe`), by namazso | 2.2.0.0 | GPL-2.0, redistributed unmodified; source at github.com/namazso/PawnIO |
| LibreHardwareMonitorLib | 0.9.6 | MPL-2.0; source linked in `licences/LIBRARIES.txt` |
| DiskInfoToolkit, RAMSPDToolkit-NDD, BlackSharp.Core and other MPL-2.0 libraries in `tools/lhm` | see `licences/LIBRARIES.txt` | MPL-2.0 |
| HidSharp | see `licences/LIBRARIES.txt` | Apache-2.0 |
| System.* libraries (Management, CodeDom, Memory, Buffers, and others) | see `licences/LIBRARIES.txt` | MIT (.NET Foundation) |

Every file is pinned by SHA-256 in `Get-Tools.ps1` and
`temperature-tools.json`, and the build fails if any differs.
