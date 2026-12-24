# Measured results

Numbers for the resume go here - and only numbers that were measured, with
their context (which test set, how many cases, which machine). Nothing in this
file is an estimate. An empty row is honest; a guessed number is not.

When something here is measured, add it to the Application Helper project's
master reference too.

## What was verified on 2026-11-14 (the first state; later sections supersede it)

These are test results, not accuracy claims. All of them ran in the cloud
build container or in GitHub Actions; none ran on the owner's PC.

| Check | Result |
|---|---|
| Analysis package unit tests | 148 pass (Python 3.11 and 3.13), including 25 regression tests for crashes the fuzzers found |
| API tests | 245 pass on SQLite and on PostgreSQL 16 (2026-11-15), including access control: every API route is checked to be master-only, signed-in-only or deliberately public |
| Dashboard unit tests | 6 pass; lint and type check clean |
| Sign-in pages, member view, Account page, Live page, build comparison | Driven in a real browser (Playwright, desktop and phone sizes) with stand-in Discord/Google ids: no console errors, no sideways scrolling |
| Go upload service | 10 tests pass with the race detector; fuzzed in CI |
| Discord bot | 130 tests pass against a stand-in API. **Never run on a real Discord server** |
| Rust capture collector | 60 tests pass on Linux (61 on Windows, including a real signature check); builds and tests on windows-latest in CI; the analyzer reads its output with no notes. **Never run with a real game** |
| Live view | The Rust collector streamed a fixture capture (900 frames, 10 sensor readings) into a running API in the build container; the Live page showed the same average FPS (138.4) as the analyzer. Not tested over HTTPS |
| Sensor node | 24 host C tests and 35 receiver tests pass. **The firmware has never been compiled for the ESP32 or run on hardware** |
| Frame-time model, LED reader | 29 and 23 tests pass on CPU. Trained only on synthetic data (see below) |
| Evaluation scripts | 21 tests pass |
| AI helper and troubleshooter | Tested against a stand-in for the AI service only. **Never run against the real API** |
| Photo reading | Reads the stop code from generated blue-screen images, including with a dark border and a 2 degree tilt (regression tests). **Not measured on real phone photos** |
| Collector on real Windows (GitHub runner) | Lint clean; unit tests pass on Windows PowerShell 5.1 and PowerShell 7; quick run and capture run complete; output contains no computer name, user name or serial number; the analyzer reads it |
| Fault types the rules engine can detect | 29 (`pcdoctor-analyze rules`) |
| Synthetic sample runs | 8 of 8 get their expected diagnosis - a plumbing check only; the rules were written against these |

**Not verified yet:** frame-time capture on a PC with a real game and a real
display, LibreHardwareMonitor readings on real hardware, diagnosis accuracy on
real faults, photo reading on real photos, the AI features against the real
API, real Discord/Google sign-in, the bot on a real server, Terraform and k3s
on a real AWS account, k6 numbers on a real machine, the sensor node on
hardware. [testing.md](testing.md) lists what only the owner's PC, phone or
accounts can prove.

## First run on real hardware (2026-11-15)

The owner's own PC: AMD Ryzen 7 9800X3D, NVIDIA GeForce RTX 5080, 32 GB
DDR5 (2 x 16 GB at 6000 MT/s), three NVMe SSDs, Windows 11 Pro 26200,
PowerShell collector in **quick** mode (no frame times, no sensors).

