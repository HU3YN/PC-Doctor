# Running and testing each part

Every command runs from the repository root unless it says otherwise. On
Windows, use PowerShell; where a command differs, both are given. The last
section lists what only the owner's own PC, phone or accounts can prove - CI
cannot.

## One-time set-up

| | Linux / macOS | Windows |
|---|---|---|
| Python environment | `python3 -m venv .venv && . .venv/bin/activate` | `py -m venv .venv; .venv\Scripts\Activate.ps1` |
| Analysis, API, tests | `pip install -e "workers[dev]" -e "api[dev,ai]"` | same |
| Dashboard | `npm --prefix web ci` | same |
| Photo reading | `sudo apt-get install tesseract-ocr` | [UB-Mannheim installer](https://github.com/UB-Mannheim/tesseract/wiki) |

## The parts

| Part | Run it | Test it |
|---|---|---|
| Whole app | Windows: double-click `Start-PCDoctor.cmd`. Anywhere with Docker: `docker compose up -d --build`, then <http://localhost:8080> | `pytest api -q` and `pytest workers -q` (run them separately: they cannot share one pytest run) |
| Analysis only | `pcdoctor-analyze path\to\run-folder` (a folder, not the zip: unzip it first) | `pytest workers -q`; `pcdoctor-analyze rules` |
| Dashboard (dev server) | `npm --prefix web run dev` (with the API on port 8000) | `npm --prefix web test`, `npm --prefix web run lint`, `npm --prefix web run typecheck` |
| Collector (PowerShell) | On the PC: double-click `collector\PCDoctor.cmd` | Windows only: `Invoke-Pester collector/tests` (Pester 5) |
| Queue path and monitoring | Set `REDIS_PASSWORD`, `PCDOCTOR_METRICS_TOKEN` and `GRAFANA_PASSWORD` in `.env`, then `docker compose -f docker-compose.yml -f docker-compose.scale.yml up -d --build`; see [deploy/README.md](../deploy/README.md) | CI's `docker compose` job does the same end to end |
| PostgreSQL 16 to 19 copy | `docker compose up -d` on a computer that still has the old `pgdata` volume; `docker compose logs db-upgrade` shows each table's row count | CI's `docker compose` job copies a small PostgreSQL 16 database, checks the row count, and checks that a second start copies nothing |
| Go upload service | `cd upload-service && go run .` | `cd upload-service && go test -race ./...`; fuzz: `go test -run xxx -fuzz=FuzzCleanRun -fuzztime=60s .` |
| Load test | `k6 run deploy/loadtest/upload.js` (after `python deploy/loadtest/make_run.py`) | - |
| Discord bot | `cd bot && pip install -e ".[dev]"`, set its variables ([bot/README.md](../bot/README.md)), `python -m pcdoctor_bot` | `cd bot && python -m pytest -q` |
| Discord/Google sign-in | Set the variables in [oauth.md](oauth.md), restart | Covered by `pytest api` against a stand-in provider |
| AI troubleshooter | Put `ANTHROPIC_API_KEY` in `.env` (set a spending cap), restart, "Ask the troubleshooter" on a run | `python eval/agent_eval.py --synthetic --limit 3` (each case is one paid call) |
| Rust capture collector | `cd collector-rs && cargo build --release`, then on Windows, as administrator, still in `collector-rs`: `target\release\pcdoctor-capture.exe --process Game.exe --start-presentmon ..\collector\tools\PresentMon-2.6.0-x64.exe`. In a git checkout that file exists only after `collector\Get-Tools.ps1` has run (or `python api/pcdoctor_api/services/collector_build.py fetch-presentmon collector`); from the collector zip, use `PCDoctor-collector\tools\PresentMon-2.6.0-x64.exe` | `cd collector-rs && cargo test`; `bash scripts/check-with-analyzer.sh` (Linux) |
| Live view | Dashboard > **Monitor** > **Start a live session**, then add `--live-url <address>` to the Rust collector; or **Monitor this PC** in the portable dashboard's PC Doctor window | `pytest api/tests/test_live.py -q`; `cargo test live`; `Invoke-Pester collector/tests` (Monitor.Tests.ps1) |
| Build comparison | A run's page, "Compared with the same build" (needs 5+ runs of the same card and game) | `pytest api/tests/test_compare.py -q` |
| Sensor node firmware | `cd sensor-node/firmware && pio run -t upload` ([README](../sensor-node/README.md)) | Host tests: `make -C sensor-node/firmware/test_host` (Linux, or Windows with MSYS2 make and gcc) |
| Sensor receiver | `cd sensor-node/receiver && python -m case_sensor` | `cd sensor-node/receiver && python -m pytest -q`; without hardware: `python -m case_sensor --simulate --loss 0.05` |
| Frame-time model and benchmark | `cd ml/frames`, then `python train.py`, `python evaluate.py`, `python export_onnx.py`, `python benchmark.py` ([README](../ml/frames/README.md)) | `cd ml/frames && python -m pytest -q` |
| Debug-LED reader | `cd ml/leds`, then `python train.py --data data`, `python predict.py photo.jpg` | `cd ml/leds && python -m pytest -q` |
| Diagnosis scoring | `python eval/run_eval.py` (`--real-only` for the 9 real cases only) | - |
| Photo reader scoring | `python eval/photo_eval.py` (needs `eval/photos/labels.csv`); `--synthetic 40` for a plumbing check | `pytest eval/tests -q` |
| Fuzz tests | Long run: `PCDOCTOR_FUZZ_PROFILE=long pytest -c fuzz/pytest.ini fuzz` (Windows: `$env:PCDOCTOR_FUZZ_PROFILE="long"` first) | Short run: `pytest -c fuzz/pytest.ini fuzz` |
| Collector release | Push a tag: bump `$script:CollectorVersion`, then a matching tag, e.g. `git tag -a collector-v1.0.2 -m ... && git push origin collector-v1.0.2` (or "Run workflow" on `release collector` to build only, with no attestation and no release) | `gh attestation verify PCDoctor-collector.zip --repo HU3YN/PC-Doctor`, whose output must name `refs/tags/collector-vX.Y.Z`; the zip's SHA-256 equals the one on the Get page of a server at the same commit (a server that has the pinned PresentMon, as the Docker image does) |
| Python lock file (Docker image) | After changing a dependency in `api/pyproject.toml`: `pip install uv && python api/lock.py`, commit `api/requirements.lock` | `pytest api/tests/test_lock.py -q` |
| Security checks | - | `pip-audit --skip-editable`, `npm --prefix web audit --omit=dev`, `govulncheck ./...` in `upload-service`, `gitleaks git .` - all run weekly in `.github/workflows/security.yml` |

For the ML folders, use their own environment so the large PyTorch install
stays out of the main one: `python -m venv ml/frames/.venv`, then
`pip install torch --index-url https://download.pytorch.org/whl/cpu` and
`pip install -r ml/frames/requirements.txt -e workers` (and the same for
`ml/leds`). With an NVIDIA GPU, install the CUDA build of PyTorch instead to
benchmark it.

## What only the owner can prove

CI has no real game, no display, no phone, no ESP32 and none of the owner's
accounts. Each row is untested until the owner does it, unless it says
**Proven**: those were shown by the owner's real runs (docs/results.md, the
cases in `eval/cases/`). CI's Windows job fetches PresentMon, runs the load
check, and runs a full install-read-remove capture with the temperature driver
on a GitHub runner (a VM) on every change; it also runs the Rust collector
with the real PresentMon and with a changed copy (refused).

