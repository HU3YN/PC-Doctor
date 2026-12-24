# PC Doctor: state and plan

This file is the handoff between work sessions. To continue, start a session
on this repository and say: "Read docs/plan.md and carry out 'Plan for the next
session', starting at Step 0."

## Start here (2026-12-24)

- **Released 2026-12-24 (tags pushed by the owner, release jobs green):**
  collector 1.0.10 and dashboard 1.0.0, both at cd6cbab. The dashboard
  release has `PCDoctor-Setup-1.0.0.exe` (per-user installer, no
  administrator rights, into `%LOCALAPPDATA%\Programs\PC Doctor`; a newer
  Setup updates a running copy and keeps the data; the uninstaller asks
  before deleting it, default no) and the portable zip, each with its
  SHA-256 and attestation. The PC Doctor window asks GitHub for a newer
  dashboard release at start and once a day ("Check for updates" turns it
  off) and its button only opens the release page. Collector 1.0.9 was
  released 2026-12-19 at e1ba573. Release notes:
  `docs/release-notes/collector-v1.0.9.md`, `collector-v1.0.10.md`,
  `dashboard-v1.0.0.md`. Not done: rebuilding 1.0.9 and 1.0.10 from their
  tags to compare SHA-256, and `gh attestation verify` on 1.0.8 to 1.0.10.
- **The owner's first real-PC workups (2026-12-18/19),** on the Ryzen 7
  9800X3D + RTX 5080 desktop (32 GB DDR5) and an HP Spectre x360 laptop
  (i7-1065G7, soldered LPDDR4, NVMe). Found and fixed (results.md, "First
  bench workups on real PCs"):
  - CPU load test too light: 84 W and 54 C on the 9800X3D, since each unit
    was one chain of dependent square roots. Load test version 2 is a vector
    load in the core's cache: Vector4 (SSE) drew 112 W at 65 C from the
    PC Doctor window; 1.0.10 runs `Vector<T>` (AVX2) on Windows PowerShell
    5.1 from the bundled, SHA-256 pinned `System.Numerics.Vectors.dll`. A
    vector kernel is used only when it matches the plain code bit for bit.
    Scores are not comparable with version 1. The AVX2 load is not yet
    measured on a real PC.
  - Quick memory test: one pass over 14.1 GB took 9.5 s. Quick now runs
    whole passes for at least 3 minutes, Standard at least 15 minutes and
    three passes; a clean run under 3 minutes (or stopped inside its first
    pass) is some evidence, not good evidence. The percentage no longer
    drops back at the end.
  - Workup estimate: it said about 32 minutes for a run that took 9.5. The
    estimates now follow that run with a margin, about 17 minutes for all
    five steps.
  - Startup publisher: Realtek's and AMD's driver-store helpers showed
    "Microsoft Corporation" (Microsoft's hardware signer). The file's
    company now comes before its signer.
  - Laptop false alarms: soldered RAM was told to turn on XMP (LPDDR4 rated
    4267 runs at the platform's 3733); the firmware speed limit warned on a
    laptop that held 174% of base speed in the load test; a healthy NVMe
    measured 253 MB/s with 30-46 ms stalls while BitLocker was decrypting C:.
    Now soldered memory passes, the firmware limit is a note on a laptop
    unless the same run shows a slow CPU or throttling, and the disk test
    records BitLocker's state before and after and is not judged slow during
    a conversion.
- **Test center (2026-12-20 to 24):** every test runs from the app. The
  dashboard's **Tests** page (`/bench`, master only, shown while the PC
  Doctor window on this PC is running) starts Check this PC, the Full bench
  workup, the CPU load, power, memory, disk and network tests and Monitor,
  with the window's options and estimates, and shows them live (percent,
  clock, live numbers with small charts, workup steps, Stop, the result
  link). The window starts every test the same way, hidden: no console
  window, Windows' own administrator question where needed. The page and
  the window talk through the `bench` folder (request files in, `status.json`
  out; `GET /api/bench`, `POST /api/bench/start` and `/stop`, start and stop
  only from this PC). The collector scripts gained `-ProgressJson` and
  `-StopFile` for it. CI runs a check, a one-step workup, the CPU load test
  and stops through request files on GitHub's runner; not yet on a real PC.
- **Also merged 2026-12-17 to 20:** the customer service report rewrite
  (summary first, plain words per finding, one line per bench test, small
  print details; see the earlier state below); first-run convenience (a
  check sent by the window opens the full run for a signed-in technician,
  "What next" under the diagnosis, shorter setup and sign-in, "Show the
  password"); bug hunt 7 (workup step timing, keys and one workup at a time;
  device tests left the camera or microphone on; Board dates by the shop's
  calendar; Before you start on locked and suspended BitLocker drives;
  startup paths with spaces and network shares; advice no longer
  contradicting itself on XMP, RAM and CPU heat; a test that docs/rules.md
  matches the rules and thresholds); bug hunt 8 (a desktop with a UPS is not
  a laptop; a memory test stopped inside its first pass is some evidence;
  the memory percentage). Then Test center fixes from Windows CI
  (2026-12-20 to 24): no job stuck busy, a hidden start that cannot wait on
  a prompt, and a `status.json` that stopped updating while the server read
  it.
- **Rules:** 2026.12.23 (bug hunt 7), 2026.12.24 (the workups), 2026.12.25
  (bug hunt 8), all changed verdicts only: still 58 fault types. Real cases
  9 of 9.
- **Security workflow:** pip-audit skips CVE-2026-137940 (Pillow 13.0.0,
  the newest, has no fix), with the owner's OK. Remove the
  `--ignore-vuln` in `.github/workflows/security.yml` and update
  `api/requirements.lock` as soon as Pillow ships a fix.
- **Next for the owner:** install `PCDoctor-Setup-1.0.0.exe` on the desktop
  and the laptop, then run every test from the **Tests** page on both,
  including a workup, and send the result links (testing.md says what to
  look for, for Setup and for the Test center); the CPU load test's watts
  and temperature with AVX2 on the 9800X3D; `gh attestation verify` on the
  new downloads.
- **Decisions still open for the owner:** the password minimum of 10
  characters (keep or lower); two orange buttons on a run page (which one
  leads); a workup step shown as "skipped" or "failed" when the
  administrator window never opens; the 60 ms limit under which a second
  click counts as a worn switch's double click in the mouse test; code signing through SignPath (SmartScreen warns on
  Setup until then); an offline report or a hosted site for normal users; a
  new name.

## Earlier state (2026-12-13 to 2026-12-20)

- **Branches and CI:** unchanged (see "Earlier state (2026-12-09)"): work on
  a `claude/...` branch, fast-forward `claude/festive-cray-nw5hzp` once both
  workflows are green. There are now 23 checks (a Windows job runs
  `ml/frames/Run-Benchmark.ps1 -CpuOnly`). Force-pushes are refused here:
  fix a commit before pushing, or push a new branch.
- **Released:** collector 1.0.7, tagged by the owner at 448df44; the zip
  rebuilt from the tag is byte-identical (SHA-256 669c0ab6..., 31 files) and
  `gh attestation verify` passed on the owner's PC (results.md). New in it:
  the result is sent back to the dashboard it came from and opens by itself
  (send-to.txt, asked first; opened from the non-elevated window), Device
  Manager problems, the page file, which disk holds each drive letter, the
  network-drive message, one question fewer.
- **Measured on the owner's PC 2026-12-13:** run 12 (Game capture from the
  PC Doctor window, 1.0.7): the new checks read real data; 7 hitches at a
  cutscene with the 180 cap on, labelled stutter by the owner (ninth real
  case; rules and model 9 of 9, the first case neither was tuned with in
  view). Model speed, two runs, all six engines (phase 8 done): batch 1 is
  fastest on the CPU with ONNX Runtime (0.048 ms), batch 256 on the GPU
  (about 0.41 ms). PyTorch's GPU rows in those runs left out the copies that
  ONNX Runtime's include; benchmark.py times both the same way since, so a
  third run gives comparable PyTorch GPU figures.
- **Also done 2026-12-13/14 (no owner input):** the ESP32 firmware is built
  for esp32dev in CI (job "sensor node firmware (ESP32 build)", 24 checks
  now; no warnings, RAM 15.8%, flash 74.5%; never flashed); rules 2026.12.11
  (disk errors on a drive that is not listed: no "replace the SATA cable",
  but still a warning, since a dead internal drive also drops out of the
  list) and 2026.12.12 (`os.long_uptime`, a note from 7 days without a
  restart; 38 fault types); benchmark.py times PyTorch on the GPU with the
  same copies as ONNX Runtime (`timing_includes` in the report).