| Check | Result |
|---|---|
| Collector on a real PC | Ran as administrator in 4 s; wrote specs, events and disks; no warnings |
| Privacy | No computer name, user name, serial number or file name in any file (read in full, and searched for the owner's names) |
| Analyzer | Read every file with no notes; 16 checks passed, 11 had no data (quick mode) |
| What it reported | A disk I/O retry ("Disk 3", 25 October) and, minutes later in the log, a 0x9F DRIVER_POWER_STATE_FAILURE blue screen; the matching Kernel-Power 41 was rightly not counted as a power loss |
| Not yet known | Whether those findings are right. The owner's account (2026-11-24): a USB-C drive was attached that day and the blue screen happened at shutdown, which fits both findings being one incident caused by the USB drive; not yet checked against the run data. Not an accuracy result |

Real hardware showed things the synthetic runs never did: both RAM modules
report the slot "DIMM 1" (the bank label tells channels apart), disk errors
name a Windows disk number the collector did not record, the stop-code text
had a double full stop, and the display reports 59 Hz (Windows' usual name
for a 60 Hz mode - on a monitor the owner says is 360 Hz, 2026-11-24). Still missing: a 5-minute capture with PresentMon and
LibreHardwareMonitor.

### Second real run: a 5-minute capture (2026-11-15)

Same PC, PowerShell collector in **capture** mode, 300 samples at 1 per
second. Made with an older copy of the collector (before the disk-number and
bank-label fields), without PresentMon (Get-Tools.ps1 not run) and without
LibreHardwareMonitor, so: no frame times, no CPU temperature; sensors came
from Windows' counters and nvidia-smi.

| Check | Result |
|---|---|
| Collector | Finished the 300 s capture; both missing tools named in its warnings |
| Privacy | No computer name, user name or serial number in any file |
| Analyzer | Read every file; the same disk-retry and 0x9F findings as the first run (same events) |
| What the sensors show | An idle PC: GPU load median about 3% (max 68%), GPU 25-28 C, 18-52 W; CPU load average 7.5%; RAM about 68% in use |
| What it changed | "GPU-limited" and "CPU-limited performance" had reported "passed" on this idle capture. They now report no data, with a note saying the PC was idle (rules 2026.11.2) |

Still missing: a capture with PresentMon and LibreHardwareMonitor while a
game runs, with the current collector.

### Third real run: a 5-minute capture with a game (2026-11-29)

Same PC, PowerShell collector from a git copy of the default branch
(collector 0.1.0, rules 2026.11.3), as administrator, Windows PowerShell 5.1,
GTA V running. PresentMon was fetched by the collector itself. No CPU
temperature: the temperature driver was never offered, because a git copy
did not have its files (fixed the same day). Memory Integrity is on (the
owner's answer).

| Check | Result |
|---|---|
| Frames | 14,811 frames from GTA5.exe, from 0:45 to 4:56 of the 300 s capture (the game drew nothing for the first 45 s); median frame time 16.1 ms (62 fps), 99th percentile 18.2 ms; four gaps of 1.9-2.6 s (at 2:30, 4:20, 4:35, 4:44 on the capture clock) and a burst of 150-730 ms frames just after the last one. Present mode: 14,808 frames "Hardware: Independent Flip" (straight to the screen), 3 others. Corrected 2026-11-30: an earlier reading of this row took the first rows' "Composed: Flip" for the whole run and measured times from the first frame |
| Monitor | The ASUS XG27ACDNG ran at 59 Hz at 2560x1440 while Windows offered up to 360 Hz at that resolution - a setting, not the cable. The monitor's EDID list stops at 75 Hz, so the EDID alone would have missed it. The second screen (Samsung M80C, 3840x2160) ran at 60 Hz, its maximum offered there |
| Sensors | From Windows only (no nvidia-smi was accepted - see below): GPU load median 9% (max 46%), GPU temperature 29-41 C through Windows' adapter counters (D3DKMT), CPU load median 17%, RAM 83-90% in use |
| RAM | Both modules report slot "DIMM 1"; bank labels "P0 CHANNEL A" and "P0 CHANNEL B" - dual channel |
| Collector overhead | 0.15% of the whole CPU (16 logical processors) over 300 s: the collector 6.1 CPU-seconds (peak working set 281 MB), PresentMon 0.8 CPU-seconds |
| Analyzer | Two findings: the monitor at 60 Hz of 360 Hz (right), and stutter - "1% low 11 FPS against 59 FPS average", which the four ~2 s gaps produce on their own (about 31 fps without them). The owner's account (2026-11-30): the gaps were alt-tabs - so the stutter finding was wrong for this run (fixed in rules 2026.11.5: long gaps are reported apart from stutter). 22 checks passed, 6 had no data |
| What it changed | The collector fetches the temperature files itself after a yes; nvidia-smi signed through Microsoft's hardware program is accepted and refusals are logged; a game drawing at low load counts as "under load" (the load check had called it idle and waited 3 minutes); the RAM rule reads channel labels (rules 2026.11.4) |

The GPU temperature came from Windows' own adapter counters, so on this
NVIDIA card that source works; it could not be compared with nvidia-smi in
this run.

### Fourth real run: GTA V at 360 Hz (2026-12-01)

Same PC, PowerShell collector 0.1.0 (Windows PowerShell 5.1), a 300 s capture
with GTA V running and the XG27ACDNG now set to 360 Hz. **Not as
administrator** (the run says `is_admin: false`; how the collector was started
is not recorded), so the temperature driver was not offered: there is still
no CPU temperature from real hardware, and disk wear and temperature were not
read. Windows had been running for 477 hours (about 20 days) without a restart.

| Check | Result |
|---|---|
| Monitor | XG27ACDNG at 360 Hz at 2560x1440 (Windows offers 360 Hz) - the setting took; "Screen refresh rate" passed. The second screen (Samsung M80C) ran at 60 Hz at 3840x2160, its maximum offered there. The monitor's listed modes from WMI still stop at 75 Hz, so that number is wrong for this screen (being fixed: not used when Windows offers more) |
| nvidia-smi | Accepted and used. GPU temperature cross-check at the start: nvidia-smi 43.0 C, Windows' adapter counters (D3DKMT) 43.0 C and 43.2 C - the two sources agree on this RTX 5080 |
| Frames | 52,390 frames from GTA5.exe over the whole 300 s, all "Hardware: Independent Flip", vsync off (sync interval 0, tearing allowed). Median frame time 5.34 ms (187 fps), 99th percentile 15.8 ms, 99.9th 17.4 ms. 42 frames of 100 ms to 1.5 s, spread over the whole run in short bursts (for example at 78.7, 80.7, 82.5 and 84.6 s), and one gap of 2.16 s ending at 42.6 s with the game in front |
| Where the long frames came from | In the hitch frames PresentMon's CPU-busy time was about the whole frame (median 100% of it) while the GPU was busy about 5 ms and waiting the rest: the game's own CPU work stalled, not the graphics card. Their timing was not tied to the collector's once-a-second sensor reads (phase concentration 0.16 over 42 hitches, against 0.04 for normal frames - not significant), so there is no sign that the collector's nvidia-smi calls caused them |
| Sensors | GPU load median 85% (max 98%), GPU temperature 44-68 C, CPU load median 41%, busiest core median 68% (max 100%), CPU clock 5,133-5,240 MHz, video memory 33-49%, RAM 85-87% of 32 GB in use for the whole run. The game had the foreground for all 300 one-second samples |
| Event log | No hardware events in the last 30 days |
| Collector overhead | 0.15% of the whole CPU (16 logical processors) over 300 s: the collector 4.9 CPU-seconds (peak working set 250 MB), PresentMon 2.6 CPU-seconds |
| Analyzer (rules 2026.11.6) | Two warnings: stutter ("1% low is 28 FPS against 176 FPS average", 46 spikes, 37 of 100 ms or more, worst 504 ms) and one likely freeze with the game on screen (2.2 s at 0:41). 23 checks passed, 7 had no data (CPU temperature and throttling, SSD wear, drive temperature, Memory Diagnostic, battery, GPU throttling). The stutter is real by the numbers; its cause is not known yet. Most likely the game building shaders or streaming new areas (DirectX 12), or something else on the PC using the CPU or disk at those moments. The owner can tell by playing the same stretch twice |

### Fifth real run: as administrator, with the temperature driver (2026-12-01)

Same PC, same day, PowerShell collector 0.1.0 (Windows PowerShell 5.1), a
300 s capture with GTA V, this time **as administrator** with a yes to the
temperature driver. Memory Integrity is on (the owner's answer, 2026-11-29).
The owner had changed GTA's settings to smooth the stutter of the run above.

| Check | Result |
|---|---|
| Temperature driver | **Worked with Memory Integrity on.** PawnIO 2.2.0.0 installed in about 5 s, the sensors were read through LibreHardwareMonitorLib, and at the end: "The temperature driver is removed: nothing of it is left on this PC" (`temperature_driver.removed: true`). Before that, the run first removed a PawnIO that an earlier PC Doctor capture had installed and could not remove (7 s) - the leftover clean-up worked on a real PC |
| CPU temperature | The first real reading: 46.5-54.0 C (median 49.5 C) on the Ryzen 7 9800X3D, CPU power 35-83 W, CPU load median 20%, clock up to 5,225 MHz. LibreHardwareMonitor listed 182 sensors, the RAM modules' temperatures among them |
| Frames | 17,978 frames over the whole 300 s: average 59.9 fps (capped; sync interval 1), median frame 16.6 ms, 99th percentile 28.3 ms, worst 33.3 ms, no frame of 50 ms or more. Present mode "Hardware Composed: Independent Flip" |
| Against the run above | The hitches are gone (worst frame 33 ms, was 504 ms; 1% low 33.8 fps against 59.9, was 28 against 176) - but at a 60 fps cap the GPU was at a median 17% load (was 85%) and the CPU at 20% (was 41%), so this shows the stalls stop when the game is held to 60 fps, not where between 60 and 176 they start |
| Other sensors | GPU 34-39 C, RAM 85-89% of 32 GB in use (again), video memory 25-33% |
| Collector overhead | 0.28% of the whole CPU: the collector 2.8 CPU-seconds, PresentMon 0.8, the temperature reader 9.8 CPU-seconds (peak working set 157 MB) |
| Analyzer (rules 2026.11.7) | No faults in 30 checks; 2 had no data (Memory Diagnostic, battery). SSD wear and drive temperature were read this time (administrator) |

This copy of the collector predates the monitor-maximum fix (it still recorded
75 Hz for the 360 Hz screen; the analyzer and run page now ignore that).

### Sixth real run: GTA V at a 165 FPS cap, from the release zip (2026-12-02)

Same PC, after a restart. The first capture with the published collector
1.0.0: the owner downloaded `PCDoctor-collector.zip` from the
collector-v1.0.0 release (SHA-256 checked against the release: equal) and ran
it as administrator, with a yes to the temperature driver. GTA V was held to
165 FPS in the NVIDIA Control Panel (V-Sync on there, G-SYNC, GTA's own
V-Sync off).

| Check | Result |
|---|---|
| The release zip | Works on a real PC: collector 1.0.0, PresentMon 2.6.0 from the zip, PawnIO installed, read and removed ("nothing of it is left on this PC") |
| Frame times | **Not usable: the wrong program was kept.** The collector kept the program with the most frames, `chrome.exe` (107,982 frames, about 360 a second, the screen's refresh rate), and removed the other three programs' rows, GTA V's among them. A game capped at 165 FPS draws fewer frames than a browser redrawing at 360 Hz. Fixed the same day (b1216d1): the program with the most GPU time is kept |
| Was the game running | Yes, by the sensors: GPU load 40-44% in every 30 s stretch (median 42%), GPU power median 134 W, CPU load median 32%, busiest core median 56% |
| Sensors | CPU 47.5-50.6 C, CPU power median 68 W, clock up to 5,225 MHz; GPU 44-57 C; video memory 36-37%; RAM 64-66% of 32 GB in use (85-89% in the two runs before the restart) |
| Collector overhead | 0.37% of the whole CPU (collector 4.6 CPU-seconds, PresentMon 4.1, temperature reader 9.1) |

Against the uncapped run (GPU median 85%), the 165 FPS cap halved the GPU
load. Whether it removed the hitches is not known from this run; the owner
is re-running with `-Process GTA5.exe`.

### Seventh to ninth real runs: GTA V capped at 165 FPS and uncapped (2026-12-07)

Same PC, collector **1.0.1 from the release zip** (SHA-256 checked), as
administrator with the temperature driver, no `-Process`: both times the
collector kept `GTA5.exe` (the most GPU time: 125 s and 136 s, against 2 s
for `SocialClubHelper.exe`), and the game had the foreground for all 300
samples. Same settings in both runs except the NVIDIA Control Panel frame
cap. Chrome closed. Compared with `pcdoctor-analyze compare`:

| | Uncapped, 2026-12-01 | 165 FPS cap, 2026-12-07 | Uncapped, 2026-12-07 |
|---|---|---|---|
| What the owner played / felt | Free roam (fourth run) | A mission: "good", one noticeable stutter when the mission started | Golf: "many stutters spinning the screen and while timing up my golf shot, much less playable" |
| Average FPS | 175.9 | 165.4 | 177.8 |
| 1% low / 0.1% low FPS | 27.8 / 4.6 | 103.2 / 32.0 | 27.4 / 4.3 |
| Hitches of 100 ms or more | 37 (36 CPU-side) | 5, all CPU-side, all within one second at 167 s (the mission start) | 64, all CPU-side, through the whole run in bursts of 200-330 ms frames |
| Worst frame | 504 ms | 236 ms | 330 ms |
| Analyzer (rules 2026.11.7) | Stutter | No faults in 30 checks (1.4 spikes a minute) | Stutter: 1% low 27 FPS against 178 average |
| RAM in use | 85-87% | 53-58% | 50-52% |
| CPU / GPU temperature | - | 43-45 C / 35-51 C | 46-48 C / 40-57 C |
| Collector overhead | - | 0.34% of the CPU | 0.31% |

What this shows, for one PC and one game: uncapped, GTA V hitches whatever
the RAM use (the restart brought it from 85% to about 50%, and the hitches
stayed), and every hitch is the game's CPU work stalling while the GPU waits.
Capped at 165 FPS, the hitching went except for one burst at a mission start.
The two runs were different activities (a mission, golf), so a ninth run
played golf again, capped at 165 FPS (20:14, same settings, collector 1.0.1,
`GTA5.exe` kept, the game in front for all 300 samples):

| Golf | Uncapped (eighth run) | 165 FPS cap (ninth run) |
|---|---|---|
| What the owner felt | Many stutters, "much less playable" | "A lot smoother, no stutters at all; if they were there they were barely noticeable" |
| Average FPS | 177.8 | 165.0 |
| 1% low / 0.1% low FPS | 27.4 / 4.3 | 137.0 / 107.9 |
| Hitches of 100 ms or more | 64 (all CPU-side) | 0 |
| Worst frame | 330 ms | 15.5 ms |
| Analyzer | Stutter | No faults in 30 checks |
| GPU load / CPU load (medians) | 42% / 25% | 35% / 22% |
| RAM in use | 50-52% | 47-49% |

So on this PC, in the same activity, capping GTA V at 165 FPS removed every
hitch of 100 ms or more; the GPU and CPU loads were about the same, so the
cap changed how evenly the game paced its work, not how hard the PC worked.
Why uncapped: in the uncapped golf run GTA V ran at a ceiling of 187-188
FPS (median of 2-second stretches 187, 90th percentile 188), and all 22
hitch bursts came straight after 184-188 FPS. During a hitch the game's CPU
work took a median 194 ms while the GPU worked 2.7 ms, as on normal frames
(PresentMon's MsCPUBusy / MsGPUBusy). Players widely report that GTA V's
engine (by their account, its audio engine) stutters at or near 187.5 FPS
and advise a cap below it (forum and mod-page reports, not Rockstar's: e.g.
the "GTA V Audio Fixes - removes high FPS stutters and the 188 FPS limit"
mod page on gta5-mods.com, Steam community threads for GTA V Legacy and
Enhanced). These runs fit that account; they do not prove the mechanism.
One PC, one game. The stutter finding's advice for CPU-side hitches now
suggests a frame cap (rules 2026.12.1). The frame-time model called the ninth
run smooth (0 of 96 windows flagged; the rule flagged 1 window, and the whole
run smooth).

**Frame-time model, first runs it never saw** (the 100 ms label, retrained
with the defaults: identical synthetic scores, 69 of 69 and 1 of 385). 165 cap:
96 windows, 1 holding a frame of 100 ms or more; the model flagged that one
and no other (the rule, per window, flagged 3). Uncapped: 104 windows, 22 with
a 100 ms frame; the model caught 22 of 22 and flagged 1 other (worst frame 89
ms); the rule flagged 25. Whole runs: uncapped, both say stutter; capped, the
model says stutter (one noticeable hitch, the owner's definition) and the rule
says no stutter (too few a minute). Two runs from one PC, labels from the
owner: a first real test, not an accuracy figure.

**The 1.0.1 release:** rebuilt from the tag (5b81e8c) with
`collector_build.py`, the zip has the published SHA-256
(`1f5fa319d54733fdd747924e8d59fb2f646b9c3ba27d0ba1fa0c766858d2b771`).

### Tenth real run: GTA V golf capped at 180 FPS (2026-12-07, 20:51)

Same PC and settings as the golf runs above, Max Frame Rate 180, collector
1.0.1 with `-InstallTemperatureDriver` (the driver question had gone by as a
"no" in an earlier attempt: keys pressed while the PC was read answered it;
fixed in a29a9ff, collector 1.0.2). An earlier capture window that the owner
closed was still recording: PresentMon stopped its "PCDoctor" session first.

| Golf | Uncapped | 180 FPS cap | 165 FPS cap |
|---|---|---|---|
| Average FPS | 177.8 | 171.4 | 165.0 |
| 1% low FPS | 27.4 | 52.7 | 137.0 |
| Hitches of 100 ms or more | 64 | 8 | 0 |
| Worst frame | 330 ms | 241 ms | 15.5 ms |
| Analyzer | Stutter | Stutter | No faults |

All 8 hitches came in the first 53 s: the first 20 s ran at 63-74 FPS
(loading or a menu, by the look of it), a burst of 206-241 ms frames at
27-28 s, one 134 ms frame at 53 s. The remaining four minutes held 180 FPS in
every 10-second stretch but three (138, 125 and 154 FPS, where the owner
alt-tabbed: three gaps of 1.5-3.6 s, the game in front for 290 of 301
samples) with no hitch. So once playing, 180 looked like 165; the
whole-run numbers are pulled down by the start. The owner, asked the next
day: it "felt alright", with "some stutters here and there", not as bad as
uncapped. Then: the hitches were at the start ("I think I was still on the
command line"; by the recording, the game was in front from 3 s: see the
correction below). During the round they were "not noticeable". That fits the frames: none of
100 ms or more after 53 s. Asked again: "somewhat smooth", "a little
rougher than the 165 but no crazy drop". The owner's label for the round:
smooth, with 165 felt as the smoother cap. Whether the rougher feel shows as
drops under 100 ms: see below. The analyzer's "Stutter" for the whole run
comes from the first minute.

The zip, sent again (SHA-256 `e4e96f8b...16724acd`), measured from 60 s in
(after the start) against the 165 FPS golf run over the same stretch. GTA5.exe
frames only, `MsBetweenPresents`, gaps over 1 s (alt-tabs) left out as the
analyzer does; script in the session's scratchpad, not in the repo:

| Golf, from 60 s | 180 FPS cap | 165 FPS cap |
|---|---|---|
| Frames, seconds | 41,761 in 232 s | 39,598 in 240 s |
| Median frame | 5.55 ms (180 FPS) | 6.05 ms (165 FPS) |
| 99th / 99.9th percentile frame | 6.42 / 7.61 ms | 6.82 / 7.89 ms |
| Worst frame | 18.4 ms | 12.4 ms |
| Frames of 1.5x the median or more | 25 (6.5 a minute) | 21 (5.3 a minute) |
| Frames of 10 ms or more | 9 | 8 |
| Frames of 16.7 ms or more | 2 | 0 |
| Frames of 25 ms or more | 0 | 0 |

In the round the two caps measure almost the same; 180 has two frames of
16.7-18.4 ms that 165 does not. That is too small a difference to say the
frames explain "a little rougher"; the alt-tabs (three, in the 180 round
only) or the start may be what was remembered. Not settled.

Made the case `eval/cases/2026-12-07-gta5-golf-180cap-smooth` (`must_not`
stutter, the owner's label for the round). Rules 2026.12.1: the case fails
(performance.stutter reported, from the start), 6 of 7 real cases right. The
frame-time model (retrained with the defaults, 45 s wall in a 4 vCPU cloud
container, CPU torch; synthetic 69 of 69 caught, 1 of 385 false alarms) also
calls it stutter: 4 of 97 windows flagged, all in the first minute (worst
frames 113, 241, 88 and 134 ms); 5 of 7 whole runs. Per window the rule flags
those 4, the first window, and 4 in the round (windows holding 2x spikes
under 100 ms). Both misses come from the first minute.

**Correction (same day): the first minute was not all "before play".** The
sensors' `game_foreground` column shows GTA V in front from 3 s on. By
5-second stretches: 0-15 s at about 63 FPS with GPU load 3-8% (a menu or
loading screen, by the look of it); 15-28 s rising to 173 FPS, GPU 15-35%,
with the 206-241 ms burst; 30-45 s at 180 FPS, GPU about 40%; 45-53 s at
about 175 FPS, GPU about 40%, with the 88 and 134 ms frames. So the hitches
came with the game in front and the GPU as busy as in the round: most likely
the course loading and the first shot, which the owner counts as the start
and not the round. Waiting for the game to be in front would not have left
them out. This makes the run the same kind as the capped mission run: one
burst as the round begins, then smooth, labelled smooth.

**The earlier capture window (20:48:13),** closed by the owner but still
recording until 20:53:33, sent with it: the collector (1.0.1) captured
`SocialClubHelper.exe` (Rockstar's launcher helper: 55,363 frames, 11.3 s of
GPU time) and not GTA5.exe (13,507 frames, 6.4 s), the game was never in
front (0 of 300 samples), and CPU temperature was off (the driver question
answered "no" by keys pressed earlier). Not a game run and not a case. 1.0.2
picks by GPU time the same way, so it would pick the helper too here.

**The 1.0.2 release:** the first tag (2026-12-07, 20:43) was pushed before
the 1.0.2 changes reached the default branch and pointed at 0389d4c, which
still says 1.0.1; the release job stopped at "The tag matches the collector's
version" and published nothing. Re-tagged at 80f50d4 (2026-12-08, 05:36 UTC),
released. Rebuilt from the tag with `collector_build.py`, the zip is
byte-identical to the published one (SHA-256
`edaff5e6bedd36d73fe2f31b35ec1a344c03e8ab3076ad1f47e772d181f30112`).
On the owner's PC the same day, the zip downloaded with `gh release
download` had that digest and `gh attestation verify` succeeded: built by
`release-collector.yml` at `refs/tags/collector-v1.0.2` in HU3YN/PC-Doctor.

### Eleventh real run: the 1.0.3 test, GTA V at 180 FPS (2026-12-08, 01:42)

Same PC, GTA V (Max Frame Rate 180), collector **1.0.3** from the release zip,
temperature driver installed and removed. Zip SHA-256 `a2ead66c...7803ac7`.
The test: start at the command line with GTA V running behind, and see the
capture wait until GTA V is in front.

| What | Measured |
|---|---|
| Program kept | GTA5.exe by GPU time: 121.7 s, 47,286 frames. SocialClubHelper.exe drew more frames (77,861) with 22.8 s of GPU time and was removed |
| GTA V while behind the console | Presented no frames: its first frame in PresentMon's file is at 36.6 s into the capture, when it came to the front (in front from 37 s by the sensor log). No program counted as drawing at the start (`drawing_process` null, GPU load 5-10%); in front, in earlier runs, it showed 13-75% of the 3D engine. It most likely stops drawing when it loses focus |
| The wait | "Nothing seems to be running"; ended after 31 s when the owner pressed Enter ("it was not moving ... it looked like it was stuck"); the capture then started with GTA V still behind (in front from 37 s on, 263 of 300 samples) |
| Frames | From 36.6 s: 180 FPS in every 10-second stretch; 2 hitches of 100 ms or more, 292 ms at 1:23 and 300 ms at 3:23 into the capture (82.7 and 203.4 s) (0:45 and 2:45 after the first frame, which is how they were first given to the owner) |
| Analyzer (rules 2026.12.2) | Stutter passed (2 hitches two minutes apart: not one burst, below the rate); disk warning for 4 events on the USB drive (the owner: not important) |
| Owner | Noticed the small hitches |

So 1.0.3's "game in front" check did not show its message: GTA V drew
nothing in the background, so the PC looked idle (correctly: nothing was
drawing), the message said "Nothing seems to be running" while the game was
open, and the wait gave no sign of progress. Collector 1.0.4 changes the words ("No game is drawing in
front yet ... switch to it"), shows the time left, and logs how the wait ended.
The detection is unchanged.

Owner's label: stutter ("it was noticeable"). Made the case
`eval/cases/2026-12-08-gta5-180cap-two-hitches-stutter` (`expected`
stutter). Rules 2026.12.2 missed it (1.1 spikes a minute, 1% low 121 of 180
FPS); the frame-time model called it stutter. Rules 2026.12.3 call two or
more hitches that are not one burst stutter however few, and the finding
names their times ("1:23 and 3:23"). Real cases: rules 8 of 8,
model 8 of 8. Chosen with these cases in view: agreement with the labels,
not a test.

**The 1.0.4 release** (the wait says what to do and shows the time left):
tagged by the owner at bc2db60 on 2026-12-08, released by the workflow.
Rebuilt from the tag with `collector_build.py`, the zip is byte-identical to
the published one (SHA-256
`84d0c7aa9675c11d36bbef645282ff3de2f7575630f01f89a310597796b33cfc`, 31 files,
collector version 1.0.4). `gh attestation verify` on the owner's PC,
2026-12-09: "Verification succeeded" for that digest, built by
`release-collector.yml` at `refs/tags/collector-v1.0.4`. Not run for a
capture.

**The 1.0.5 release** (the code review's three fixes, run-time C# compiled in
an admin-only folder, the runs folder opened with the zip selected, the
launcher saying to unzip first): tagged by the owner at 51359a9 on
2026-12-09, released by the workflow. Rebuilt from the tag with
`collector_build.py`, the zip is byte-identical to the published one (SHA-256
`6e868a19e8eb34eed4c20961c57019636bb70d74ca118a59f75b5596ff00639e`, 31 files,
collector version 1.0.5). `gh attestation verify` on the owner's PC, the same
day: "Verification succeeded" for that digest, built by
`release-collector.yml` at `refs/tags/collector-v1.0.5`. Not yet run for a
capture.

**The 1.0.6 release** (security audit fixes: elevated programs no longer
search the user's PATH or start folder for DLLs, Windows folders from Windows,
the whole log scrubbed): tagged by the owner at 98446bf on 2026-12-10,
released by the workflow. Rebuilt from the tag with `collector_build.py`, the
zip is byte-identical to the published one (SHA-256
`3fcb92dac166c1d039b7d852528714eb9e4b6bc6ceaa16045b93294e91ed0ff5`, 31 files,
collector version 1.0.6). `gh attestation verify` on the owner's PC, the same
day (zip downloaded with `gh release download`): "Verification succeeded" for
that digest, built by `release-collector.yml` at
`refs/tags/collector-v1.0.6`. Not yet run for a capture.

### One burst, then smooth play (rules 2026.12.2, 2026-12-08)

The owner's labels say a single burst as a round or mission loads in does not
make a run stutter (the mission run and the 180 FPS golf run). The rules and
the frame-time model's whole-run call now leave out one burst (all hitches or
flagged windows within 60 s) followed by at least 2 minutes judged smooth; the
report gets a note naming the burst (docs/rules.md). Hitch times by the rules
on the seven cases:

| Case (label) | Hitches of 100 ms or more | Span | Rules 2026.12.1 | Rules 2026.12.2 |
|---|---|---|---|---|
| 180 FPS golf (smooth) | 8, 20.8-52.7 s | 32 s | Stutter (wrong) | Burst note (right) |
| Capped mission (smooth) | 5, 166.9-167.8 s | 1 s | No stutter (right) | Burst note (right); from rules 2026.12.4 no stutter and no note, since it was not stutter by the numbers |
| 360 Hz uncapped (stutter) | 37 | 268 s | Stutter (right) | Stutter (right) |
| Golf uncapped (stutter) | 64 | 284 s | Stutter (right) | Stutter (right) |
| 60 Hz alt-tabs (smooth) | 4, at 242-243 s, at the end | 1 s | No stutter (right) | No stutter, no note (under 2 minutes after) |
| 60 fps admin, 165 FPS golf (smooth) | 0 | - | No stutter (right) | No stutter (right) |

Real cases: rules 7 of 7 (were 6 of 7), frame-time model 7 of 7 (were 5 of 7;
same weights, retrained with the defaults in this session, only the whole-run
call changed). The limits were chosen with these cases in view, so this is
agreement with the owner's labels, not a test of the rule; the next captures
are the test. `python eval/run_eval.py --real-only` and
`ml/frames/evaluate.py --real-only`, cloud container.

**The 1.0.3 release** (wait for the game in front; launchers never the
game): tagged by the owner at d18750e on 2026-12-08, released by the
workflow. Rebuilt from the tag with `collector_build.py`, the zip is
byte-identical to the published one (SHA-256
`43d00ffb492491332abbe6fdb0e61614100db2f6a379f49c44278c8e4df5cca2`, 31 files,
collector version 1.0.3). `gh attestation verify` on the owner's PC the same
day: "verification succeeded" (the owner's report; the output was not
pasted, so the digest it showed is not recorded here). Not yet used for a
capture.

### Frame-time model on the first real capture (2026-11-30)

The model in `ml/frames` (trained on synthetic data only: 600 series, 8
epochs, seed 1234) run on the GTA V capture above, now the real case
`eval/cases/2026-11-29-gta5-60hz-alttab`. Cloud container, 4 vCPU, CPU only.
One capture, labels from the owner's account: a first look, not an accuracy
figure.

| Check | Result |
|---|---|
| Windows (512 frames each) | 28 |
| Flagged as stutter | Model 10, rule 5; they agree on 23 of 28 |
| Steady sections (largest frame 30 ms or less, 23 windows) | Model 5 false alarms (windows whose largest frame was 25-28 ms, 1.5-1.65x the 16.7 ms frame - below the 2x stutter-frame definition); rule 0 |
| Alt-tab windows | Flagged by both: the loader clips frames to 1 s, so an alt-tab looks like a freeze |
| Likely cause | The synthetic data had no vsync-capped (60 Hz) pacing and no alt-tab gaps, and the loader clipped frames to 1 s so a gap looked like a freeze |
| After the fix (same day) | Synthetic data gained capped pacing, capped stutter and alt-tab gaps; frames over 1 s are dropped before windowing, as the analyzer does; retrained with the same settings (19 s, same container). Model flags 3 of 28 windows (was 10), the rule 2; steady windows: 1 false alarm of 26 (was 5 of 23 - the window count changes once gaps are removed); alt-tab windows: 0 (was 3); model and rule agree on 27 of 28. The model still calls the whole capture "stutter" (from that one window and the two windows with 53/67 ms frames), so this case still fails for the model. Real recall is unknown: there is no real stutter capture yet |

### Frame-time model on three real captures (2026-12-01)

The same model and settings as above (600 series, 8 epochs, seed 1234;
retrained, 20.2 s wall), in a separate cloud session (4 vCPU, CPU only,
Python 3.13.18, torch 2.15.0+cpu), scored on the three real cases in
`eval/cases/`. Three captures of one game on one PC, labels from the owner's
account: a check, not an accuracy figure. Synthetic test set unchanged
(model 87/87 caught, 1 of 363 false alarms); ONNX matches PyTorch (largest
difference 7.6e-6).

| Case (label) | Windows of 512 frames | Rule | Model |
|---|---|---|---|
| GTA V at 60 Hz with alt-tabs (smooth) | 28 | No stutter on the whole capture; 2 windows flagged (they hold 66.6 and 53.1 ms frames) | Stutter (wrong): 3 windows, the same as on 2026-11-30 |
| GTA V uncapped at 360 Hz (stutter) | 102 | Stutter (right); 20 of 20 windows holding the 42 frames of 100 ms+ caught | Stutter (right); 20 of 20 caught |
| GTA V at a 60 fps cap (smooth) | 35 | No stutter (right); 1 window flagged (a single 33.3 ms frame - two refresh intervals, which the 2x definition counts) | Stutter (wrong): 24 of 35 windows flagged |

Why the model fails the 60 fps capture: its frames have many small blips the
synthetic data never has - 362 frames of 1.5x the median or more (about 20
per 1,000 frames, up to 43 in one window), 181 of them at 1.7-2.0x - while the
generator's smooth capped play has 0.5-8 blips per 1,000 frames at 1.3-1.7x
and its capped stutter starts at 2x. The model's call follows the blip count.
Proposed (not done): wider and denser blips in the generator's smooth capped
play, up to just under 2x, and a fourth smooth capped capture held out for the
check, so the one real smooth case is not used up by tuning. The rule needs no
change from this.

### Frame-time model after the capped-blip fix (2026-12-01)

The generator's smooth capped play now has blips of 1.3-1.95x (was 1.3-1.7x),
0.5-90 per 1,000 frames (was 0.5-8), a make-up frame after about a third of
them (was half), and long-short runs in some series. Two new tests cover the
60 fps capture's shape. Retrained with the same settings (600 series, 8
epochs, seed 1234; 20.3 s wall, 4 vCPU cloud container, CPU only, torch
2.15.0+cpu); best epoch 4. Synthetic test set (a plumbing check): model 89 of
89 caught, 1 of 361 false alarms; rule 89 of 89, 5 of 361. ONNX matches
PyTorch (largest difference 3.8e-6).

| Case (label) | Model before | Model after | Rule |
|---|---|---|---|
| GTA V at 60 Hz with alt-tabs (smooth) | Stutter (wrong), 3 of 28 windows | Stutter (wrong), 2 of 28: the windows with the 66.6 and 53.1 ms frames, which are stutter frames by the 2x definition | No stutter (right), 2 windows |
| GTA V uncapped at 360 Hz (stutter) | Stutter (right), 20 of 20 hitch windows | Stutter (right), 20 of 20 hitch windows, 21 windows in all | Stutter (right), 24 windows |
| GTA V at a 60 fps cap (smooth) | Stutter (wrong), 24 of 35 windows | No stutter (right), 0 of 35 | No stutter (right), 1 window |

The 60 fps capture was the case the fix was made from, so this is not an
independent check: it shows the blip pattern is now covered, not that the
model is right on other capped games. The next smooth capped capture is that
check. Three captures of one game on one PC, labels from the owner's account.

Then, the same day, the owner's definition: stutter is a noticeable frame
drop, and only a hitch of around 100 ms is noticeable. Published studies,
read only as search summaries and not checked, put a just-noticeable single
spike at about 50-75 ms, so this is at the strict end. Tried first: a floor
of 50 ms changed nothing on the real cases; 75 ms made all three right. The
label now has the owner's 100 ms floor (a stutter frame is at least 2x the
base, 8 ms longer, and 100 ms in all). Uneven pacing (every 2nd-4th frame
1.6-3.5x) never reaches 100 ms in the generator, so it is now a smooth hard
negative. The rule is unchanged. Retrained with the defaults (18.4 s wall,
same container; best epoch 8). Synthetic test (a plumbing check): model 69 of
69 caught, 1 of 385 false alarms; the rule 69 of 69 and 23 of 385, mostly 2x
spikes under 100 ms that the rule counts and the label does not. ONNX
matches PyTorch.

| Case (label) | Model, 100 ms label | Rule (unchanged) |
|---|---|---|
| GTA V at 60 Hz with alt-tabs (smooth) | No stutter (right), 0 of 28 windows | No stutter (right); 2 windows (the 53 and 67 ms frames) |
| GTA V uncapped at 360 Hz (stutter) | Stutter (right); exactly the 20 windows with a frame of 100 ms or more | Stutter (right); those 20 and 4 more with short spikes |
| GTA V at a 60 fps cap (smooth) | No stutter (right), 0 of 35 | No stutter (right); 1 window (33.3 ms) |

The model and the rule now agree on all three captures. The definition was
chosen with these three captures in view, so this is agreement with the
owner's labels, not a test; the next captures are the test.

### The collector-v1.0.0 release, checked (2026-12-02)

The published `PCDoctor-collector.zip` (release collector-v1.0.0, tag on
e3bedb4) was downloaded through the GitHub API in a cloud container. Its
SHA-256 is `33d5d0b969c92c5a6d451cf437563e8a437b0a9cc4bf29fbc8b7ee4488d40fde`,
the same as the `.sha256` file and the release page. It holds 31 files: the
collector at version 1.0.0, `tools/PresentMon-2.6.0-x64.exe`,
`PresentMon-LICENSE.txt`, `tools/PawnIO_setup.exe`, 14 files in `tools/lhm`
and the licence texts. Rebuilt from the tagged source with
`collector_build.py fetch-tools` and `--require-presentmon
--require-temperature-tools`, the zip had the same SHA-256, so the build is
reproducible. (The rebuild ran on 725a885; the collector files and the build
script are identical in e3bedb4.) Not checked here: `gh attestation verify`,
which needs Sigstore's trust root that this network cannot reach. Checked on
the owner's PC on 2026-12-08 (gh CLI, Windows PowerShell 5.1): "Verification
succeeded" for this zip (digest `33d5d0b9...d40fde`), built by
`release-collector.yml` at `refs/tags/collector-v1.0.0` in HU3YN/PC-Doctor.

### Twelfth real run: Game capture from the PC Doctor window, collector 1.0.7 (2026-12-13, 12:39)

Same PC (Ryzen 7 9800X3D, RTX 5080, 32 GB), GTA V, started with **Game
capture** in the PC Doctor window of the portable dashboard (CI build of
448df44, collector 1.0.7 inside it), as administrator, temperature driver
installed and removed by the collector. The frame cap in GTA V was not
recorded.

| What | Measured |
|---|---|
| Capture | 300 s of 300 asked; GTA5.exe kept by GPU time (120.8 s, 53,631 frames); 5 other programs removed (SocialClubHelper.exe 8,784 frames, ChatGPT.exe 1,578, dwm.exe 232, copilotapp.exe 59, chrome.exe 1); game in front in 300 of 300 samples |
| Frames | 178.8 FPS average, 1% low 99.2, 0.1% low 26.0; 7 hitches of 100 ms or more at separate times (3:01, 3:38, 3:38, 3:39, 4:25, 4:25 and one more), worst 265 ms; in all 7 the game's CPU work stalled while the GPU waited |
| Sensors | LibreHardwareMonitorLib through PawnIO, 300 samples. CPU 44.0-47.1 °C (average 45.5), GPU 37.3-51.4 °C; CPU load 27.4% average, GPU 36.4%; RAM 68.6%, VRAM 33.3% |
| PC Doctor's own cost | 0.33% of the whole CPU: collector 0.08% (peak 267 MB), PresentMon 0.06%, temperature reader 0.19% (peak 182 MB) |
| New in 1.0.7, read from this PC | C: is on disk 0 (all three disks NVMe SSDs), so "Windows drive type" passed with the disk number, not the older all-disks guess; Device Manager: an empty list (no device with a problem); page file: managed by Windows, 1 file, 20,480 MB |
| Analyzer (rules 2026.12.10) | Warning: stutter (the 7 separate hitches); warning: 4 disk events on Disk 3, which is not connected now (the USB drive of earlier runs, judged unimportant by the owner then); 33 checks passed, 2 not checked (memory test, laptop battery) |

Owner (2026-12-13): "cap was on at 180 and i did notice the hitches it was
when the cutscene started". So the cap was on, as in runs 10 and 11, and the
hitches came with a cutscene starting: the game loading, as the finding
suggests (CPU work stalled, GPU waiting), not the PC. Made the case
`eval/cases/2026-12-13-gta5-180cap-cutscene-hitches-stutter` (`expected`
stutter, since the owner noticed them). Rules 2026.12.10: 9 of 9 real cases;
frame-time model: 9 of 9 on whole runs. Neither was changed after this run was
seen, so it is the first case that was not in view when either was tuned:
one more agreement, still one game on one PC.

**The 1.0.7 release** (send the result back and open it, the network-drive
fix, Device Manager, page file and disk numbers, one question fewer):
tagged by the owner at 448df44 on 2026-12-13, released by the workflow.
Rebuilt from the tag with `collector_build.py`, the zip is byte-identical to
the published one (SHA-256
`669c0ab6294b0d9f105ff04ac60b89a8cdfdbd15948dd9d4fd836505e7b45eb6`, 31
files). `gh attestation verify` on the owner's PC, the same day (zip
downloaded with `gh release download`): "Verification succeeded" for that
digest, built and signed by `release-collector.yml` at
`refs/tags/collector-v1.0.7`. Run 12
used the same collector code from the dashboard build, not this zip.

**The 1.0.8 release** (hardening from the 2026-12-14 security review of
send-back, `restart_pending`, the `?sent=1` marker for before and after, the
shortened `-NonInteractive`): tagged by the owner at bd5e6c2 on 2026-12-15,
released by the workflow (both workflows on the tag passed). Rebuilt from
the tag with `collector_build.py`, the zip is byte-identical to the
published one (SHA-256
`0e1e87ba90a06eb3404d2a0119c1ebcc5af8f5a80aeb4a7428d49f0db1ad0352`, 31
files, `CollectorVersion` 1.0.8). GitHub holds one attestation for that
digest, from `release-collector.yml` at `refs/tags/collector-v1.0.8`; its
signature was not checked here (Sigstore's servers are not reachable from
the session), so `gh attestation verify` on the owner's PC is still to do.

### Model speed on the owner's PC (2026-12-13, 12:58)

`ml\frames\Run-Benchmark.ps1` on the Ryzen 7 9800X3D (16 logical cores,
31.2 GB) with the RTX 5080: Python 3.12.10, PyTorch 2.11.0+cu128,
ONNX Runtime 1.32.0 (onnxruntime-gpu), the trained 8,049-parameter model,
200 timed calls per cell. Median time per call in ms, p95 in brackets.

| Engine | Device | Threads | Batch 1 | Batch 8 | Batch 64 | Batch 256 |
|---|---|---|---|---|---|---|
| PyTorch | CPU | 1 | 0.173 (0.186) | 0.888 (0.984) | 5.953 (6.255) | 22.9 (23.2) |
| PyTorch | CPU | 16 | 0.174 (0.439) | 0.666 (0.985) | 3.083 (3.511) | 4.925 (5.980) |
| PyTorch | CUDA (RTX 5080) | 1 | 0.356 (0.571) | 0.350 (0.594) | 0.449 (0.928) | 0.419 (0.570) |
| ONNX Runtime | CPU | 1 | 0.058 (0.062) | 0.371 (0.426) | 3.577 (3.645) | 14.2 (14.3) |
| ONNX Runtime | CPU | 16 | 0.048 (0.052) | 0.129 (0.206) | 0.464 (0.723) | 1.802 (2.571) |

ONNX Runtime on CUDA did not run: asked for it, ONNX Runtime used the CPU
(its CUDA libraries did not load), which the benchmark detected and left
out instead of reporting CPU times as GPU. For this small model the GPU's
fixed cost per call (about 0.35 ms) is larger than the whole CPU call at
batch 1: ONNX Runtime on the CPU was about 7 times faster than PyTorch on
the GPU there (0.048 against 0.356 ms). The two were level at batch 64
(0.464 against 0.449 ms), and at batch 256 the GPU was about 4 times
faster (0.419 against 1.802 ms). The ONNX CUDA row needs a second run with
the CUDA libraries loaded (`onnxruntime-gpu[cuda,cudnn]`, benchmark.py
since 2026-12-13).

**Second run, all six engines (2026-12-13, 13:12).** Same PC and software,
after the harness installed `onnxruntime-gpu[cuda,cudnn]` and benchmark.py
loaded the CUDA libraries with `preload_dlls(directory="")` (recorded in the
report). ONNX Runtime ran on the GPU. Median ms per call, p95 in brackets:

| Engine | Device | Threads | Batch 1 | Batch 8 | Batch 64 | Batch 256 |
|---|---|---|---|---|---|---|
| PyTorch | CPU | 1 | 0.176 (0.238) | 0.876 (1.024) | 6.040 (6.427) | 23.3 (24.2) |
| PyTorch | CPU | 16 | 0.192 (0.473) | 0.745 (1.040) | 3.184 (3.728) | 5.317 (6.441) |
| PyTorch | CUDA (RTX 5080) | 1 | 0.346 (0.482) | 0.345 (0.503) | 0.406 (0.514) | 0.415 (0.587) |
| ONNX Runtime | CPU | 1 | 0.058 (0.060) | 0.371 (0.479) | 3.600 (3.757) | 14.3 (14.7) |
| ONNX Runtime | CPU | 16 | 0.048 (0.091) | 0.135 (0.302) | 0.512 (1.158) | 1.972 (5.987) |
| ONNX Runtime | CUDA (RTX 5080) | 1 | 0.244 (0.417) | 0.246 (0.382) | 0.334 (0.524) | 0.404 (0.506) |

- **One window at a time (batch 1), the way PC Doctor would use it:** ONNX
  Runtime on the CPU is fastest, 0.048 ms; on the GPU it takes 0.244 ms
  (about 5 times longer) and PyTorch on the GPU 0.346 ms. The GPU's fixed
  cost per call outweighs the work for an 8,049-parameter model.
- **On the GPU,** ONNX Runtime beats PyTorch up to batch 64 (0.244 against
  0.346 ms at batch 1, 0.334 against 0.406 at 64); at 256 they are level
  (0.404 and 0.415).
- **Big batches:** at 256 the GPU (about 0.41 ms either engine) is about 5
  times faster than ONNX Runtime on 16 CPU threads (1.972 ms).
- **Not quite like for like (found the same day):** in both runs the
  PyTorch GPU figures left out copying the input to the GPU and the answer
  back, which the ONNX Runtime figures include, so PyTorch on the GPU was
  given a small head start and ONNX Runtime still beat it. benchmark.py
  times both the same way since 2026-12-13 (`timing_includes` in the
  report); a third run will give comparable PyTorch GPU figures. The CPU
  rows and the CPU-against-GPU finding are unaffected in direction.
- **Repeatability:** the rows timed in both runs agree within about 10%
  (e.g. PyTorch CUDA batch 256 0.419 and 0.415 ms; ONNX Runtime CPU 16
  threads batch 256 1.802 and 1.972 ms, whose p95 of 5.99 ms shows it is the
  noisiest cell).

### First bench workups on real PCs (2026-12-18/19)

The owner ran the PC Doctor window's tests (collector 1.0.9 code before its
release) on two PCs. Each number below was measured once, on that PC.

- **Ryzen 7 9800X3D + RTX 5080, 32 GB DDR5 (desktop):**
  - CPU load test, version 1 (one chain of square roots and divisions per
    work unit): 84 W, 54 C. Too light to find a weak cooler or an unstable
    undervolt. Version 2 with the Vector4 (SSE) kernel, from the PC Doctor
    window on Windows PowerShell 5.1: 112 W, 65 C (the chip's limit is about
    162 W). Collector 1.0.10 runs the AVX2 kernel there; not measured yet.
  - Memory test, Quick: one pass of all ten patterns over 14.1 GB took
    9.5 s, so Quick ended in seconds. Quick now runs at least 3 minutes.
  - Full bench workup: estimated about 32 minutes, took 9.5. The estimates
    now follow this run with a margin (about 17 minutes for all five steps).
  - Startup programs: Realtek's `RtkAudUService64.exe` and AMD's
    `AMDNoiseSuppression.exe` showed publisher "Microsoft Corporation"
    (signed by Microsoft's hardware compatibility signer).
- **HP Spectre x360, i7-1065G7, soldered LPDDR4, NVMe (laptop):**
  - LPDDR4 rated 4267 ran at 3733, the platform's maximum; the diagnosis
    said to turn on XMP.
  - On battery for 300 of 321 recent power entries; the firmware speed
    limit warned although the load test held 174% of base speed.
  - BitLocker began decrypting C: just before the disk test: the healthy
    NVMe drive measured 253 MB/s with 30-46 ms stalls, and the disk was
    judged slow.

All of these were fixed the same days (rules 2026.12.24; collector 1.0.9
and 1.0.10). Only the desktop's 112 W figure was taken after a fix.

## Measured so far

Each of these was measured once, in the place named. They describe this
project's code, not real-world accuracy.

| Measure | Value | Context |
|---|---|---|
| Fuzzing: inputs run, crashes found and fixed | About 161,000 Python inputs in two long runs (80,485 and 80,704, 5,000 per property); 10 crash bugs found and fixed, each with a regression test; the second run, after the fixes, found none. Go `FuzzCleanRun`: 1,115,863 executions in 61 s, none found. Third run, 2026-12-02 (code as of a8aed9e): 85,704 Python inputs and 1,138,092 Go executions, none found. 2026-12-15: an 11th bug found once the collector 1.0.7 fields were fuzzed, and fixed (fuzz/README.md has those runs) | Cloud build container (4 CPUs), Hypothesis 6.170.15, Go 1.24, 2026-11-14. Details: [fuzz/README.md](../fuzz/README.md) |
| Upload service memory for a zip bomb | Checking a 298 KB zip that unpacks to 300 MB allocated 775 MB before the fix and 1 MB after | `TestZipBombIsNotHeldInMemoryUnpacked`, cloud build container, 2026-11-14 |
| Photo reading time on a busy machine | About 40 s per photo before running Tesseract single-threaded, about 0.2 s after (one 1280x720 test image, 3 tries each) | Cloud build container, 4 CPUs at load ~13 from other jobs, 2026-11-14. Not a benchmark: it shows the thread setting mattered |
| Fault types detected | 58 (was 32 at rules 2026.11.7) | rules version 2026.12.25, `pcdoctor-analyze rules`, 2026-12-20 (2026.12.25 changed verdicts only: a desktop with a UPS battery is not a laptop, and a memory test stopped inside its first pass is only some evidence; 2026.12.24 changed verdicts only, from the owner's first real workups on a desktop and a laptop: no XMP advice for soldered laptop memory, the firmware speed limit is a note on a laptop unless the same run shows a slow CPU, a disk test during BitLocker encryption or decryption is not judged slow, a clean memory test under 3 minutes is some evidence, not good evidence; 2026.12.23 changed verdicts only: a locked BitLocker drive counts as encrypted, a Temp startup entry whose file is gone is only the missing-file note, and advice no longer contradicts itself on XMP, RAM and CPU heat; new in 2026.12.22: `os.many_startup_items`, `os.startup_from_temp`, `os.unsigned_startup`, `os.startup_missing_file` from the startup programs list; new in 2026.12.21: `safety.bitlocker_on`, `safety.windows_not_activated`, `safety.no_restore_point` from the "Before you start" checks; 2026.12.20 changed verdicts only: lower hard-disk speed minimums, internet loss no longer blamed on Wi-Fi, load-test runs not judged as game captures, a new battery above its design capacity not called worn; new since 2026.12.18: the disk test's `storage.slow_disk` and `storage.disk_test_errors`, and the network test's `network.packet_loss`, `network.high_latency`, `network.weak_wifi` and `network.old_adapter_driver`; new in 2026.12.17 and 2026.12.18, since 2026.12.16: `memory.test_errors`, `cpu.stress_errors`, and four battery checks from Windows' battery report: `power.battery_wear_fast`, `power.battery_cycles_high`, `power.battery_calibration`, `power.battery_drain_high`) |
| Frame-time model, time per call on the owner's PC | Batch 1: ONNX Runtime CPU 0.048 ms (16 threads), ONNX Runtime RTX 5080 0.244 ms, PyTorch RTX 5080 0.346 ms; batch 256: ONNX Runtime RTX 5080 0.404 ms, PyTorch RTX 5080 0.415 ms, ONNX Runtime CPU 1.972 ms (second run) | Ryzen 7 9800X3D + RTX 5080, 200 calls per cell, 2026-12-13; table under "Model speed on the owner's PC" |

## Plumbing checks - not results

Numbers from synthetic data or from the build container only prove that a
pipeline runs. They are recorded so a later real result has something to be
compared with, and must never be quoted as accuracy or speed.

| What | Number | Why it is not a result |
|---|---|---|
| Frame-time model vs. stutter rule, synthetic held-out set | Model caught 123 of 123 stutter windows with 3 of 333 false alarms; the rule caught 122 of 123 with 3 of 333 | Synthetic data, labeled by the same generator; 2026-11-14 |
| Frame-time model latency | PyTorch 0.24 ms (batch 1) and 35 ms (batch 256); ONNX Runtime 0.11 ms and 25 ms; CPU, 2 threads | A shared cloud VM with other jobs running; timings were noisy |
| LED reader, synthetic photos | 117 of 300 right, 11 wrong, 172 "not sure" (threshold 0.8) | Synthetic drawings, undertrained; 2026-11-14 |
| Photo reader, drawn screens | 28 of 31 codes read, 0 wrong, 0 of 9 invented | Generated images, not phone photos |

## To track as the project grows

| Measure | Value | Context (set, size, machine, date) |
|---|---|---|
| Real users / runs uploaded per week | | `GET /api/stats` -> `runs_by_week` |
| Diagnosis accuracy on the labeled fault set | 9 of 9 real cases right (2026-12-13, rules 2026.12.10, still 9 of 9 at 2026.12.13 on 2026-12-14, and at 2026.12.15 and 2026.12.16 on 2026-12-15, and at 2026.12.17, 2026.12.18, 2026.12.19, 2026.12.20, 2026.12.21 and 2026.12.22 on 2026-12-16, and at 2026.12.23 on 2026-12-17 and 2026.12.24 on 2026-12-19, and 2026.12.25 on 2026-12-20; the ninth is run 12, labelled after the rules and the model were last changed, so the first case neither was tuned with in view). Before it, 8 of 8 (2026-12-08, rules 2026.12.3): each case's expected findings present and its `must_not` findings absent. Rules 2026.12.2 got 7 of 8 (missed the eleventh run's two hitches at separate times), 2026.12.1 6 of 7. Frame-time model, whole runs: 8 of 8 with the one-burst call. The one-burst and separate-hitches limits were chosen with these cases in view | `python eval/run_eval.py --real-only` and `ml/frames/evaluate.py --real-only`, cloud container. Nine GTA V captures from the owner's PC, labels from the owner: a start, not an accuracy figure; one game, one PC |
| ... before / after each rule change | | |
| Photo read rate on real photos | | `python eval/photo_eval.py`; record how many photos |
| Model accuracy vs. rules engine, same set (Phase 5) | Whole runs: rules 9 of 9, model 9 of 9 (2026-12-13, with run 12; before it 8 of 8 and 8 of 8, 2026-12-08, rules 2026.12.3; before the one-burst rule 6 of 7 and 5 of 7). Per window, smooth cases: model 5 of 352 false alarms (the mission-start hitch and the 180 FPS run's first minute), rule 16 | `ml/frames/evaluate.py --real-only`; nine GTA V captures from one PC, labels from the owner: not an accuracy figure |
| Model speed on CPU and GPU, PyTorch and ONNX Runtime (Phase 8) | CPU only, median per call, range over three runs (2026-12-08): batch 1 - PyTorch 0.125-0.137 ms (1 thread), ONNX Runtime 0.091-0.101 ms (1 thread); batch 256 - PyTorch 43-48 ms (1 thread) and 11.7-12.8 ms (4), ONNX Runtime 30-33 ms (1) and 7.7-9.5 ms (4). GPU: none in the container. The owner's Ryzen 7 9800X3D and RTX 5080 were measured on 2026-12-13, see "Model speed on the owner's PC" | `ml/frames/benchmark.py` (default repeats), model trained with the defaults that day, ONNX matched PyTorch within 3.8e-6. Cloud container: 4 vCPU Intel Xeon @ 2.30 GHz, 15 GB, shared (load average 0.85-1.0), torch 2.15.0+cpu, onnxruntime 1.32.0, Python 3.13.18. A cloud VM, not the owner's PC |
| Collector overhead, Rust vs. PowerShell (Phase 6) | PowerShell: 0.15-0.37% of the CPU over seven 5-minute GTA V captures (2026-11-29 to 2026-12-07, with the temperature reader from the fifth run on); 0.3% in the eleventh run (1.0.3, 2026-12-08; the temperature reader 0.17% of it); 0.33% in the twelfth (1.0.7, 2026-12-13; the temperature reader 0.19% of it); Rust: not yet | name the PC and game; `collector-rs/README.md` says how |
| Streaming ingest rate and DuckDB query time (Phase 6) | | name the dataset size and machine |
| k6 load test: throughput and error rate (Phase 3) | 2026-12-08, 60 s each: 10 virtual users, two runs - 2,023 and 1,981 uploads (33.6 and 32.9 a second), 0 failed; 20 users - 2,470 uploads (40.9 a second), 0 failed. HTTP request time p95 (uploads and status polls together): 142 and 157 ms at 10 users, 463 ms at 20 | `deploy/loadtest/upload.js` with k6 1.0.0, the made-up run from `make_run.py` (509 KB) every time, so after the first upload the worker finds the same content and skips the analysis: this measures upload, queue and duplicate check, not diagnosis. Not the Compose stack (Docker builds cannot reach the network from this container): the Go upload service built natively, Redis 8 in Docker, the Python worker natively with SQLite instead of PostgreSQL, k6 on the same machine. 4 vCPU Intel Xeon @ 2.30 GHz cloud container, shared (load average 1.7-3.6 during the runs). `PCDOCTOR_UPLOADS_PER_HOUR=1000000` for the test only |
| Upload-to-diagnosis time (Phase 3) | Every upload a different file (400 copies of the made-up run, each with its own run_id, so every one is analysed), 10 virtual users, 60 s, two runs: 180 and 174 runs analysed (2.8 and 2.7 a second, one worker), 0 failed; upload to diagnosis median 3.50 and 3.53 s (p95 3.74 and 4.11 s), the queue building up behind the one worker. With the same file every time (duplicates, row above): median 308-309 ms at 10 users (p95 380-394 ms), 491 ms at 20 (p95 729 ms). The analysis itself, timed apart (median of 5): 0.23 s for the made-up run, 0.61 s for the eleventh real run (5 minutes of GTA V, 47,286 frames, 11.7 MB PresentMon file). So a first-time real run takes about 0.6 s of worker time more than the k6 figure | Not from Prometheus (not running); same container |
| Worker scaling, every upload analysed (Phase 3) | 2026-12-08, 10 virtual users, 60 s, PostgreSQL 19: 1 worker 2.84 runs a second (median wait 3.50 s, p95 3.75 s); 2 workers 5.67 (1.71 s, p95 1.93 s); 3 workers 8.31 (1.15 s, p95 1.37 s). 0 failed uploads, 0 error lines in any worker log; jobs split evenly (174/176; 170/168/170); 1,438 runs in the database = the four test runs' sum | Same set-up as the rows above, but PostgreSQL 19 in Docker (the pinned image) instead of SQLite, extra workers on their own metrics ports through a test-only launcher, distinct files (made-up run with a new run_id each). A first 3-worker run used up its 400 files before the minute ended and was discarded; rerun with 800. Upload service, workers, Redis, PostgreSQL and k6 all share the 4 vCPUs, so more workers would stop scaling soon after |
| Long captures: analysis time and memory (Phase 3) | 2026-12-09. The eleventh run repeated to 5, 15, 30 and 60 minutes (47,286 to 567,432 frame rows; zips 2.5 to 30 MB, under the 200 MB upload and 2,000,000-row limits). Before the fix: 0.39-0.41, 1.19-1.29, 2.53-2.76 and 5.46-5.90 s, peak memory 104, 277, 537 and 1,057 MB - so a capture over about 45 minutes would exceed the 768 MB limit of the API and worker in deploy/k8s/app.yaml. All of it was the PresentMon reader keeping all 28 columns of every row. It now keeps only the 7 it uses: peak 46 MB (5 min), 196-197 MB (30 min) and 377 MB (60 min); the full analysis output is identical on all 8 real cases and the 5- and 60-minute captures; 60 minutes back to back, old 8.06-8.56 s and new 6.83-8.19 s (the machine slower after a restart) | `analyze_run_dir` in a fresh process per run, `ru_maxrss`. 4 vCPU cloud container. The long captures are copies of one real 5-minute run with shifted timestamps, not real long play |
| Analysis memory at the upload limits (2026-12-10) | A 210-minute copy of the eleventh run: 1,986,012 frame rows, a 472 MB CSV in a 105 MB zip, under the 200 MB upload and 2,000,000-row limits. Before: analysis alone 1,279 MB peak (28.6-31.9 s); the whole API upload (`ingest.ingest`) 1,787 MB, over the 768 MB API and worker limit - one such guest upload would have had the pod killed. The reader now counts in one pass and reads only the chosen swap chain in a second, and the upload path parses the run once instead of twice and drops the frame times before writing the stored zip: analysis 466 MB (23.7-24.6 s), whole upload 632 MB (48.8 s); 60 minutes: analysis 377 to 145 MB, upload 236 MB. Output identical on the 8 real cases and the 5-, 60- and 210-minute copies. Uploads are analysed one at a time per API process, since two at the limit would pass 768 MB. Three such runs sent to the running API at once (uvicorn, SQLite): 903 MB peak while two waited with their file read into memory; after making uploads wait before their file is read, and reading it once instead of as chunks then joined, 709 MB (they finished at 41, 84 and 127 s) | `analyze_run_dir` and `ingest.ingest` (SQLite) in a fresh process per run, `ru_maxrss`; old code from a worktree of the previous commit, checked to be the old module. Same 4 vCPU cloud container. Copies of one real run, not real long play; the 2,000,000-row limit is about an hour at 555 FPS, and the collector stops at 3,600 s |
| Sensor node: sample rate and UDP packet loss (Phase 7) | | `sensor-node/receiver` summary |
| Fuzzing: inputs run, crashes found and fixed (Phase 9) | see above | keep adding runs |
