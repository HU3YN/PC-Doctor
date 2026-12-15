# pcdoctor-capture (Rust)

The **capture part** of the PC Doctor collector, in Rust: frame times from
PresentMon and sensor readings from LibreHardwareMonitor, written in the same
run format as the PowerShell collector (`docs/run-format.md`), so the analyzer
and the dashboard read it unchanged. It exists to find out whether a native
collector disturbs a running game less than PowerShell does (roadmap Phase 6).

It does **not** replace `collector/`: it reads no specs, events or disk health.
When LibreHardwareMonitor is not running it falls back to Windows' own
counters (load, speed, RAM, GPU load), like the PowerShell collector, and on
an NVIDIA card also reads `nvidia-smi` (temperature, load, power, video
memory). Unlike the PowerShell collector it does not read Windows'
graphics-adapter temperature, so an AMD or Intel card has no temperature
then.

**Read-only.** It changes no settings and installs nothing. It reads
PresentMon's CSV and LibreHardwareMonitor's `data.json`, and writes a folder and
a zip next to itself.

## What it writes

`PCDoctor-run-yyyyMMdd-HHmmss/` (local time) and a `.zip` of the same name,
with the files at the top level of the zip:

| File | Contents |
|---|---|
| `presentmon.csv` | PresentMon's rows for the tested program only, unchanged, header included. Any PresentMon header style (1.x `msBetweenPresents`, 2.x `MsBetweenPresents`, `--v2_metrics` `FrameTime`) |
| `sensors.csv` | `elapsed_s` + the 14 fixed columns, one row per interval. `cpu_perf_pct` is filled only by the Windows-counter fallback (LibreHardwareMonitor has no such sensor) |
| `sensors_raw.json` | One snapshot of the sensor list (`SensorId`, `Type`, `Text`, `Value`) - sensor nodes only, no hardware or computer names |
| `manifest.json` | The PowerShell collector's fields (`schema_version` 1, `capture.presentmon`, `capture.sensors`, ...), `mode: "capture"`, `collector.name: "pcdoctor-capture-rs"`, `event_window_days` and `is_admin` set to `null` (not read). Extra keys the analyzer ignores: `collector_resources`, `capture.presentmon.other_frames_removed`, `capture.presentmon.columns` |
| `collector.log` | What it did, and warnings. No file paths |

Privacy (docs/privacy.md): rows of other programs are dropped as they arrive
and only *counted* (`other_processes_removed`, `other_frames_removed`); their
names are not even kept in memory (only a hash, to count distinct programs).
PresentMon's unfiltered CSV, when this program started PresentMon, is deleted
at the end and is never put in the zip. The label is scrubbed like the
PowerShell collector's (user folders, serial numbers, computer and user name).
No computer name, user name, serial number or file path is written.

## Build