| What | Where | How to know it worked |
|---|---|---|
| A capture on a real gaming PC | Your PC, with the collector zip from a release or a server (PresentMon is inside) and LibreHardwareMonitor running | **Proven 2026-12-02 and 2026-12-07** (release zips 1.0.0 and 1.0.1 on the owner's PC). The run shows frame-time and temperature charts and no "could not be read" notes |
| The bundled PresentMon runs | Same, straight from the unpacked zip, with no internet | **Proven 2026-12-07** (from the 1.0.1 zip; with internet). `collector.log` names `tools\PresentMon-2.6.0-x64.exe`; no warning about its signature; `presentmon.csv` has rows |
| PC Doctor's Setup and the update check (dashboard 1.0.0) | Your PC, with `PCDoctor-Setup-1.0.0.exe` from the dashboard release: run it, Install, Finish with "Start PC Doctor"; later run it again while PC Doctor is open; then Settings > Apps > PC Doctor > Uninstall | Not proven yet (written 2026-12-20 without a Windows PC; CI installs, checks, updates over a running copy and uninstalls silently on GitHub's runner). SmartScreen warns (not code-signed: More info > Run anyway). No administrator prompt; PC Doctor opens from `%LOCALAPPDATA%\Programs\PC Doctor` with no warning about the folder; one Start menu and one desktop shortcut (no second pair after the first start). The second Setup closes PC Doctor by itself and your runs are still there. The uninstaller asks about the data with No as the default. Once a second dashboard release exists, the PC Doctor window shows "PC Doctor x.y.z is out" and "Download the update" opens its page |
| The Test center (dashboard 1.0.0, collector 1.0.10) | Your PC, PC Doctor from Setup: **Tests** in the dashboard's menu; start Check this PC, then a Full bench workup, then each test once, and Stop one part way | Not proven yet (written 2026-12-24; CI runs a check, a one-step workup, the CPU load test and stops through request files on GitHub's runner). No console window opens; Windows asks for administrator rights for the tests that need them and the page waits for the answer; the live numbers move every second; Stop keeps the result; each result opens by itself. On the 9800X3D, note the CPU load test's watts and temperature with AVX2 next to the SSE kernel's 112 W and 65 C (results.md) |
| Monitor this PC and the CPU load test (collector 1.0.9) | Your PC, from the portable dashboard: **Monitor this PC** (yes to the temperature driver), then **CPU load test** for 5 minutes, then the power test with the browser's graphics load test | Not proven yet (written 2026-12-16 without a Windows PC; CI runs a 30-second test on GitHub's runner). The live page shows the readings every second and the full sensor list; the result opens by itself with the score and no calculation errors on a stable PC; the CPU temperature climbs and the heat and throttling checks judge it. Close the monitor's window (not Q) once: PawnIO must be gone a few seconds later (Settings > Apps, and `sc query PawnIO` says it does not exist) |
| The load check waits when no game is running | Your PC: start a capture on an idle desktop, then start a game | It says nothing seems to be running and waits; the capture begins by itself once the game is under load; the manifest's `capture.load_at_start` has `busy: true` and `waited_seconds` above 0. Also try Enter (captures anyway) and leaving it idle for 3 minutes (the run carries the idle warning) |
| The load check counts a game that is only lightly loaded | Your PC: start a capture while a game capped at 60 fps runs (GPU often under 30%) | **Proven 2026-12-01** (GTA V at a 60 fps cap: `busy: true` at GPU 11%, `drawing_process` `GTA5.exe`, no wait). The capture starts without the 3-minute wait; the manifest's `capture.load_at_start` has `busy: true` and `drawing_process` names the game (for example `GTA5.exe`). A program counts when it uses the GPU's 3D engine at 1% or more and is not a Windows shell process or a game launcher, on top of "GPU 30% or CPU 50%". From 1.0.3 a drawing program must also be the window in front in most readings. From 1.0.5 a busy CPU with a quiet GPU counts as a stress test even while something draws behind it, and no window in front or a Store app's window counts as not known (the in-front check is skipped). Observed on 2026-11-29: GTA V at GPU 4% was called idle before this rule |
| A git copy fetches PresentMon by itself | A PC with internet and a git checkout (no `collector\tools` folder): start a capture | The collector says it is fetching PresentMon, `tools\PresentMon-2.6.0-x64.exe` appears, and the run has frame times. With `-NoDownload`, or offline, the capture runs without frame times and says so |
| A git copy fetches the temperature files by itself | A PC with internet and a git checkout (no `collector\tools\PawnIO_setup.exe`), as administrator: start a capture and answer yes at the driver question | The collector fetches the files (`Get-TemperatureTools.ps1`), installs the driver, reads the CPU temperature and removes it; `capture.temperature_driver.files_fetched` is `true`. CI's Windows job now does the same: it deletes the files and checks that the collector fetches, installs, reads and removes |
| nvidia-smi is used on an NVIDIA PC | The owner's PC (RTX 5080), as administrator: run a capture | **Proven 2026-12-01** (the uncapped GTA V run: `windows+nvidia-smi`, 43.0 C from nvidia-smi against 43.0 C from Windows' counters). The manifest's `capture.sensors.source` is `windows+nvidia-smi`. If it is not, read the lines starting `nvidia-smi:` in `collector.log`: they list each place looked at, its signature and its company name |
| RAM in one channel is flagged only when it is | The owner's PC, then a PC with both sticks in slots of one channel | Real bank labels were seen on 2026-11-29: `P0 CHANNEL A` and `P0 CHANNEL B` on the owner's PC (both sticks are named `DIMM 1`). `memory.single_channel` now also fires when 2 or more sticks all report the same channel; labels that are missing or have no channel change nothing. The owner's pair must not be flagged (**proven**: not flagged on any of the 9 real cases); a pair on one channel must be (not yet seen on a real PC) |
| A real CPU temperature through the temporary driver | The owner's Ryzen 7 9800X3D, as administrator, LibreHardwareMonitor closed, answer yes | **Proven 2026-12-01** (46.5-54.0 C, `librehardwaremonitorlib`). `sensors.csv` has a plausible `cpu_temp_c` (not empty, not 0 or 255); the manifest says `capture.sensors.source` is `librehardwaremonitorlib` (GitHub's runner is a VM and proves only that the sensor is found) |
| The driver prompt and its removal on a real PC | Same, then look in Settings > Apps > Installed apps and `services.msc` | **Proven 2026-12-01** for the prompt and removal (`asked`, `installed_by_collector` and `removed` all true; the run also removed a PawnIO left by a capture closed mid-way). Not checked by hand in Settings > Apps. The prompt appeared with default no; after the capture PawnIO is gone from both; `capture.temperature_driver` has `installed_by_collector: true` and `removed: true`. Also try: answer no (no driver, a warning about CPU temperature), close the window mid-capture (the next run as administrator removes it) |
| Memory Integrity (HVCI) on | Same PC with Windows Security > Device security > Core isolation > Memory integrity switched on | **Proven 2026-12-01** (Memory Integrity on; the driver loaded and the temperature was read). The driver loads and the temperature is read, or the run says clearly that it could not be |
| A game with anti-cheat after the driver is removed | Same PC: run a capture with the driver, then start an anti-cheat game | The game starts and plays normally; also note whether it objects while the driver is loaded (the prompt says to close such games first) |
| LibreHardwareMonitor sensor names on real hardware | Same | **Proven 2026-12-01** for the owner's Ryzen 7 9800X3D and RTX 5080 through LibreHardwareMonitorLib (the temporary driver); the LibreHardwareMonitor program's web server is not yet tried on a real PC. `sensors.csv` has CPU and GPU temperature columns filled in |
| The Rust collector against the PowerShell one | Same PC, same game, same scene. One command, as administrator, with the game running: `powershell -ExecutionPolicy Bypass -File collector-rs\scripts\Compare-Overhead.ps1 -Process GTA5.exe` (a baseline with PresentMon alone, then 3 rounds of 5 min each, order alternating, about 40 min). `pcdoctor-capture.exe` comes from `cargo build --release`, or from the `pcdoctor-capture-windows` artifact of a CI run, put next to the script | It writes `overhead.md`: each collector's whole-process CPU time, peak memory and run time (measured from outside, start to exit), its in-window CPU from its own manifest, PresentMon's CPU, average FPS and 1% low, with the spread. Paste it into [results.md](results.md). CI runs the script once on GitHub's Windows runner (no game, so no frames) |
| Live view from a real PC | Master and a second PC on your network | The Live page updates while the game runs |
| Diagnosis accuracy | Labeled cases in `eval/cases/` ([fault-testing.md](fault-testing.md)) | `python eval/run_eval.py --real-only`, with the case count. 9 of 9 on 2026-12-20 (rules 2026.12.25; one game on one PC) |
| Photo reading on real phone photos | Your phone, real error screens | `python eval/photo_eval.py`, as "N of M" |
| The QR photo flow | Your phone on the same network | A photo arrives in **Photos** |
| The AI helper and troubleshooter | Not planned: off by the owner's choice (no API key, 2026-12-13) | Would need a key with a spending cap; answers should cite only the run's findings |
| Discord and Google sign-in | Not planned: off and hidden by the owner's choice (2026-12-13) | Would need Discord and Google developer apps |
| The Discord bot | A server whose moderators approved it | `/diagnose` with a run zip replies with a summary |
| The start script's Docker route | Windows with Docker Desktop | `Start-PCDoctor.cmd` opens the dashboard |
| The first collector release | Push a `collector-v...` tag | **Done 2026-12-01** (collector-v1.0.0): the zip and its hash are on the release, the zip holds `tools/PresentMon-2.6.0-x64.exe` and `PresentMon-LICENSE.txt`, and rebuilding from the tag gives the same SHA-256. `gh attestation verify` passed on the owner's PC on 2026-12-08 (1.0.0 and 1.0.2), and later for 1.0.3 to 1.0.7 (results.md); 1.0.8 still to check. The release has the zip and its hash, `gh attestation verify` passes, and the zip contains `tools/PresentMon-2.6.0-x64.exe` and `PresentMon-LICENSE.txt` |
| The Rust collector's Windows-counter fallback | Your PC with LibreHardwareMonitor closed | CI checks it on GitHub's Windows runner (a VM) since 2026-12-02; a real PC is still open. `sensors.csv` has CPU load, speed, RAM and GPU load; the manifest says `"source": "windows"` |
| Cloud hosting | An AWS account and a domain, HTTPS only | [deploy/README.md](../deploy/README.md) section 3 |
| k6 throughput | Your PC or the cloud server | Record requests per second and error rate at a stated load |
| The model and LED reader on real data | Real labeled cases and LED photos | The same scripts with real data; record counts, not just percentages |
| GPU inference speed | **Proven 2026-12-13** (the owner's RTX 5080, two runs, results.md). Your PC's GPU. One command: `powershell -ExecutionPolicy Bypass -File ml\frames\Run-Benchmark.ps1` (installs PyTorch with CUDA 12.8 and onnxruntime-gpu into `ml\frames\.venv`, about 3 GB the first time; trains, exports, times) | It writes `ml\frames\out\benchmark.md`, which names the GPU and says which engines really ran on it; one that could not (missing CUDA libraries) is listed with the reason, never timed on the CPU. CI runs it `-CpuOnly` on GitHub's Windows runner |
| The sensor node | ESP32 and SHT31, USB powered, never wired to the PC's headers | The receiver's summary: sample rate and packet loss |