- **Collector 1.0.8 is released** (tagged by the owner at bd5e6c2 on
  2026-12-15; the rebuild from the tag is byte-identical, SHA-256 0e1e87ba...;
  release notes
  `docs/release-notes/collector-v1.0.8.md`): hardening from an independent
  review of the send-back feature (2026-12-14: the hand-off creates its side
  file new and refuses a reparse-point temp folder; `\z` anchors;
  case-sensitive send-to.txt) and `restart_pending`. The same review's web
  and API fixes are live: only uploads are remembered for before/after, and
  only the same PC (CPU and motherboard) is offered; `/compare?ka=&kb=`
  redacted in both logs; no send-to.txt for `127.1`/`0.0.0.0`/`localhost.`;
  `no-store` on a zip that has one. Next for the owner: `gh attestation
  verify` on the 1.0.8 zip.
- **Also new 2026-12-14:** "Analyse them again" on the Runs page
  (`GET`/`POST /api/runs/reanalysis`, up to 100 runs or 30 s per click,
  missing and unreadable uploads skipped); rules 2026.12.13
  (`os.restart_pending`, 39 fault types).
- **Done 2026-12-15, third part (shop bench tools, owner's request "make it
  useful at work"):** in the PC Doctor window, all merged with Windows CI green:
  **Monitor this PC** (Watch-PCDoctor.ps1 streams sensors every second to a live
  session, created through the launcher-only route `POST /api/live/launcher`
  with a per-start key; the Monitor page shows tiles, history and an "All
  sensors" table with min/max/average like a hardware monitor, plus "Copy as
  text"); **CPU load test** and **Power test** (every thread, each result
  checked for calculation errors; the run is uploaded and diagnosed, rule
  `cpu.stress_errors`); a **graphics load test** in the browser (an original
  WebGL2 scene, FPS and a score; only run on a software renderer so far);
  **Memory test** (patterns over most of the free RAM from Windows, rule
  `memory.test_errors`; or Windows Memory Diagnostic at the next restart);
  **Save event logs** (.evtx kept on the PC, never uploaded) and the opt-in
  `-AllEvents` event list with an "Event log" section on the run page. Rules
  2026.12.17, 41 fault types. Round 3 of reviews also merged: CI hardening,
  portable dashboard fixes, sign-in fixes, ML fixes, plain wording, docs audit.
  Next for the owner: tag collector 1.0.9 (all of the above is in it); try
  Monitor this PC, the CPU and graphics load tests and the memory test on the
  9800X3D + RTX 5080 and send the result links.
- **Customer service report (2026-12-16):** **Service report** on a run's
  page and on Compare runs (`/runs/:id/report`, `/compare/report`) prints the
  result for the customer on one or two pages: shop details (Account page,
  `GET`/`PUT /api/settings/shop`, new `settings` table), customer and device,
  the PC, the tests run (quick check, capture, CPU load test, memory test),
  findings under "Needs fixing" / "Worth knowing" / "Checked and fine" with
  each summary's first sentence, key readings, before and after, work done
  and notes (saved with a work-log entry through `PATCH
  /api/worklog/{id}/report`; the customer's name stays out of exports, search
  and the AI helper). Guests get "Print this result" (`/r/:key/report`).
  Migration `e4b7c2a9d1f3`. Not yet printed on a real printer.
  **Reworked 2026-12-20 for the customer** (`web/src/customerReport.ts`): a
  summary first ("What we found", "What we did", "What we recommend", from
  the severities and the typed work done and notes, which print there), each
  finding in plain words for the common fault types (from its own evidence;
  others keep title and first sentence), one line per bench test ("Storage,
  drive C: ...: reads 2,677 MB/s, writes 1,452 MB/s, no errors. Normal speed
  for this kind of drive."), clean test results no longer under "Worth
  knowing", and a small-print "Details" part with the exact numbers (QD1,
  IOPS, jitter, explained), the technician's finding titles, the checks that
  passed and the words used. Typical runs (quick, disk, network, CPU, memory,
  before and after) print on one Letter or A4 page in Chrome.
- **Also new 2026-12-16 (all merged, Windows CI green):** **Battery report**
  (from Windows' own battery report; wear, cycles, calibration, drain; serial
  and computer name never kept); **Disk test** (sequential and random reads
  and writes past Windows' cache on a chosen drive, every block checked;
  `storage.slow_disk`, `storage.disk_test_errors`); **Network test** (pings
  to the router and the internet, DNS times, Wi-Fi signal; no network names,
  MAC or IP addresses kept; four `network.*` checks). Disk test and Network
  test buttons in the PC Doctor window. Rules 2026.12.20, 51 fault types.
  Bug hunts 4 and 5 (11 agents) merged: the Monitor page survives a failed
  poll; the window keeps waiting for a test still running past its limit;
  internet loss is no longer blamed on Wi-Fi; load-test runs are not judged
  as game captures; lower hard-disk speed minimums; a new battery above its
  design capacity is not "wearing fast"; junk values in a zip reach the page
  as blanks; NUL characters no longer fail a save on PostgreSQL. Collector
  1.0.9 (untagged, owner: "Not yet") holds all collector changes since 1.0.8.
  Next for the owner: try the disk, network and battery tests on a desktop and
  a laptop and send the result links; the hard-disk and SATA SSD speed
  minimums and the 6 GHz Wi-Fi band label are estimates until real runs come
  in; a VPN's gateway is pinged as "the router".
- **Also new 2026-12-16, later (all merged, Windows CI green):** **Full bench
  workup** button in the PC Doctor window (ticked tests run one after another,
  administrator asked once); **Device tests** page (screen colours, keyboard,
  mouse, touch, speakers, microphone, camera; Pass/Fail/Skip, copy as text);
  **Before you start** box on the run page (BitLocker on: get the recovery key
  first; activation; restore points; TPM; Secure Boot; no keys read);
  **Startup programs** (what starts with Windows, busiest programs, "worth a
  look" items; file names only); **Job board** (a stage on each work-log entry,
  a Board page, a printable check-in slip, jobs stuck over 3 days marked;
  migration `b7d3f1a6c2e8`). Rules 2026.12.22, 58 fault types. Bug hunt 6
  merged: API (private links in the compare-report log, member Delete of a
  shared run, upload size before reading), upload service reads zips as the
  API does, CPU load test on over 64 threads, web upload and focus fixes.
  Next for the owner: print a check-in slip; try the workup, device tests and
  the new run page sections on a desktop and a laptop (BitLocker read without
  administrator rights and the startup on/off state are unconfirmed on real
  PCs). Open: sign-in limit is per address, not per username.
- **Done 2026-12-15, second part (seven review agents, then fixer agents):**
  every part was reviewed and about 50 findings fixed, each with tests, all
  merged with CI green. API: 4 MB body limit before sign-in (`bodylimit.py`,
  nginx 4m outside the upload routes), photo EXIF and compare 500s, worker
  Redis retry, Redis live-session cap. Collector 1.0.9 (merged, not tagged):
  paths in event text scrubbed (Ntfs 55 named files), PSModulePath locked when
  elevated, TLS 1.2 for uploads, exact signer match; launcher taskkill.
  Rust collector: live upload off the capture thread, URL userinfo refused,
  PresentMon and raw CSV cleaned up on errors and Ctrl+C, partial zip,
  64 KiB line cap; Compare-Overhead now measures each collector's whole
  process (the PowerShell figure left out its CSV filtering before). Web:
  Before and after says what changed, either order, guest list; Look up dead
  end; collector text follows the zip; alt-tab gaps shaded; work log on
  phones. Go upload service: replies to slow uploads (the 30 s write timeout
  lost the share key), in-flight cap, header check like Python, Redis-down
  metric and alert; worker settles a killed worker's jobs (BLMOVE). Sensor:
  receiver survives big datagrams and stray senders, firmware loop watchdog.
  Rules 2026.12.15: flat Ryzen clock no longer "passes" throttling, CPU heat
  judged on 10 s held (critical only at 100 C held), firmware limit by
  duration, GPU hot spot titles and the AMD 110 C line, disk errors from a
  missing drive listed after the capture, drive advice by type, PCIe
  corrected errors worded gently. Real cases 9/9. Long fuzz runs clean.
  Collector 1.0.8 released: rebuild from the tag byte-identical.
  Next for the owner: `gh attestation verify` on 1.0.8; tag 1.0.9; `git pull`
  and the newest `pcdoctor-capture-windows` CI artifact before the overhead
  test (the script and the Rust collector changed).
- **Done 2026-12-15 (no owner input):** a bug review of 2026-12-13/14 found 7,
  all fixed: the collector and the PC Doctor window open the result with
  `?sent=1` so a sent-back check offers "Before and after" again (the page
  strips the marker); reanalysis time limit; `-Non...` switch prefixes;
  `Run-Benchmark.ps1 -CpuOnly` replaces a CUDA PyTorch; Safari drop
  highlight. A ninth demo run, "Slow office PC", shows the newer checks
  (hard disk, no page file, Device Manager, restart pending, uptime).
- **Owner's choices (2026-12-13):** PC Doctor stands on its own: no API key
  (the AI helper stays off) and no Discord or Google sign-in (both hidden
  unless set up; the code stays, off). Waiting on decisions: an offline
  report or a hosted site for normal users; a new name; code signing
  (SignPath); an update check that contacts GitHub.
- **Waiting on the owner (a reminder was sent 2026-12-13 19:00 Pacific):** the
  Rust vs PowerShell overhead test, `collector-rs\scripts\Compare-Overhead.ps1
  -Process GTA5.exe` as administrator with GTA V in front (about 40 min with the baseline; the
  exe from the `pcdoctor-capture-windows` CI artifact, run 49151131452,
  expires 2026-12-27). Later: the laptop test of send-back (does the
  diagnosis open by itself after the admin prompt?), a capture of another
  game, a third benchmark run.
- **Not done, needs real data:** WHEA reading on a non-English Windows
  (needs one WHEA-Logger event 17 as XML; the field names could not be
  checked from here, so nothing was guessed); photo-reader accuracy (needs
  real photos).
- **The owner's own learning changes** (roadmap.md, "A change to make
  yourself"): leave those to the owner, e.g. the Rust collector picking the
  game by GPU time.

## Earlier state (2026-12-10)

- **Security audit, 2026-12-10 (details in threat-model.md, all merged after a
  green CI run):** web lockfile (cross-spawn, minimatch); analysis input
  limits (sensors 20,000 rows, JSON 1 MB, events 4 MB); release attestation
  only for `collector-v*` tags; k8s pods hardened (seccomp, no service-account
  token, read-only root, non-root web and Grafana) and Terraform `admin_cidr`
  /24 or narrower; zips with a huge index refused before opening, in the API
  and the Go upload service (a 94 MB zip made zipfile use 949 MB); the upload
  service at most 2 uploads at once and no second in-memory copy (one 190 MB
  upload: 1,021 MB of Go heap before, 576 MB after, both incl. the test's own
  380 MB); spool files older than a day swept by the worker; IPv6 rate limits
  per /64; the live-samples limiter checks the token first and forgets idle
  callers; the route access-control test walks the OpenAPI paths (it had
  checked 2 routes); guests cannot mark uploads as demo data; collector 1.0.6
  (below). Not changed, recorded as accepted: a duplicate upload says the file
  was uploaded before; a member's delete of a run they uploaded first removes
  it for later uploaders too; k3s installed unpinned; Redis password on the
  command line.
- **Collector 1.0.6 is released** (the owner tagged 98446bf on 2026-12-10; the
  zip rebuilt from the tag is byte-identical, SHA-256 3fcb92da..., results.md;
  `gh attestation verify` passed on the owner's PC the same day; next for the
  owner: a test capture with 1.0.6 after finals).
  Was: merged, not tagged (release notes
  `docs/release-notes/collector-v1.0.6.md`): elevated programs no longer search
  the user's PATH or start folder for DLLs, Windows folders come from Windows
  not `%SystemRoot%`, the whole log and every warning are scrubbed, an unknown
  PresentMon layout is not kept, server text printed without control
  characters. Pester on GitHub's Windows runner: 144 passed (5.1), 143 passed
  and 1 skipped (7). Tag it by commit hash once the owner has time:
  `git fetch origin; git tag collector-v1.0.6 98446bf; git push origin collector-v1.0.6`,
  then rebuild the zip from the tag and compare its SHA-256 (as for 1.0.5).

## Earlier state (2026-12-09)

- **Branches:** everything is on the default branch `claude/festive-cray-nw5hzp`
  (fast-forwarded whenever CI was green; the owner said "if it works, merge
  it"). Work happens on a `claude/...` branch and is fast-forwarded the same
  way after a green CI run (both `ci` and `security`, incl. the two real
  Windows jobs). Stack branches that are in CI at the same time, so each
  fast-forward stays possible.
- **State:** eleven real runs on the owner's PC (results.md), 8 real cases,
  rules 2026.12.4: rules 8 of 8 and frame-time model 8 of 8 (the one-burst and
  separate-hitches rules were written with these cases in view: agreement, not
  a test). collector-v1.0.0 to v1.0.5 published, each zip rebuilt from its tag
  to the same SHA-256; `gh attestation verify` passed on the owner's PC for
  1.0.0, 1.0.2, 1.0.3, 1.0.4 and 1.0.5. Collector 1.0.5 (fixes from an independent code
  review, and from a security review on 2026-12-09: the collector's run-time
  C# was compiled through the user's Temp folder while elevated, in every
  release up to 1.0.4) is released (tag on 51359a9).
- **Waiting on the owner** (a reminder is set for 2026-12-08 20:00 Pacific, 04:00 UTC on the 9th,
  scheduled task "Remind Huey: collector 1.0.5 tag, check and test capture";
  when it fires, check what is already done):
  1. Done 2026-12-09: the owner tagged 1.0.5 at 51359a9; the release ran and
     the zip rebuilt from the tag is byte-identical (results.md, SHA-256
     6e868a19...). Next release: tag by commit hash, as for 1.0.5.
  2. On their PC: `gh attestation verify` on 1.0.5 passed (2026-12-09). Next:
     unzip into a new folder (the zip holds a `PCDoctor-collector` folder),
     check the version line, then a test capture: leave the console in front
     after the countdown (expect "No game is drawing in front yet" and a
     countdown), do not press Enter, switch to GTA V, play 5 minutes; at the
     end the runs folder should open with the zip selected; send the zip.
  3. Most useful next: a capture of **another game**, capped and uncapped - the
     first real test of the one-burst and separate-hitches rules.
  4. Optional: the old first-run zip (USB drive, 0x9F); removing the PostgreSQL
     16 volume after a Docker start (walk them through: `docker compose logs
     db-upgrade`, then `docker volume rm <name>_pgdata`, never `_pgdata19`); a
     capture with a known fault on purpose; the GPU benchmark on their RTX 5080;
     Rust vs PowerShell overhead.
- **Done 2026-12-08/09, details in results.md:** collector 1.0.2 to 1.0.5
  (questions wait for the answer; wait for the game in front; never pick a
  launcher; a clearer wait with a countdown; the review's three fixes);
  rules 2026.12.2 to 2026.12.4 (one burst then smooth play is a note; hitches
  at separate times are stutter; spans in play time); the analyzer chooses
  the program like the collector; a fuzz test of the stutter rules (5,000
  inputs, no failure); the first k6 load test and worker scaling (2.84, 5.67,
  8.31 runs a second with 1-3 workers); a worker bug found by it (redis-py 8's
  5 s socket timeout, see below); a dashboard hitch reading (the stutter
  warning no longer lands on readings that did not cross their limits); the
  model's CPU timings; Dependabot #37-#39 applied (the setup-node SHA checked
  against the upstream tag) - the pull requests stay open until Dependabot
  closes them.
- **Found by the load test, fixed:** redis-py 8 gives every connection a 5 s
  socket timeout, the same as the worker's 5 s wait for a job, so an idle
  worker got TimeoutError, logged "Redis is not reachable", slept 3 s and never
  updated `pcdoctor_worker_last_poll_timestamp`; the "worker down" alert
  (no poll for 120 s, deploy/monitoring/alerts.yml) would have fired on a
  healthy idle worker. The worker now sets a 15 s socket timeout; checked with
  Redis 8 and PostgreSQL 19 (no error line in any worker log). It is the only
  blocking Redis call in the code.
- **Owner's rules:** stutter = a noticeable frame drop, about 100 ms or more.
  One burst as a round or mission loads is not stutter (their label for the
  capped mission run and the 180 FPS golf run); two noticeable hitches at
  separate times during play are (their label for the eleventh run, "it was
  noticeable"). They want to learn: explain as you go, plain English, show
  commands, one clear next step. They live in Pacific time and ask for
  reminders (send_later); they send run zips here. The PC is not offered to
  cloud sessions.
- **How runs are handled:** unpack each upload into its own new folder in the
  scratchpad with `python3 -I` (check names, sizes), grep for user and
  computer names, `pcdoctor-analyze <dir>`, hitch timeline from presentmon.csv
  **on the capture clock** (PresentMon's TimeInMs from its start, not from the
  game's first frame: the eleventh run's game started 36.6 s in), sensors;
  record in results.md with context; make a case with `eval/make_case.py` only
  with the owner's label (`--expect` / `--absent`); score
  `eval/run_eval.py --real-only` and `ml/frames/evaluate.py --real-only`.
- **This environment:** Python venv `.venv` (`pip install -e "workers[dev]" -e
  "api[dev]"`); `ml/frames/.venv` with CPU torch from download.pytorch.org;
  `web/node_modules` from `npm ci`. Pester for local collector tests comes from
  nuget.org's flat container (PSGallery is blocked); 8 Windows-only tests fail
  on Linux, as expected. Docker runs (`dockerd` by hand), and images pull from
  Docker Hub when its anonymous limit allows, but **image builds cannot reach
  the network** (the proxy's CA is not in the build containers), so the
  Compose stack does not build here: run the Go upload service, the worker and
  the API natively, Redis and PostgreSQL from their pinned images. k6 1.0.0
  comes from its GitHub release (checksum checked). The GitHub API reaches
  only this repository.
- **Working style the owner asked for:** use helper agents for the simpler,
  separable tasks (each in its own files, told not to commit) and for an
  independent review of anything important; do the harder or
  security-sensitive parts yourself; test and commit each piece, push, read
  CI, never let half-finished work be committed; when nothing useful is left
  that does not need the owner, say so.

## Where things stand (2026-11-30)

See "Start here" above and the dated "Done on ..." tables below (newest
last).

Every phase of [the roadmap](roadmap.md) now has code that passes its tests
in CI. Almost none of it has met real hardware, real photos, real accounts or
a real server: [testing.md](testing.md) lists exactly what only the owner can
check, and [results.md](results.md) is still the only place for measured
numbers.

### Done in the session of 2026-11-14

| Step | What was done |
|---|---|
| 0 | CI green on the starting commit; all local suites passed |
| 1 (Phase 4) | Sign-in, member and Account pages checked in a browser (sign-in wording and phone header fixed); OAuth, webhook and bot variables passed through Docker Compose and listed in `.env.example`; `PCDOCTOR_BOT_TOKEN` gives the bot its own upload limit and reads nothing; privacy page covers sign-in, members, webhook and bot |
| 2 (Phase 9) | `fuzz/` finished: 10 crash bugs found and fixed with regression tests; ~161,000 inputs measured; `docs/threat-model.md`; `SECURITY.md`; Dependabot; `security.yml` (pip-audit, npm audit, govulncheck, gitleaks, fuzzing), which found Go 1.26.0 standard-library vulnerabilities (fixed: toolchain go1.26.11) |
| Threat-model fixes | A duplicate upload no longer breaks the first link (`share_keys` table); webhook text escaped; uploads and OCR off the event loop; set-up rate-limited, longer code, one master enforced by the database; rate limits count the real caller behind two proxies (`PCDOCTOR_PROXY_HOPS`); the Go upload service no longer holds uploads unpacked in memory |
| Photo reader | A bezel or a 2 degree tilt no longer hides the text (crop to the screen); Tesseract single-threaded (~40 s to ~0.2 s per photo on a busy machine) |
| 3 (Phase 7) | SHT31 test fixed (the expected values were wrong; the datasheet agrees with the code); `sensor-node/receiver`; README; CI job |
| 4 (Phases 5, 8) | `ml/frames`: dataset split by series, CNN, training, evaluation against the real stutter rule, ONNX export, benchmark; CPU CI job |
| 5 (Phase 6) | `collector-rs` (Rust capture collector, Linux and Windows CI); live streaming end to end (API, Live page, `--live-url`); DuckDB build comparison on the run page |
| 6 (Phase 10) | `eval/photo_eval.py` runs and is tested; `ml/leds` debug-LED classifier (not wired into the API) |
| 7 | README, roadmap, results, new `testing.md`, `ml/` and `eval/` READMEs, this file |

### Done in the second session of 2026-11-14 (the plan's Steps 0-2)

| Item | What was done |
|---|---|
| Threat model #2 | The collector runs PresentMon and nvidia-smi only with a valid Intel / NVIDIA signature, and skips the PATH when elevated; the server ships only the pinned PresentMon |
| #12 | The collector builds the result link only from well-formed parts and never opens a browser from an administrator window |
| #16 | Photos: JPEG, PNG and WebP only; images over the pixel limit refused |
| #17 | Discord/Google sign-in off unless the public address is HTTPS (or local/private) |
| #18 | Redis rate-limit counters get their expiry in the same transaction (Python and Go) |
| #10, #14 | Redis password (Compose scale stack and k3s); no default secrets; weak metrics tokens refused |
| #13 | Security headers and a strict CSP from the API and nginx, checked in a browser |
| #1 | Reproducible collector zip, a release workflow that attests and publishes it, the hash on the Get page; PresentMon a separate download |
| Step 2 | Live batch limit shared through Redis; members see a run they uploaded even if someone uploaded the file first; the Rust collector falls back to Windows' counters |

### Done on 2026-11-15 (the plan's Step 2 and 3)

| Item | What was done |
|---|---|
| #11 | "Sign out everywhere" and a master password change (Account page, checked in a browser) |
| #19 | Keys and tokens replaced with placeholders in the API's and nginx's access logs (checked with a running server and nginx 1.24) |
| #10 | k3s NetworkPolicies: only the app's pods reach PostgreSQL and Redis; a CI job schema-checks every manifest |
| #3 | [lan-https.md](lan-https.md): HTTPS with a local certificate authority on a shared network (not tried end to end) |
| #15 | The API image installs from a hashed lock file (`api/lock.py`); every image pinned by digest |
| nvidia-smi | The Rust collector reads an NVIDIA card through System32's nvidia-smi when it is signed by NVIDIA. CI on real Windows found the check failing when started from PowerShell 7 (inherited `PSModulePath`); fixed and tested against catalog-signed notepad.exe |

### Done on 2026-11-15, second part (the first real run)

| Item | What was done |
|---|---|
| Real run | The owner's PC, quick mode: collector clean, no personal data, analyzer read everything (results.md, "First run on real hardware") |
| Analysis | Double full stop in stop-code summaries fixed (test over every code); a disk error followed within 30 minutes by a blue-screen record is called "possibly one incident" in both findings (hedged: the record's time is the restart); disk errors name the drive from its Windows disk number |
| Collector | Records each disk's Windows number and each RAM module's bank (channel) label - passed on the real Windows runner |
| #11 | The master can revoke a single private link or phone photo link (run page, Photos page) |
| Fix | `open_photo` no longer changes Pillow's process-wide pixel limit |

### Done on 2026-11-15, third part (the first real capture)

The owner attached a 5-minute capture. It was made with an older copy of the
collector, without PresentMon and without LibreHardwareMonitor, and with no
game running (GPU load median 3%). It showed that "GPU-limited" and
"CPU-limited" reported "passed" on an idle PC; they now report no data with
a note saying the PC was idle (rules 2026.11.2). Recorded in results.md.

### Done on 2026-11-17 (the plan's Step 0 and the first half of Step 1)

| Item | What was done |
|---|---|
| Step 0 | The default branch's last `ci` and `security` push runs passed. Since the first Dependabot batch (2026-11-15, 13 pull requests) **GitHub Actions has not started a single job**: every run fails within seconds and has no log, the scheduled security run included. The reason shows only on the run's page (owner to look; usually the account's Actions minutes or spending limit) |
| CI | Dependabot branches ran both workflows twice (push and pull_request): the push trigger skips `dependabot/**`; action updates come as one grouped pull request |
| Dependabot | All 13 pull requests read, none merged: see "Dependabot pull requests" below |
| Owner's decisions | CPU temperature: **prompted install, then remove** (below). Other changes: none named yet |
| Frames | PresentMon is in the collector zip (release and server), with Intel's licence; the separate download is gone. A copy without it (git) fetches and checks it at the first capture |
| Load check | A capture first checks that something is under load (GPU 30% or CPU 50%, three readings), waits up to 3 minutes for a game, and records `capture.load_at_start` |
| CPU temperature | Researched and prepared, not built: `collector/tests/Probe-CpuTemperature.ps1` for the owner's PC |

**None of this has run on Windows.** With Actions down, the PowerShell was
checked with Pester and PSScriptAnalyzer on PowerShell 7 for Linux (the
Windows-only tests cannot pass there); the Python and web suites ran locally.

#### CPU temperature: what the research found (2026-11-17)

- LibreHardwareMonitor no longer loads a temporary driver. From 0.9.5 on
  (latest stable 0.9.6, February 2026) it needs **PawnIO**, a separate kernel
  driver that is installed on the PC and stays. The driver it used before,
  WinRing0, is the one Microsoft Defender flags as vulnerable, so an old
  LibreHardwareMonitor is not an option.
- Read from PawnIO's official installer itself (2.2.0.0, SHA-256
  `1F519A22...FBA3032`, from github.com/namazso/PawnIO.Setup): it is signed
  by its author (namazso.eu, GLOBALTRUST code-signing certificate); it has
  `-install`, `-uninstall` and `-silent`; it says "This installer can be
  redistributed unmodified"; it needs Windows 10 1809 or later; it refuses to
  install over an existing installation. The driver is GPL-2.0.
- **Not known yet:** who signed the driver file it installs (it is packed
  inside the installer), whether Memory Integrity and the vulnerable-driver
  blocklist accept it, whether Defender or anti-cheat react, whether the
  uninstall is complete, and whether LibreHardwareMonitorLib loads in Windows
  PowerShell 5.1. pawnio.eu was not reachable from the session. The probe
  answers these on the owner's PC.
- **The owner's decision (2026-11-17):** bundle the PawnIO installer and
  LibreHardwareMonitorLib; during a capture, after a clear yes/no question,
  install PawnIO, read temperatures, and uninstall it when the capture ends;
  amend the read-only rule for exactly that. If PawnIO is already on the PC,
  use it and leave it there. If the probe shows a bad signature, a block, or
  an unclean uninstall, go back to the owner before building.

#### Dependabot pull requests (read 2026-11-17, none has a CI result)

Every image bump keeps its digest pin and the action SHAs match their tags.
- Wait for the grouped actions pull request instead of merging #4, #7, #9,
  #11, #12 one by one (it appears once this branch is on the default branch).
- Merge when CI is green: #6 nginx 1.29, #2 Go 1.27 (build stage), #3 Node
  26 (build stage), #5 Redis 8 (its volume cannot go back to 7).
- Test the scale stack locally first: #8 Prometheus 3, #10 Grafana 13 (CI
  does not check alerts or the dashboard; `deploy/k8s` stays on the old
  versions and would need the same change).
- Hold: #1 Python 3.15 (CI tests 3.11 and 3.13 only; PyYAML 6.0.3 has no
  3.15 wheel; `api/lock.py` and the CI matrix would have to move too).
- Close: #13 (TypeScript 7 is outside what the locked typescript-eslint
  accepts, `<6.1.0`); take the user-event patch separately.

### Done on 2026-11-24 (the rest of Step 1's frames half)

| Item | What was done |
|---|---|
| Actions | Running again (the block of 2026-11-15 to about 2026-11-22 lifted by itself or by the owner). Every `ci` and `security` job passed on the working branch, both Windows jobs included |
| Windows | The real Windows runner fetched PresentMon (SHA-256 and Intel signature checked), and the load check flagged the idle runner at the start ("GPU 14%, CPU 5%") and recorded it, without waiting (non-interactive) |
| Bundling | Finished and checked: the zip builds the same twice (SHA-256 `276d2861...` for this commit's collector), the API image fetches PresentMon, `Start-PCDoctor.ps1` fetches it without Docker. The Get page no longer claims a zip without PresentMon matches the release |
| Rust collector | `--start-presentmon` runs only a file with a valid Intel signature (`src/signature.rs`, shared with nvidia-smi); docs name the real file `PresentMon-2.6.0-x64.exe`. Tried on 2026-12-01 in the Windows CI job: the real PresentMon 2.6.0 is accepted and started, a copy with one byte changed is refused and not run |
| Docs | collector README, README, privacy (the one github.com download), testing, roadmap, SECURITY; threat-model tables now agree with the fixed items (item #14 corrected: `POSTGRES_PASSWORD` still defaults to `pcdoctor`) |
| Dependabot | #13 was replaced by #17 (dev-tools, 7 updates), which fails: TypeScript 7 vs typescript-eslint 8 (`npm ci` ERESOLVE). Major TypeScript updates are now ignored; Dependabot should regroup #17 without it once this branch is on the default branch. New: #14-#16 (patch/minor web libraries) |

#### The PawnIO probe on GitHub's Windows runner (2026-11-24)

`windows-facts` job `pawnio-probe`, Windows Server 2025 (build 26100), AMD
EPYC VM, Secure Boot off, vulnerable-driver blocklist on:
- PawnIO 2.2.0.0 installed silently in about 1 s (exit code 0). Its driver
  `PawnIO.sys` (driver store `pawnio.inf`, published as `oemNN.inf`) is signed
  by **Microsoft Windows Hardware Compatibility Publisher**; the installer,
  `PawnIOLib.dll`, `PawnIOUtil.exe` and `uninstall.exe` by namazso.eu
  (GLOBALTRUST). The service ran. Defender: no detection.
- LibreHardwareMonitorLib 0.9.6 loaded in Windows PowerShell 5.1 and opened
  the CPU: sensor "Core (Tctl/Tdie)" read 0 C (a VM; a real Ryzen should give
  a value - only the owner's PC can show it).
- `uninstall -silent` (exit 0) removed the registration and the Program
  Files folder but **left the driver package and a stopped `PawnIO`
  service**. The probe (version 2) now removes those with pnputil and sc;
  its second run shows whether that leaves the PC clean.
- Not known: Memory Integrity (HVCI) on (the runner reported no value), a
  real CPU's temperature, anti-cheat games.

#### GPU temperature on AMD and Intel without a driver (research, 2026-11-24)

Not built. Best route found: `D3DKMTQueryAdapterInfo` with
`KMTQAITYPE_ADAPTERPERFDATA` (62) from gdi32.dll - Windows' own, WDDM 2.4+,
the same source windows_exporter says Task Manager uses. 64-byte
`D3DKMT_ADAPTER_PERFDATA`, `Temperature` (deci-Celsius) at offset 56 on x64
(from the Windows SDK 10.0.22621 `d3dkmthk.h`); adapter LUIDs from
`HKLM\SOFTWARE\Microsoft\DirectX\*`. Drivers that do not fill it give 0
(treat 0 or over 150 C as no reading). One third-party report of it working
on an RX 7900 XTX; nothing found for Intel. Fallbacks if it gives 0 on real
cards: AMD ADL (`atiadlxx.dll`, `ADL2_OverdriveN_Temperature_Get`), Intel
IGCL (`ControlLib.dll`, `ctlPowerTelemetryGet`) - both driver-installed,
both heavier. Needs a real AMD or Intel GPU to test; the owner's is NVIDIA.

### Done on 2026-11-24, second part (with the owner away from their PC)

| Item | What was done |
|---|---|
| Merge | The owner said "if it works then merge it": the default branch was fast-forwarded to the tested commit (94de33b), and again at the end of this part |
| First run, answered | 360 Hz monitor (Windows ran it at 59 Hz), USB-C drive attached, blue screen at shutdown (Step 2 below) |
| Displays | The collector records each screen's current, offered and EDID refresh rates (`specs.displays`); rule `display.refresh_below_max` (rules 2026.11.3, 30 rules) |
| USB drive | A disk error on a USB (or SD) drive says so, with checks for that; a USB disk error in the incident window of a 0x9F says a USB storage device failing to change power state is a common cause |
| CPU temperature | **Built as the owner decided.** The zip carries PawnIO's installer and LibreHardwareMonitorLib 0.9.6 with 13 libraries, all pinned (`collector/temperature-tools.json`) with licences in `collector/licences/`. A capture as administrator asks (default no), installs PawnIO, reads sensors in a separate Windows PowerShell 5.1 process, and removes the driver (also on Ctrl+C; a ProgramData marker lets the next run remove one left by a closed window) |
| Windows CI | The Windows job now installs PawnIO from the collector, reads through it and checks that nothing is left: passed. Three Windows PowerShell 5.1 problems were found and fixed on the way (a JSON array passed on as one object; `@()` around a generic list; one sensor group failing on a VM) |
| Rust collector | `--start-presentmon` checks Intel's signature |

### Done on 2026-11-24, third part

| Item | What was done |
|---|---|
| Dependabot | The owner said to merge the low-risk ones. Merged: #18 (all GitHub Actions, grouped), #2 (Go 1.27 build image), #19 (dev tools, without TypeScript 7), #20 (react-query), #15 (recharts) - each with all 20 checks green. #14 (react-router) waits for Dependabot's rebase; #6 (nginx 1.29) was brought up to date for a fresh CI run. Held: #1 (Python 3.15), #3 (Node 26), #5 (Redis 8, one-way volume), #8 (Prometheus 3), #10 (Grafana 13) - see "Dependabot pull requests" |
| GPU temperature, AMD and Intel | Windows' own adapter counters (D3DKMT `KMTQAITYPE_ADAPTERPERFDATA`) fill `gpu_temp_c` and `gpu_fan_rpm` when there is no nvidia-smi. On NVIDIA the collector logs both, for a cross-check on the owner's next capture ("GPU temperature cross-check" in collector.log). Unproven on real AMD and Intel drivers |
| Supply chain | The API image's build backend is now hashed; nginx's error log no longer prints key-bearing request lines when the API is down; `deploy/k8s` images pinned by Compose's digests (Dependabot does not watch them: bump by hand with Compose) |

### Done on 2026-11-24, fourth part

| Item | What was done |
|---|---|
| Dependabot | Also merged #6 (nginx 1.29) and #14 (react-router) after fresh green CI. The held five (#1 Python 3.15, #3 Node 26, #5 Redis 8, #8 Prometheus 3, #10 Grafana 13) were refreshed: all pass full CI. They stay for the owner to decide (not low-risk): #1 - the API tests never run on 3.15, only the image build and smoke test; #3, #5 - green, one-way volume for #5; #8 - the new rules/dashboard checks pass on it |
| CI | The docker job now checks that Prometheus loaded every alert rule (waiting for the first evaluation) and that Grafana provisioned the PC Doctor dashboard |
| Overhead | Every capture records `capture.overhead` (CPU and memory of the collector, PresentMon and the temperature reader) - Phase 6's number comes from the owner's next capture |
| Cases | `eval/make_case.py` turns a run zip into a labeled case in one command (eval/README.md has the command for the 25 October run) |
| Release | The release workflow ran as a manual dry run (no release published): fetch, build, SHA-256 and attestation all worked; a local rebuild of the same commit gave the same SHA-256 (`4e093d64...`), and the stored attestation names this repository, the workflow and the commit. A `collector-v` tag now fails unless it matches `$script:CollectorVersion`, which is still 0.1.0: bump it as part of the release |

### Done on 2026-11-29 (the owner's first game capture)

The owner attached a 5-minute GTA V capture made from a git copy; results in
results.md ("Third real run"). Memory Integrity is on (owner's answer).

| Item | What was done |
|---|---|
| Monitor | Confirmed: XG27ACDNG at 59 Hz, Windows offers 360 Hz at 2560x1440 - a setting. The game was capped at ~60 fps by it |
| Temperature driver | Never offered: a git copy lacks the files. Fixed: after a yes the collector fetches them (`Get-TemperatureTools.ps1`); CI's Windows job now tests that path |
| nvidia-smi | Not used and nothing logged. Fixed (unverified on NVIDIA): WHQL-signed nvidia-smi with NVIDIA as company accepted, driver store searched, refusals logged; the Rust collector the same |
| Load check | Called a 60 fps-capped game idle and waited 3 min. Fixed: a program drawing with the GPU counts |
| RAM | Real bank labels seen (A / B); rule `memory.single_channel` uses them (rules 2026.11.4) |
| Stutter | The 1% low (11 fps) came from four ~2 s gaps; long gaps are now reported separately. Owner's answer (2026-11-30): alt-tabs. (On the capture clock the gaps are at 2:30, 4:20, 4:35, 4:44 - the times first given to the owner were measured from the first frame, which came 45 s in) |

### Done on 2026-11-30

| Item | What was done |
|---|---|
| First real case | The owner's GTA V capture is `eval/cases/2026-11-29-gta5-60hz-alttab` (owner's yes; privacy check passed): monitor finding expected, stutter must not fire. 1/1 |
| Alt-tab vs freeze | The collector records a per-second "game window in front" yes/no (`game_foreground`); the analyzer counts a gap with another window in front as an alt-tab (rules 2026.11.6). Frames are placed on the capture clock (GTA V's first frame came 45 s in; earlier times were measured from the first frame) |
| Compositor | New INFO rule for games presented through the desktop compositor; passes on the owner's run (Independent Flip) |
| Run page | Shows screens, load at start, sensor source, temperature driver, overhead |
| Rust collector | Records its overhead; WHQL nvidia-smi, newest working driver-store copy; checks and starts the same absolute PresentMon path |
| Model | Capped pacing and alt-tab gaps in the synthetic data; on the real case 3 of 28 windows flagged (was 10); results.md |
| Fuzz | New fields covered, no crash |
| Code review | Fixed: elevated code now runs only from checked copies in an admin-only folder; marker in HKLM, written before installing; reader race; other programs' names no longer stored; ask before downloading reader files; scrubber; API string caps; launcher quoting. Windows CI checks no marker and no work folder are left |
| Release | Draft notes in docs/release-notes/collector-v1.0.0.md (not released) |

### Done on 2026-12-01 (Step UI - the dashboard redesign)

| Item | What was done |
|---|---|
| Tokens | `web/src/styles.css` rewritten on the guideline's tokens: 7 text sizes, 2 weights, 4px spacing, square status labels, borders not shadows. Status colours replaced; every colour pair used recomputed with the WCAG formula (text 4.5:1 or more, icons and control borders 3:1 or more, light and dark). No inline styles left |
| Run page | A report: verdict sentence with the PC beside it, findings as rows, a "Key readings" table (each number with the analyzer's own limit and result - limits come from `/api/meta`), charts in a grid with labelled limit lines, sensor table, capture facts, checks, then the master's tools |
| Other pages | Runs list, work log, photos, look up, won't start, get the collector, account, sign-in, live, guest and member pages restyled and their wording checked (helper agents did the simpler pages; reviewed). Master nav grouped under a Tools menu |
| Print | Shared page prints on A4 in black and white (evidence opened, charts scaled to the paper) - checked with a PDF from Chromium, not on a real printer |
| Checked | tsc, eslint, vitest (20), build, API pytest; screenshots at 1280 and 390 px wide, light and dark, of every page; Tools menu by keyboard |

Second pass, same day: the owner found the first look generic and picked
"dark instrument panel" from four directions. Dark by default, panels,
mono numbers, status lights, and a cluster of big readings with a meter
and the limit's tick on the run page (design/ui-guidelines.md records the
decision). The first pass was fast-forwarded to the default branch after
green CI (the two jobs that first failed were GitHub release downloads
answering "HTTP 618 jwt:expired"; a re-run passed).

Not done from the guideline: sticky table headers (tables are short; the
table wrapper scrolls sideways, which breaks a page-level sticky header).

### Done on 2026-12-01, later (owner: "keep going", "use a lot of agents")

| Item | What was done |
|---|---|
| Readings | Bigger (44 px numbers) at the owner's request |
| Dependencies | All 15 Dependabot pull requests merged at the owner's word, each batch after green CI; deploy/k8s images moved with them; Dependabot now skips PostgreSQL majors |
| PostgreSQL 19 | New volume `pgdata19`; a one-time copy from the PostgreSQL 16 volume (Compose `db-upgrade`, k8s second container), dump and row-count check in one transaction; CI copies a small 16 database on every push; API tests run on 19 |
| Downloads | collector_build.py and the PowerShell fetchers try a GitHub download up to 4 times (GitHub's "HTTP 618 jwt:expired" failed CI three times); Pester on real Windows: 104 passed on 5.1 and 7 |
| Review | An independent review of the day's changes found: the copy was committed before its check (fixed), readings sharing one rule showed each other's verdict (fixed), the CPU limit text left out the "25% of the run at 85 °C" part (fixed), a blank page after an update (error boundary), wrong or missing chart limit lines (fixed), meters not printing (fixed) |
| Accessibility | axe-core clean on every page at 1280 and 390 px; scrollable tables reachable by keyboard; 44 px targets on phones; chart numbers readable |
| Docs | README, deploy, testing, threat model, privacy (the old database volume is a full copy until removed) |
| Speed | Chart, live and photo pages load on first use: first load 840 kB to 362 kB |

### Done on 2026-12-01, the owner's 360 Hz capture

| Item | What was done |
|---|---|
| Capture | GTA V, 5 minutes, monitor now at 360 Hz, **not as administrator** (so no temperature driver and no CPU temperature). results.md, "Fourth real run" |
| Confirmed on real hardware | The 360 Hz setting (refresh check passes); nvidia-smi accepted, and it agrees with Windows' adapter counters (43.0 C both) |
| Stutter | Real by the numbers (1% low 28 FPS against 176 average). Nearly every long frame was the game's CPU work stalling while the GPU waited; the stutter finding now says so (rules 2026.11.7). Not tied to the collector's sensor reads |
| Monitor maximum | WMI's mode list said 75 Hz for this 360 Hz screen: the collector drops a listed maximum below what Windows offers, the rule and the run page ignore it in old runs |
| Case | `eval/cases/2026-12-01-gta5-360hz-cpu-stutter` (owner's yes): stutter expected, refresh warning must not fire. Real cases 2/2 |

**Done the same day:** the capture as administrator - the temperature driver
worked with Memory Integrity on (results.md, "Fifth real run"); with GTA held
to 60 fps the hitches were gone. The PawnIO it removed at the start was left
by a capture whose terminal the owner closed mid-capture to update drivers
(owner's answer) - the designed clean-up, now seen working on a real PC. The
fifth run is the case `eval/cases/2026-12-01-gta5-60fps-admin-temps` (owner's
yes; nothing may fire). Real cases: 3/3.

**Asked of the owner (2026-12-01), now done:** another capture as administrator
(PCDoctor.cmd, yes at the Windows prompt, y to the temperature driver) - the
real temperature-driver test with Memory Integrity on - and a try at smoothing
GTA's stutter with its settings (a separate run, so the two can be compared).
If that run is again not elevated after a yes at the prompt, PCDoctor.cmd's
elevation line is broken (it never runs in CI). Open question: was the 2.2 s
gap at 0:41 a loading screen?

### Done on 2026-12-01, afternoon (owner away; reminder set for 7 pm Pacific)

| Item | What was done |
|---|---|
| Compare runs | `/compare?a=&b=` (master): two runs' verdicts, 14 readings with the change in words (better / worse), each run's findings; warns on different PCs, programs or rules. "Compare with..." on every run page. For the owner's GTA settings tests |
| CPU speed against rated | Filled from Windows' counter in temperature-driver captures (was empty in all of them - found in the fifth run); CI's driver capture now fails if it is empty again (it read 117 and 125 on the runner) |
| GPU hot spot | Empty on the owner's RTX 5080 in every source: LibreHardwareMonitor lists GPU Core and GPU Memory Junction but no hot spot. Not a bug |

**Tonight (owner, after the 7 pm reminder):** NVIDIA Control Panel Max Frame
Rate 165 for GTA V (G-SYNC and NVCP V-Sync on, GTA's VSync off, GTA's refresh
rate 360 Hz), restart first, `git pull`, capture as administrator on roughly
the same route. Compare it with the uncapped run on `/compare` (28 FPS 1% low,
37 hitches, 504 ms worst). If it still hitches: lower GTA's CPU-heavy settings
one per run (population density/variety, distance scaling, extended distance
scaling, extended shadows distance, long shadows, high detail streaming while
flying).

### Known gaps (tidied 2026-12-01)
- **Proven on the owner's PC (2026-12-01):** the temperature driver with
  Memory Integrity on (installed, read the CPU at 46.5-54 C, removed; a
  leftover from an earlier capture was removed too), nvidia-smi, the 360 Hz
  setting. Still untried there: anti-cheat games with the driver, and
  where the stutter starts between a 60 fps cap and uncapped (~176 fps).
  The owner's PC is not offered to cloud sessions; runs come as zips.
- Runs 6 to 9 used the release zips (1.0.0, then 1.0.1).
- PCDoctor.cmd's elevation line never runs in CI (the runner is already
  administrator): check once on a normal PC.
- The first real run's findings (disk retry on "Disk 3", 0x9F blue screen,
  25 October) fit the owner's answers (USB-C drive, crash at shutdown) but
  the owner has not re-attached that zip to make it a labelled case.
- The LED model needs real photos; the frame-time model needs real cases
  from more games and PCs than the 5 so far (all GTA V on one PC).
- PostgreSQL 19 (Dependabot #21, done 2026-12-01 at the owner's word): new
  volume `pgdata19`; `db-upgrade` (Compose) and the `upgrade-from-16`
  container (k8s) copy a PostgreSQL 16 database across once, in one
  transaction, and check row counts. Tested with Docker on a database the
  current API filled (9 runs, 7 work-log entries): copy, re-start, fresh
  install, wrong password, a failing dump, a wrong count and a failure in
  the middle of the restore. Not yet run on the owner's own Docker data or
  a real k8s cluster: on the owner's first Docker start after updating,
  check the "postgres upgrade" lines, then remove the old pgdata volume. The other
  held five were merged the same day (Redis 8's volume cannot go back to 7).

## Plan for the next session (execute in this order)

### Step UI - the dashboard, redesigned (done 2026-12-01, see above; owner to look at it)

1. Read `docs/design/ui-guidelines.md` and every page and component in
   `web/src/` (and the CSS). Agree with yourself on a small set of design
   tokens (type scale, spacing, colours incl. status colours with checked
   contrast, one accent, font stack with tabular numerals) before changing
   pages.
2. Redesign in the guideline's priority order: the run page (findings,
   evidence, the "About this capture" card, charts), the runs list, the Get
   the collector page, sign-in/account, work log, photos, live view. Dense,
   scannable, real units, plain specific words in a technician's voice; no
   gradients, glass, emoji, sparkle icons, card-everything, marketing copy.
3. Keep every existing test passing; update snapshot-like text assertions
   where wording deliberately changes; add tests for new components. Run
   `npx tsc -b`, `npm run -s lint`, `npx vitest run`, `npm run -s build` in
   `web/`.
4. Look at it for real: start the app (Start-PCDoctor's Python mode or
   `docker compose up`, or the API with the built web served - see README),
   load the synthetic demo runs and the real case
   `eval/cases/2026-11-29-gta5-60hz-alttab`, and take screenshots with the
   pre-installed Playwright (desktop and phone widths, light and dark if the
   app has both). Check them against the guideline's "Avoid" list and fix
   what fails. Attach the before/after screenshots for the owner.
5. Accessibility: keyboard focus visible, contrast >= 4.5:1 for text, no
   colour-only status, reduced motion respected.


Rules for whoever executes this: the project rules at the bottom apply.
Commit and push after each step; after each push read the CI result (both
`ci` and `security` workflows) and fix failures before going on. Pushing
again cancels a running CI run. Never write a number into `docs/results.md`
or a README unless it was measured, and say where. A local Windows-target
check of `collector-rs` without TLS rewrites `Cargo.lock`: restore it before
committing. Never squash or rebase merged history: `.gitleaksignore` allows
three findings by commit SHA.

### Step 0 - Confirm the starting point

1. `git pull`; check the latest `ci` and `security` runs. If runs fail
   within seconds with no log, Actions is blocked again (as from 2026-11-15
   to about 2026-11-22): tell the owner, test locally meanwhile, and say in
   each commit what was and was not run.
2. Dependabot: list new pull requests with their CI result and ask the
   owner (on 2026-11-24 and 2026-12-01 they said to merge the green
   low-risk ones). Anything touching stored data (PostgreSQL, Redis
   volumes) or a major version needs their decision.

### Step 1 - Convenience: what is left

**The owner's requirement (2026-11-15):** the person checking a PC must not
have to download, install or start any other program to get frame times and
temperatures. One download, double-click, and the capture has everything.

Frames are done (2026-11-17): PresentMon is in the zip, the game is picked
after the capture (the busiest presenting program), and the capture waits
for load at the start. Left:

1. **Built (2026-11-24); the first game capture (2026-11-29) never offered
   the driver (git copy without the files - fixed).** What is left needs the
   owner's PC: `git pull`, set the monitor to 360 Hz first, then a capture
   with a game running, answering y to the driver question. Check
   `sensors.csv` `cpu_temp_c` is real (a Ryzen 7 9800X3D at load: tens of
   degrees, not 0), `capture.temperature_driver.removed` is true, and
   Settings > Apps shows no PawnIO afterwards. If Memory Integrity is on
   (Windows Security > Device security > Core isolation), say so. The probe
   script (`collector/tests/Probe-CpuTemperature.ps1`) is no longer needed
   unless the capture fails. The owner runs
   `collector\tests\Probe-CpuTemperature.ps1` in an administrator PowerShell
   and attaches `collector\runs\cpu-temperature-probe.json`. Read in it:
   the installed driver's signer and status, `protections`, `reading.error`
   and the temperature sensor names, `leftovers.clean`, `defender`.
2. **If the probe is clean, build it** as the owner decided (see "CPU
   temperature: what the research found"):
   - Bundle `PawnIO_setup.exe` (unmodified, pinned SHA-256, its GPL-2.0
     licence text and where the source is) and LibreHardwareMonitorLib 0.9.6
     with the libraries the probe lists (MPL-2.0 and MIT: ship the licences),
     fetched and hash-checked by `collector_build.py` like PresentMon.
   - In a capture, as administrator, when LibreHardwareMonitor's web server
     is not answering: ask ("PC Doctor can install a hardware-monitoring
     driver (PawnIO) to read the CPU temperature and remove it when the
     capture ends. Install it? [y/N]"), default no, never in
     `-NonInteractive` without an explicit switch. Check the installer's
     signature before running it. Uninstall in a `finally`, and also when
     the window is closed mid-capture if that can be done; say plainly at
     the end whether the driver is gone. PawnIO already installed: use it,
     never remove it.
   - Read sensors in the collector's own process only if the probe shows
     the libraries load in Windows PowerShell 5.1; `sensors.source` gets a
     new value (document it in run-format.md, teach the analyzer).
   - Record in the manifest that a driver was installed and removed.
   - The Rust collector is not part of this.
3. **If the probe is not clean** (driver not signed by Microsoft or blocked,
   Defender detection, leftovers, libraries do not load): stop and take the
   finding to the owner; the fallback they did not choose is "use PawnIO
   only if it is already installed".
4. AMD and Intel GPUs: researched (see "GPU temperature on AMD and Intel
   without a driver"); build the D3DKMT reader as a Windows-sample fallback
   when an AMD or Intel GPU is available to test on.
5. When it is built, update together: README, collector/README.md,
   docs/privacy.md, docs/rules.md and the rule at the bottom of this file,
   threat-model items #1 and #2, docs/testing.md, the Get page text, the
   release workflow and the Windows CI job.

### Step 2 - The owner's hardware (needs the owner)

1. **Answered by the owner (2026-11-24):** the monitor is **360 Hz** (so
   Windows running it at 59 Hz is a real fault - wrong setting or a cable or
   port that cannot carry 360 Hz; the collector now records the offered
   modes and rule `display.refresh_below_max` flags it); a **USB-C drive was
   attached** on 25 October (so "Disk 3" was most likely that drive, not an
   internal SSD); the blue screen happened **at shutdown** (0x9F
   DRIVER_POWER_STATE_FAILURE at shutdown fits a USB storage device or its
   driver failing to power down - consistent with "possibly one incident").
   Still to do: the owner re-attaches the first run's zip (in
   `collector\runs`) and says yes, then it becomes the first real case in
   `eval/cases/` with that label; check the next quick run names Disk 3 as
   the USB drive (`physical_disks[].number`, bus type). The disk and 0x9F
   findings already name a USB drive as the likely cause when the events
   point at one (`rules/events.py`, `_USB_POWER_NOTE`).
2. Next capture: with the current default branch and a game running.
   Frame times need nothing else now; after a quick run, check the new
   `displays` entry shows 59 Hz current and 360 Hz offered (or not - which
   tells setting from cable); until Step 1 is finished, CPU
   temperature still needs LibreHardwareMonitor started by hand.
3. **Done:** the owner's captures report `memory.modules[].bank` as
   "P0 CHANNEL A" / "P0 CHANNEL B", and `memory.single_channel` already flags
   sticks that all report one channel; on the owner's PC it stays quiet.
   `physical_disks[].number` is recorded (disks 0-2, all NVMe, on the owner's PC).
4. Analyze with `pcdoctor-analyze`, compare with the real PC, fix what real
   hardware shows, record measurements in results.md.

### Step 2b - The next two captures (done 2026-12-07, results.md "Seventh and eighth real runs")

The 165 FPS run of 2026-12-02 kept Chrome's frames, not GTA V's: Chrome was
open under the game and on the second monitor, redrawing at that screen's
refresh rate (fixed in b1216d1; the 1.0.0 release zip does not have it).
Same route, same settings apart from the cap. In the end both ran from the
1.0.1 zip without `-Process`, and it kept GTA5.exe:

    .\PCDoctor.cmd -Mode Capture

1. GTA V capped at 165 FPS in the NVIDIA Control Panel.
2. Uncapped (Max Frame Rate Off), the full test.

Compare each with the uncapped run of 2026-12-01 (1% low 28 FPS against 176
average, 37 hitches of 100 ms or more, worst frame 504 ms; RAM was 85-89% in
use, the restart brought it to 64-66%) on /compare, record them in
results.md, and offer each as a case. If the uncapped run still hitches,
lower GTA's CPU-heavy settings one per run (population density and variety,
distance scaling, extended distance scaling, extended shadows distance, long
shadows, high detail streaming while flying). collector-v1.0.1 (published
2026-12-08) makes `-Process` unnecessary.

Done the same evening: golf capped at 165 FPS had no hitch of 100 ms or
more (golf uncapped: 64). The cap is the fix on this PC; GTA's CPU-heavy
settings need not be lowered. The stutter advice now suggests a frame cap
(rules 2026.12.1). The golf runs are cases (2026-12-07-gta5-golf-uncapped-stutter,
2026-12-07-gta5-golf-165cap-smooth; labels from the owner's words); rules and
model 5 of 5. The capped mission run (one noticeable hitch at the start)
waits for the owner's label.

### Step 3 - With the owner's yes (done 2026-12-01)

1. **Done:** collector-v1.0.0 is published
   (github.com/HU3YN/PC-Doctor/releases/tag/collector-v1.0.0, tag on
   e3bedb4; the release job passed and appended
   `docs/release-notes/collector-v1.0.0.md`). This session's proxy refuses
   tag pushes, so the owner pushed the tag. Left: the owner checks the
   download with `gh attestation verify PCDoctor-collector.zip --repo
   HU3YN/PC-Doctor` (this network cannot reach Sigstore's trust root; done
   2026-12-08 on 1.0.0 and 1.0.2, results.md), and one capture from the release zip itself, which moves "A capture from this
   release zip itself" in the release notes to proven.
2. **Done:** private vulnerability reporting is on (the owner turned it on;
   the API reads `enabled: true`).

### Step 4 - Small follow-ups

1. **Done 2026-12-01** (results.md, "Frame-time model on three real
   captures" and "... after the capped-blip fix"): smooth capped play in the
   generator now has 1.3-1.95x blips, up to 90 per 1,000 frames, and
   long-short runs. The model is now right on the 60 fps capture (0 of 35
   windows) and still catches all 20 hitch windows. Next: score
   the next smooth capped capture (the 165 FPS run, if smooth) as the held-out
   check. Training needs the `pc-doctor` cloud environment (it allows
   download.pytorch.org); the Default one does not.
2. **Done 2026-12-01:** the owner's definition - only a hitch of around
   100 ms is a noticeable frame drop - is the label's `NOTICEABLE_MS` floor.
   Model and rule now agree on all three real cases (results.md).
   **Decided 2026-12-02 (the owner left it to us): the rule keeps no 100 ms
   floor.** It also fires on poor 1% lows and reports 100 ms hitches
   separately in its text; a floor would miss steady 40-70 ms spikes (for
   example from full VRAM), which studies put in the noticeable range. It is
   right on all three real cases, and no real case shows it wrong. Revisit
   only with a real capture where it is.
3. **Decided 2026-12-08 (the owner: "go with both"):** one burst, then smooth
   play, is not a stuttering run, for the rules (rules 2026.12.2,
   performance.one_burst) and for the model's whole-run call
   (evaluate.whole_run_stutter): all hitches / flagged windows within 60 s,
   at least 2 minutes after it judged smooth. Both now get 7 of 7 real cases
   (rules were 6 of 7, the model 5 of 7). The limits were chosen with these
   cases in view, so this is agreement with the owner's labels, not a test.
   Then the eleventh run (two hitches two minutes apart, labelled stutter):
   rules 2026.12.3 call hitches at separate times stutter however few; 8 of 8
   for both (the model already had it).

## Rules for the project

- **Read-only, with one exception.** The collector never changes settings or runs fixes; a capture can install the temperature driver after a yes, and removes it afterwards.
- **No personal data.** No file names, user names, serial numbers or browser data; no customer names anywhere.
- **Never commit secrets.** Keys and tokens go in git-ignored `.env` files.
- **Do not expose the app to the internet without HTTPS.**
- **Only measured results go in `docs/results.md`**, with their context.
- **Safe fault testing only**; **fuzz only this project's code on your own machines**; **low-voltage parts only** for the sensor node; **moderator approval** before the bot joins a server.