Needs Rust 1.80 or newer (`rustup`, <https://rustup.rs>).

```sh
cd collector-rs
cargo build --release          # target/release/pcdoctor-capture(.exe)
cargo test                     # unit tests + end-to-end tests on fixtures
cargo fmt --check
cargo clippy --all-targets -- -D warnings
scripts/check-with-analyzer.sh # makes a run zip from fixtures and runs pcdoctor-analyze on it
```

On Windows, `cargo build --release` with the MSVC toolchain (Visual Studio
Build Tools) gives `target\release\pcdoctor-capture.exe`, a single file that
can sit on the USB stick next to `collector\`.

## Run on Windows

As administrator (PresentMon needs it to record frames), with
LibreHardwareMonitor running and Options > Remote Web Server > Run switched on:

```powershell
# Start PresentMon itself and capture 5 minutes. --start-presentmon takes the exact
# path of the PresentMon file. The collector zip has it as
# PCDoctor-collector\tools\PresentMon-2.6.0-x64.exe; in a git checkout run
# collector\Get-Tools.ps1 first to fetch it into collector\tools. It runs only if it carries a
# valid Intel signature (checked on Windows, as the PowerShell collector does), so
# use the one from the zip or Get-Tools.ps1.
.\pcdoctor-capture.exe --process Game.exe --seconds 300 `
    --start-presentmon ..\collector\tools\PresentMon-2.6.0-x64.exe --label "bench 3"

# Or follow a CSV that a PresentMon you started yourself is writing:
.\pcdoctor-capture.exe --process Game.exe --seconds 300 --presentmon-csv C:\temp\pm.csv

.\pcdoctor-capture.exe --help
```

Other flags: `--lhm-url` (default `http://localhost:8085/data.json`),
`--lhm-file` (a saved `data.json`, for tests), `--no-sensors`, `--interval`
(default 1 s), `--output-dir` (default: `runs` next to the program),
`--start-delay`, `--no-zip`. Drop the zip on the dashboard's Runs page.

The zip is written as `<name>.zip.partial` and renamed when complete; if
zipping fails, the partial file is deleted, the run folder is kept and the
program exits with an error. Ctrl+C stops the capture early: PresentMon is
closed, its unfiltered CSV deleted, and the run so far is written with a
warning. If the program stops on an error after starting PresentMon, it also
closes PresentMon and deletes that file.

At the end it prints its own CPU time and peak memory, and writes them to
`manifest.json` under `collector_resources`.

## Live view (optional)

On the master, open **Live** in the dashboard and start a session. It shows a
samples address once. Give it to the collector:

```
pcdoctor-capture --process Game.exe --start-presentmon tools\PresentMon-2.6.0-x64.exe --live-url https://pcdoctor.example.com/api/live/<token>/samples
```

About once a second the collector sends the new frame times and sensor
readings (NDJSON: `{"type":"frame","t":..,"ms":..}`, `{"type":"sensor",...}`,
and `{"type":"end"}` at the end), and the Live page draws them. Only frame
times and sensor values are sent: no program names, paths or anything else.
`https://` is required, except to this PC or a private network address
(`http://192.168.x.x`, `http://localhost`); an address with a user name or
password (`http://192.168.1.10:80@example.com/`) is refused. Streaming is best
effort and runs on its own thread, so the capture never waits on the network:
if the server cannot be reached, lines wait in a queue of at most 20,000 (the
oldest are dropped first) and the capture carries on. At the end it waits at
most 3 s for the last lines. The run on disk is the record and is uploaded as
usual. The token can only add samples
to that one session.

Tested end to end in the build container: the binary followed a growing
PresentMon file from the fixtures and streamed 900 frames and 10 sensor
readings into a running API; the Live page showed the same average FPS as
the analyzer. Not tested over HTTPS or from a real Windows PC. On
GitHub's Windows runner (a VM) CI runs it with the real PresentMon (accepted;
a copy with one byte changed is refused) and with Windows' counters as the
sensor source.

## Comparing its overhead with the PowerShell collector

**One command** does all of the below except the no-collector baseline. Start
the game, stand in a repeatable scene, then in an administrator PowerShell
window from the repository folder:

```powershell
powershell -ExecutionPolicy Bypass -File collector-rs\scripts\Compare-Overhead.ps1 -Process GTA5.exe
```

It first captures once with PresentMon alone (the baseline: no collector),
then runs 3 rounds of 5 minutes per collector, the order alternating (about
40 minutes in all), and
writes `overhead.md` (paste into `docs/results.md`) and `overhead.csv`:
each collector's whole-process CPU time, peak memory and run time (measured
from outside, start to exit), the CPU use each collector wrote in its own
manifest for the capture window (a second column), PresentMon's CPU use, and
the game's average FPS and 1% low, as mean (lowest to highest). The
whole-process figures are the main ones because the PowerShell collector
filters PresentMon's CSV after the capture window, after it has read its own
usage, while this collector filters during the window. It warns when
the two used different sensor sources. Without Rust installed, take
`pcdoctor-capture.exe` from the `pcdoctor-capture-windows` artifact of a CI
run (Actions > a ci run > Artifacts) and put it next to the script. CI runs
the script once on GitHub's Windows runner (no game there, so no frames).

The details:

The question is what each collector costs the PC *while a game runs*. To
measure it fairly:

- **Same PC, same game, same scene**, one after the other, at least 3 runs
  each (alternate the order), 300 s each, 1 s sensor interval, LibreHardwareMonitor
  running for both, PresentMon 2.6.0 for both. Note the PC (CPU, GPU, RAM,
  Windows build) with the numbers. A low-end PC (4 cores) shows differences
  best; a fast one shows whether they matter at all.
- **Overhead in the manifest.** Both collectors write `capture.overhead`
  (same shape, see `docs/run-format.md`): over the capture's actual length,
  `collector` (this process) and `presentmon` (the PresentMon started with
  `--start-presentmon`, whole lifetime) each give `cpu_seconds`, `avg_core_pct`
  (% of one core), `avg_total_pct` (% of the whole CPU, i.e. divided by
  `logical_processors`) and `peak_working_set_mb`; `total_avg_total_pct` is
  their sum, also printed as "PC Doctor itself used about N% of the CPU during
  the capture." `temperature_reader` is always `null` here (no helper
  process), and `presentmon` is `null` when it was not started by this
  program (`--presentmon-csv`). Numbers are rounded like the PowerShell
  collector's (2 decimals, halves to even). On Windows they come from
  `GetProcessTimes` / `GetProcessMemoryInfo`; on Linux/macOS (tests only) from
  `getrusage`, where the PresentMon figure is the children's total.
