# PC Doctor

Finds what is wrong with a Windows PC and explains it the way a technician
would: what was seen, what it means, and what to check next. It also keeps a
work log of the repairs you do, and shows you the earlier jobs that match the
problem in front of you.

## Download

**[Download PC Doctor for Windows](https://github.com/HU3YN/PC-Doctor/releases/latest)**:
on that page, under Assets, click `PCDoctor-Setup-<version>.exe`.

1. **Download** the Setup and run it. Windows may show a blue box, "Windows
   protected your PC": click **More info**, then **Run anyway** (the Setup
   is not code-signed; the release page has its SHA-256 to check it).
2. **Run** it: click Install, then Finish with **Diagnose this PC now**
   ticked. Windows asks "Do you want to allow this app to make changes to
   your device?" for Windows PowerShell: click **Yes** (once).
3. **Watch or walk away**, about 15 minutes. One PC Doctor window reads the
   specs and Windows' crash history, tests the drive speed, stresses the
   CPU (live temperature, watts, clock and calculation errors on screen)
   and tests the memory. When it is done, the same window shows the
   results: what to replace or fix, the specs, temperatures, test results
   and every crash or error found. **Save report** keeps a copy.

No browser, account or server is involved, and nothing is uploaded. To run
it again: open PC Doctor from the Start menu and press **Start**. Results
are kept in `%LOCALAPPDATA%\PC Doctor\diagnoses`. The GPU is checked
(name, driver, crash history, temperature) but not load-tested.

> Working name. "PC-Doctor" is also the name of an existing commercial
> diagnostics product, so pick another before publishing this widely.