- **Collector CPU time and peak memory, whole process.** The script starts
  each collector with `Start-Process -PassThru`, keeps its handle, and after
  it exits reads `TotalProcessorTime` and the peak working set
  (`GetProcessMemoryInfo`), so the work after the capture window counts too.
  Rust also writes `collector_resources` in the manifest (`cpu_seconds`,
  `peak_memory_bytes` = peak working set, measured after zipping). Count only
  the collector process: PresentMon and LibreHardwareMonitor are the same
  programs either way, so leave them out (or measure them separately and
  check they are the same).
- **What the game feels.** Average FPS and 1% low from the analyzer for each
  run, and the same with no collector at all (PresentMon alone) as the
  baseline. A difference smaller than the run-to-run spread is no difference.
- **Sampling accuracy.** `sensors.samples` against `actual_seconds` (does each
  collector manage one sample per second under load?).

Record the results in `docs/results.md` with the PC they came from. No numbers
are given here because none have been measured yet.

## How it works

`src/lib.rs` holds all the logic so it is tested on Linux; `src/main.rs` only
runs the capture loop. One thread: every 250 ms it reads whatever PresentMon
appended (a partial last line is held back until its newline arrives; a line
longer than 64 KiB is dropped and counted as malformed), and on a fixed
schedule it reads LibreHardwareMonitor. Only the optional live view sends
from a second thread. The sensor mapping is a port of
`ConvertTo-PCDoctorSample` in `collector/PCDoctorCollector.psm1`, with the same
sensor names and fallbacks.

Known differences from the PowerShell collector:

- `--process` is required: rows are filtered as they arrive, so the program
  must be known up front (the PowerShell collector can pick the busiest program
  after the capture).
- When LibreHardwareMonitor does not answer, it reads Windows' counters
  (`src/winsensors.rs`: PDH under English counter names, and
  `GlobalMemoryStatusEx`) for CPU load, busiest core, CPU speed, RAM and GPU
  load, and the manifest says `"source": "windows"`. With an NVIDIA card it
  also runs `nvidia-smi` (`src/nvidia.rs`) for the card's temperature, load,
  power and video memory, and the source is `windows+nvidia-smi`. It uses
  only the copy in System32 or the driver store, and only with a valid
  signature from NVIDIA Corporation, or from Microsoft Windows Hardware
  Compatibility Publisher (WHQL) on a file whose CompanyName is exactly
  "NVIDIA Corporation", as the PowerShell collector checks. It does not read
  Windows' graphics-adapter temperature (`D3DKMTQueryAdapterInfo`), which
  the PowerShell collector uses for AMD and Intel cards.
  CI runs it on windows-latest (a VM, no LibreHardwareMonitor): the capture
  records `sensors.source` `windows` with CPU load in every sample. Not yet
  run on a real PC.
- When several sensors could fill one column (e.g. two GPU fans), it takes the
  first in `data.json` order; the PowerShell collector's tree walk ends up
  taking the last.
- Files end lines with `\n`, not `\r\n` (every reader accepts both).

## Not verified

Never run on a real PC with a real game or a real LibreHardwareMonitor.
On Windows, CI (windows-latest, a VM) runs it with the real PresentMon 2.6.0
(its Intel signature is accepted and it starts; a copy with one byte changed
is refused and not run) and with Windows' counters as the sensor source.
Nothing draws frames on the runner, so no frame times are recorded there.
What was checked, on Linux: unit and end-to-end tests
with fixture files (PresentMon 1.x / 2.x / `--v2_metrics` column names from
`docs/verified-facts.md`, `data.json` shaped as LibreHardwareMonitor's
`HttpServer.cs` writes it), the analyzer reading the zip with no "could not be
read" notes, and `cargo check`/`clippy` for `x86_64-pc-windows-gnu` (no link).
Things to check first on a gaming PC:

1. Whether PresentMon lets another program read its CSV while writing it. If
   it opens the file without read sharing, `pcdoctor-capture` cannot open it
   until PresentMon exits, and then reads it all at the end (same result, but
   not live) - check that `frames` in the manifest is non-zero.
2. That `--start-presentmon` passes paths with spaces correctly (Rust quotes
   each argument itself).
3. The sensor mapping on real hardware: compare `sensors_raw.json` with
   `sensors.csv`.
4. The overhead numbers above.