**Status:** all ten phases of the [roadmap](docs/roadmap.md) have working,
tested code. The collector and the diagnosis have run twelve times on the
owner's gaming PC (GTA V, 2026-11-15 to 2026-12-13), collector releases
1.0.0 to 1.0.8 are published, and the frame-time model's speed was measured on
the owner's CPU and RTX 5080. The cloud parts, the bot, the phone flow and
the sensor node have only run in CI - [what is verified](docs/results.md) and
[what only you can test](docs/testing.md#what-only-the-owner-can-prove).

## How it works

```
 the PC being checked                    your computer (or a server)
+----------------------+   .zip    +---------------------------------------+
|  collector           | --------> |  dashboard (React + TypeScript)       |
|  read-only PowerShell|  USB or   |     |                                 |
|  (or the Rust        |  upload   |  API (FastAPI) -> rules engine        |
|  capture collector)  |           |     |              (58 fault types)   |
|  specs, events,      |  live     |  PostgreSQL: runs, findings, work log |
|  disks, frame times, | --------> |  optional: Go upload service, Redis   |
|  sensors             |  NDJSON   |  queue + worker, Prometheus, Grafana  |
+----------------------+           +---------------------------------------+
   phone photos by QR code ------>   photo inbox (OCR)
   Discord /diagnose --------------> bot -> API as a guest
```

1. **Collect.** Copy the [`collector`](collector/) folder to the PC (a USB
   stick works) and double-click `PCDoctor.cmd`. A quick health check takes
   well under a minute (4 seconds on the owner's PC, 2026-11-15); a performance capture runs for 5 minutes while a game or
   stress test is going (if nothing is running it says so and waits for you
   to start one). The collector download includes Intel's PresentMon for
   frame times. It writes one zip file. It changes nothing on the PC, with one exception
   that only happens if you say yes: for CPU temperature it can install a
   hardware-monitoring driver for the capture and removes it afterwards.
2. **Diagnose.** Drop the zip on the dashboard. You get a verdict, each
   problem in plain English with the numbers behind it and the next checks in
   order, frame-time and temperature charts, and a list of what was checked
   and what could not be.
3. **Log the job.** One click turns a run into a work-log entry. Add what you
   checked, the cause and the fix. Next time a run or a symptom matches -
   same stop code, same kind of fault, same parts, similar wording - the
   earlier job shows up with its fix, under "You have seen this before".

There is also a **Look up a stop code** page (under **Tools** for the
master): type a stop code (`0x124`) or describe a problem ("restarts under
load") to get what it means, where to look first, and your own earlier cases.

## Who sees what

There are three kinds of visitor.

- **The master** (you, signed in) sees everything: every run, the work log,
  the photo inbox, live sessions. One account, created the first time the
  app starts.
- **A member** (optional: someone who signed in with Discord or Google) sees
  only the runs they uploaded while signed in. Off unless you set it up
  ([docs/oauth.md](docs/oauth.md)).
- **A guest** (anyone, no account) can check one PC: download the collector,
  run it, and get a **private link** to that one diagnosis. A guest cannot
  list, search or open anything else - not other runs, not the work log.
  Their run also appears in the master's list, so the master can log the job.
  After a fix they can check again from the result page and see **before and
  after**: the browser remembers the private links of the checks it sent
  (in its own storage, nowhere else) and compares the newest with the one
  before it.

## The everyday workflow

| The PC you are checking... | What happens |
|---|---|
| **Starts Windows and has a network** | Open the PC Doctor address in its browser, download the collector, run it, and say yes when it asks to send the result there: the private diagnosis opens in the browser. No sign-in. (Or drop the zip it makes on that page.) |
| **Starts Windows, no network** | Run the collector from a USB stick. The result is saved on the stick; drop the zip on the **Runs** page later. |
| **Will not start** | On the master, open **Photos** and show the QR code. Scan it with a phone and snap the error screen, the motherboard LEDs or the damaged part. The photo lands in the master's inbox within seconds, with any stop code already read and matched to earlier jobs. No app or sign-in on the phone. |
| **Shows nothing at all** | **Won't start** (under **Tools** for the master) has a checklist for each symptom (dead, debug LED on DRAM, beeps, ...). |
| **A laptop part seems faulty** | Open **Device tests** in its browser (a link on the home pages, under **Tools** for the master, on a run's page, and in the PC Doctor window): full-screen colours for dead pixels and backlight bleed, a keyboard that lights each key and shows stuck or double-pressing keys, mouse and touchpad buttons and wheel, touch screen, left and right speakers with a sweep, a microphone level and a camera preview. Mark each Pass, Fail or Skip, then copy the results as text or add them to the run's notes. |

Every route ends the same way for the master: **Log this job**. The work log
is the memory: next time the same stop code, part or symptom turns up, the
earlier job and its fix are shown first.

For the customer, **Service report** on a run's page (or on **Compare runs**)
lays the result out on one or two printed pages: your shop's name and contact
(set once on the **Account** page), the customer and device, the PC, what was
checked, the findings in plain words under "Needs fixing", "Worth knowing" and
"Checked and fine", key readings, what changed between two checks, and the
work done. **Print or save as PDF** uses the browser's own print window. What
you type can be saved with the work-log entry. A guest's private result has a
plainer version, **Print this result**, with none of the shop's details.

### The AI helper (optional)

With an Anthropic API key set (`ANTHROPIC_API_KEY` in `.env`), two buttons
appear for the master: **Describe with AI** on a photo (reads debug LEDs,
code displays and visible damage that plain OCR cannot) and **Fill empty fields
with AI** on the job form. It runs only when pressed, fills only empty fields,
is told never to invent a cause or fix, and its output is a draft to check.
What you ask it about is sent to Anthropic. Without a key, everything else
works unchanged.

## Run it

### On the master computer: Setup (the easy way)

1. Download `PCDoctor-Setup-<version>.exe` from the newest
   [dashboard release](https://github.com/HU3YN/PC-Doctor/releases) and run it.
   It is not code-signed, so Windows SmartScreen warns: choose **More info >
   Run anyway** (the release page has its SHA-256 and a `gh attestation
   verify` command to check it first).
2. Click **Install**, then **Finish** with "Start PC Doctor" ticked. Your
   browser opens PC Doctor; the first time, choose a name and a password.

No administrator rights are needed: Setup installs for your Windows account
only, into `%LOCALAPPDATA%\Programs\PC Doctor`, with a Start menu shortcut
(and a desktop one if ticked), and PC Doctor is listed in Settings > Apps,
where it is removed. The uninstaller asks whether to delete your data too
(default: keep it). Running a newer Setup updates PC Doctor: it closes the
running copy first and keeps your data. The PC Doctor window says when a newer
release is out (it asks GitHub at start and once a day; "Check for updates"
turns that off) and its button opens the release page; nothing is downloaded
by itself. [`launcher/installer/`](launcher/installer/) builds the Setup with
Inno Setup from the same files as the zip below.

### On the master computer: the portable zip (nothing installed)

1. Download `PCDoctor-dashboard-windows.zip` from the same release and unzip it
   somewhere it can stay, inside your own folders (for example Documents), not
   straight into `C:\` or onto a USB stick where other accounts could change it.
2. Double-click **`PC Doctor.cmd`**. Your browser opens PC Doctor; the first
   time, choose a name and a password. That is all the setup there is.

Python, the dashboard, the collector and photo reading are inside (in the zip
and in the Setup). PC
Doctor runs in the background; its small PC Doctor window opens the dashboard,
lets other PCs and phones in (and shows the address to use), starts it with
Windows, or quits. Closing the window keeps it running; starting PC Doctor
again brings the window back. The first start from the zip puts a PC Doctor shortcut on the desktop and in the Start
menu. Your data is kept in `%LOCALAPPDATA%\PC Doctor`, so a newer zip unzipped
elsewhere (or a Setup) picks up where the old one left off. Every file in the zip is pinned:
Python and Tesseract by the SHA-256 in `launcher/portable.json`, every Python
package by the hashes in `api/requirements.lock`. `README.txt` in the zip has the
details; [`launcher/`](launcher/) builds it.

### On the master computer: from a git copy

Get the code once ([Git](https://git-scm.com/download/win) needed):

```bash
git clone https://github.com/HU3YN/PC-Doctor.git
```

Then double-click **`Start-PCDoctor.cmd`** in that folder. The first time,
the browser asks you to choose a name and a password. (With Docker it also
asks for the **setup code** the window shows: it proves you are at the master
computer.)

Double-click **`Start-PCDoctor.cmd`** again any time to start it. It uses Docker if
Docker Desktop is running and Python if it is not, sets everything up the
first time (a few minutes), and opens the dashboard.

- **With Docker Desktop** running: nothing else to install. Includes photo reading.
- **Without Docker**: install [Python 3.11+](https://www.python.org/downloads/)
  (tick "Add python.exe to PATH") and, for the first start only,
  [Node.js](https://nodejs.org/) 20.19+ or 22.12+ (what the dashboard's build
  tool, Vite 8, accepts). Photo reading also needs the
  [Tesseract OCR](https://github.com/UB-Mannheim/tesseract/wiki) program.

Click "Load demo data" to look around with made-up runs and notes (removed
again with one click).

### Letting other PCs and phones reach the master

By default only the master computer itself can open the app. To let other PCs
download the collector and phones send photos, on a network you trust:

```bash
Start-PCDoctor.cmd -Lan
```

It prints the address to open, for example `http://192.168.1.20:8080`. Allow
it through Windows Firewall when asked. Guests on that network can check a PC
and send photos; only you can sign in and see what is stored. This is plain
HTTP: on a network you share with others, put HTTPS in front
([docs/lan-https.md](docs/lan-https.md)).

### Putting it in the cloud

[`deploy/`](deploy/) has Terraform for one small AWS server running k3s, the
Kubernetes manifests, Prometheus alerts, a Grafana dashboard and a k6 load
test. In CI the Kubernetes manifests get a schema check and the Compose stack
loads the alerts; the Terraform is not checked there. None of it **has ever
been applied to a real account**. Before exposing it to the internet: HTTPS only
(the sign-in cookie and photos must not travel in the clear), strong
passwords for PostgreSQL, Grafana and the metrics token, the master account
created straight away, and backups. [deploy/README.md](deploy/README.md) walks
through it.

### Monitoring a PC live

On the master, **Monitor** shows a PC's temperatures, loads, clocks, power
and fans as they happen: a tile per reading with its lowest and highest this
session, coloured by the same limits the diagnosis uses, history charts for
the last 5 minutes and the whole session, and an **All sensors** table with
every reading the PC sends (filter, copy as text). To start, press **Monitor
this PC** in the PC Doctor window on that PC, or start a session on the
Monitor page and give its address to the Rust capture collector
(`--live-url`) on another PC; frame times then show while the game runs.

The page also has a **Graphics load test**: a 3D scene of its own, drawn in
the browser with WebGL2, whose load rises in fixed steps for 1 to 10
minutes. It reports average FPS, 1% low and a score that only compares runs
of this same test version, keeps the last results in the browser and with
the live session, and the tiles keep updating while it runs. The finished
capture run is uploaded as usual.

On the master (Setup or the portable zip), **Monitor this PC** in the PC Doctor window
streams this PC's temperatures, loads, clocks and power to the Live page
every second (the full sensor list every 2 seconds), like NZXT CAM or HWiNFO.
**CPU load test** loads every CPU thread for a chosen time (5 minutes by
default), checks every result for calculation errors, and uploads the run
so the heat, throttling and stability checks judge it. A **power test** is
the same with the browser's graphics load test running at once.

The PC Doctor window's checks and tests (all but Game capture and Save event
logs) can also be started from the dashboard:
**Tests** in the menu (the Test center, shown on the master PC while its PC
Doctor window is running) has Check this PC, the Full bench workup, the CPU
load, power, memory, disk and network tests and Monitor, with the same
options and time estimates. It shows the running test live (progress, time
left, its numbers as small charts, the workup's steps), stops it if asked,
and opens the result when it is done. The tests run hidden, with no console
window; Windows asks for administrator rights where a test needs them.

### By hand

```bash
docker compose up -d --build
```

```bash
docker compose down
```

Data stays in Docker volumes between restarts (`docker compose down -v`
deletes it - use **Work log > Back up (.json)** first). Without Docker, see
[`api/README.md`](api/README.md) and [`web/README.md`](web/README.md).

**PostgreSQL 16 to 19 (December 2026).** The database moved to PostgreSQL 19
in a new volume (`pgdata19`). On the first start after updating, the
`db-upgrade` step copies an existing PostgreSQL 16 database (the `pgdata`
volume) into it, checks every table's row count, and only then lets the
API start; it does nothing on a fresh install or once copied. The old
`pgdata` volume is kept as a backup - once everything is there, remove it
with `docker volume rm <project>_pgdata` (`docker volume ls` shows the name).

## What it can find

58 fault types, each with its own check ([full list and thresholds](docs/rules.md)):

- **Performance:** stutter and hitches, long freezes (alt-tabs told apart),
  GPU-limited and CPU-limited games, frames going through the desktop compositor
- **Heat:** hot CPU or GPU, thermal throttling, thermal shutdowns, hot drives
- **Stability:** blue screens (with the stop code explained), hardware errors
  (WHEA), unexpected shutdowns, graphics driver resets, calculation errors in
  the CPU load test (an unstable overclock, undervolt, RAM or power)
- **Storage:** failing disks, worn SSDs, disk and file-system errors, full drives,
  Windows running from a slow hard disk, a slow drive or wrong data in the disk test
- **Memory:** failed memory tests, single-channel RAM, XMP off, mixed kits,
  RAM or video memory running out
- **Network** (from the network test): lost pings to the router (a local
  Wi-Fi, cable or adapter problem) or only to the internet (modem, line,
  ISP), slow or uneven replies, a weak Wi-Fi signal, an old adapter driver
- **Set-up:** devices with a problem in Device Manager, missing or old graphics driver, Power saver plan, worn laptop
  battery, a screen running below its refresh rate, firmware limiting the CPU,
  an Intel 13th/14th Gen CPU on a BIOS without Intel's fix, Windows 10 out of
  support, the page file turned off, a week or more without a restart, a restart
  waiting to finish updates
- **Before you start:** a drive with BitLocker on (get the recovery key
  first), Windows not activated, no recent restore point
- **Startup programs:** many programs starting with Windows, one starting
  from a Temp folder, unsigned startup programs, startup entries for files
  that are gone (each a "worth a look", never a verdict)

The thresholds are sensible starting values, not measured optimums. Tuning
them needs real, labeled faults ([fault-testing.md](docs/fault-testing.md)).

## Privacy

The collector reads hardware and performance data only. It never reads a
computer name, user name, serial number, file name or list of installed
programs - and CI fails if any of those shows up in real collector output.
From collector 1.0.1 it also records the program file names (e.g.
`chrome.exe`) of the other programs that drew to the screen during a
capture, with their frame counts and GPU time.
Details: [docs/privacy.md](docs/privacy.md).

## Layout

| Folder | What is in it |
|---|---|
| [`collector/`](collector/) | Windows collector (PowerShell 5.1 and 7), launcher, tests |
| [`collector-rs/`](collector-rs/) | Rust capture collector (frames and sensors only), with live streaming |
| [`workers/`](workers/) | Python analysis: parsers, rules engine, stop-code guide |
| [`api/`](api/) | FastAPI backend: runs, findings, work log, sign-in, live sessions, build comparison, PostgreSQL migrations |
| [`web/`](web/) | React + TypeScript dashboard |
| [`upload-service/`](upload-service/) | Go upload service: checks uploads and queues them in Redis |
| [`bot/`](bot/) | Discord bot with `/diagnose` |
| [`deploy/`](deploy/) | Terraform, k3s manifests, Prometheus, Grafana, k6 load test |
| [`ml/frames/`](ml/frames/) | PyTorch frame-time model, ONNX export and benchmark |
| [`ml/leds/`](ml/leds/) | Debug-LED photo classifier (not wired into the API yet) |
| [`sensor-node/`](sensor-node/) | ESP32 + SHT31 case sensor: firmware and UDP receiver |
| [`eval/`](eval/) | Scoring for the diagnosis, the AI troubleshooter and the photo reader |
| [`fuzz/`](fuzz/) | Hypothesis fuzz tests for everything that reads files from strangers |
| [`docs/`](docs/) | Privacy, threat model, testing, run format, rules, roadmap, results |

## Develop

```bash
pip install -e "workers[dev]" -e "api[dev]"
```

```bash
pytest workers -q && pytest api -q
```

```bash
npm --prefix web test && npm --prefix web run lint
```

Every part has its own run and test command in
[docs/testing.md](docs/testing.md). Every push runs them in GitHub Actions -
on Linux, on PostgreSQL, on real Windows for the collectors - plus a security
workflow (dependency audits, secret scan, fuzzing) that also runs weekly. See
[`.github/workflows/`](.github/workflows/).

## Where it is going

The code for all ten phases exists; what is left is mostly real-world
testing and measuring: captures from other PCs and games, more labeled
real faults, real photos, real accounts and a real server. See
[docs/roadmap.md](docs/roadmap.md) and [docs/testing.md](docs/testing.md).

## License

[MIT](LICENSE)
