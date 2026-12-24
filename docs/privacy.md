# Privacy: what the collector reads, what it never reads, what it uploads

PC Doctor is about hardware and performance. It has no interest in who uses a
PC or what they do on it. This page is the full list. The collector is open
source and short, so you can check every line of it:
[`collector/PCDoctorCollector.psm1`](../collector/PCDoctorCollector.psm1).

## The collector is read-only, with one exception

It changes no settings, installs no software, and runs no fixes. It reads,
and writes its findings to one folder.

The one exception (owner's decision, 2026-11-17): to read CPU temperature, a
capture run as administrator may install the PawnIO hardware-monitoring
driver. It does so only after you answer yes to "Install it for this
capture?" (the default is no) or pass `-InstallTemperatureDriver`, and it
removes the driver when the capture ends. `-NoTemperatureDriver` never offers
it. If PawnIO was already on the PC, it is used and left alone.

The driver is used only to read sensor values (temperatures, clock speeds,
power). It reads nothing that identifies you or the PC. While it is
installed, the collector leaves one registry value,
`HKLM\SOFTWARE\PCDoctor\PawnIOInstalledByCollector` (install time, driver
package name), written before the installer starts; only administrators can
change it. The next run as administrator uses it to remove a driver left
behind if the window was closed mid-capture, and deletes it once nothing is
left. While a capture runs, the driver's installer and libraries are copied
into a folder in the Windows Temp folder that only administrators can open,
and that folder is deleted at the end. The run records `capture.temperature_driver` (name,
version, whether it was already installed, whether you were asked, whether the
collector installed and removed it).

The memory test (`MemoryTest.cmd`, `Test-PCDoctorMemory.ps1`, from 1.0.9;
the PC Doctor window's **Memory test** button) borrows free memory, writes
test patterns to it, reads them back, and gives it back. It changes no
setting. It reads nothing beyond the PC specs listed below (for the RAM
modules and their speeds) and the amount of free memory, and its result is
only its own numbers: how much was tested, how long, how fast, and each
failed read as pattern, value written, value read and an offset inside the
test area (never a real memory address and nothing that was in memory
before). It sends nothing unless you send the result, the same way as a
check. Its "Windows memory test at next restart" choice only opens Windows'
own Windows Memory Diagnostic; that result lands in the event log, where the
next check reads it like any other memory test result.

The disk test (`DiskTest.cmd`, `Test-PCDoctorDisk.ps1`, from 1.0.9)
writes one test file of its own in a new folder at the root of the drive you
choose, times reads and writes on it and deletes it; it never opens, reads or
lists your files (it only looks at the drive root for empty folders an
earlier disk test left, by their exact name). It reads the PC specs and disk
health listed below, as a check does, and its result is only its own
numbers: speeds, latencies, how many test blocks read back wrong, and any
error Windows gave for a read or write of the test file. It sends nothing
unless you send the result, the same way as a check.
The network test (`NetworkTest.cmd`, `Test-PCDoctorNetwork.ps1`, from
1.0.9) contacts exactly these and nothing else: the PC's router (its default
gateway), `1.1.1.1` and `8.8.8.8` (Cloudflare's and Google's public DNS
servers, pinged by IP address, one small ping a second each), and the PC's own
DNS server, which it asks 5 times for `www.msftconnecttest.com` (the name
Windows' own internet check already asks for). It downloads nothing and
changes nothing. It reads the active adapter's model, kind, link speed and
driver version and date, and for Wi-Fi the signal, RSSI, band, channel,
radio type and link rate from `netsh wlan show interfaces`. Its result is only
those facts and the measurements: lost pings and round-trip times per target,
and the DNS times. It never records the Wi-Fi network's name (SSID), the
access point's address (BSSID), the profile name, the adapter's MAC address,
the connection's name, or any IP address of the PC, the router or the DNS
server (the DNS server is recorded only as "the router" or "other"). The BSSID
is compared in memory, while the test runs, to count how often the PC
changed access point; it is not written anywhere. Like a check, it sends
nothing unless you send the result.

The collector download carries one program that is not ours: Intel's
PresentMon, unmodified, in its `tools` folder. It is run from there during a
capture and is not installed.

## What it reads

| What | Where from | Why |
|---|---|---|
| CPU, graphics card, motherboard and BIOS model and version | Windows (CIM) | To describe the build and compare it with others |
| Memory modules: size, speed, part number, slot and bank (channel) label | Windows (CIM) | Single-channel RAM, XMP off, mixed kits |
| Graphics driver version and date; screen resolution and refresh rate | Windows (CIM) | Old or missing drivers |
| Windows edition, version, build, last boot time | Windows (CIM) | Context for crashes |
| Active power plan | `powercfg /getactivescheme` | Power saver slows a PC down |
| Battery design and current capacity (laptops) | Windows (WMI) | Worn batteries |
| Laptops only (from 1.0.9): Windows' battery report - capacities, cycle count, chemistry, the battery's maker and model name, the last 12 periods of capacity history, Windows' battery life estimates, and how many recent usage entries were on battery, on the charger or asleep. Not the battery's serial number (read only to mask it if the model name contains it), not the computer name or the BIOS and system fields in the report. The report has no program names. The report file is written to a new temporary folder and deleted | `powercfg /batteryreport /xml` | "The battery dies fast": worn, wearing fast, a gauge that needs calibrating, or a healthy battery with a big drain |
| Every check (from 1.0.9): what starts with Windows - the Run and RunOnce registry keys, the Startup folders, scheduled tasks outside `\Microsoft\` that run at sign-in or start-up, and running Automatic services whose program is not Microsoft's. Per item: its name (the registry value, shortcut, task or service name, scrubbed, with account SIDs replaced by `<sid>`), where it starts from, whether it is on (Task Manager's switch), the program's file name only, the kind of folder it is in (such as `program_files`, `appdata` or `temp`, worked out on the PC from the path, which is then dropped), whether the file is there, its publisher and whether it is signed. Never a folder path, command line or argument. Also the busiest programs over one second: program name, how many copies, CPU share and memory in use; never a command line, window title or path | the registry, the Startup folders, Task Scheduler, the service list (WMI), the files' version info and signatures, the process list | "My PC is slow": too many programs starting with Windows, something starting from a Temp folder, unsigned or missing startup programs, a program hogging the CPU or memory |
| Disk model, type, firmware, Windows disk number, health, wear, temperature, error counts | `Get-PhysicalDisk`, `Get-StorageReliabilityCounter` | Failing or worn drives |
| Size and free space of each drive letter, and which disk number holds it (from 1.0.7) | `Get-Volume`, `Get-Partition` | Full drives; whether Windows runs from a hard disk |
| Devices Device Manager shows with a problem: problem code and device class, and the device name only for hardware classes such as graphics, disks and network (from 1.0.7). Names of Bluetooth, audio, phone, printer and input devices are not kept: people name those | Windows (CIM, `Win32_PnPEntity`) | Missing drivers, devices Windows stopped |
| Page file: managed by Windows or not, how many, total size; no file paths (from 1.0.7) | Windows (CIM, `Win32_PageFileUsage`) | A page file turned off makes programs crash when RAM fills |
| Whether Windows is waiting for a restart to finish updates: yes or no only (from 1.0.8) | Two registry keys Windows Update and component servicing set | A restart that is due is a common reason a PC acts oddly |
| Before a repair (from 1.0.9, quick check and capture): for each fixed drive its letter and whether BitLocker or device encryption is on, off or suspended; whether a TPM is there, ready and its version; UEFI or legacy BIOS and whether Secure Boot is on; whether Windows is activated (the status and grace period only) and its edition name; whether System Restore is on, how many restore points there are and the age of the newest; free space on the Windows drive. **Never** the BitLocker recovery key or its ID, volume IDs, the product key or any part of it, restore point descriptions, or the account that signs in | Windows (CIM: `Win32_EncryptableVolume`, `Win32_Tpm`, `SoftwareLicensingProduct`, `SystemRestore`, `Win32_LogicalDisk`; Explorer's BitLocker property and Device Manager without administrator rights; the registry's Secure Boot, System Restore and edition values) | So the technician gets the recovery key before a BIOS update or a hardware change, and knows about activation and restore points before starting |
| Hardware events from the last 30 days: hardware errors (WHEA), unexpected shutdowns, blue-screen stop codes, thermal shutdowns, memory test results, disk errors, graphics driver resets, firmware speed limits | Windows System event log | Crashes and failing parts |
| Frame times of **one** program during a capture | PresentMon | Stutter and frame rate |
| Temperatures, loads, clock speeds, power, fan speed, memory use during a capture | LibreHardwareMonitor (if running), LibreHardwareMonitorLib through the temporary driver (if you allowed it), or Windows itself and `nvidia-smi` | Overheating, throttling, bottlenecks |

The exact list of event providers and ids is in `$script:EventQueries`, and the
only event data fields kept are in `$script:EventDataKept`, both at the top of
the module.

### Only when you ask: every error and warning, and the full event logs

Two collector options read more of the event log. Both are off unless you
turn them on (from collector 1.0.9).

- **`-AllEvents`** adds `events_all.json` to the run: every Critical, Error
  and Warning event from the System, Application and Setup logs in the event
  window, at most 2,000 (the newest), with time, log, source, id, level and
  the message. Each message goes through the same scrubber as other event
  text (file and folder paths become `<path>`, the computer name and the user
  name are replaced), then also loses mail addresses, IP addresses, account
  names (`DOMAIN\<user>`), account SIDs and the path of every web link, and
  is cut to 600 characters; no other event fields are kept. The
  Application log is about programs, so this file names programs and
  services that logged errors (for example `game.exe` crashing), and a
  message can still hold words the scrubber does not know are personal (a
  network or printer name). It **is** part of the run, so it is uploaded with
  it and visible to whoever can open the run, including through its private
  link. Use it when the hardware events are not enough.
- **`-ExportEventLogs`** (or `-EventLogsOnly`, or **Save event logs** in the
  PC Doctor window) saves the System, Application and Setup logs as `.evtx`
  files, the last 30 days or the whole logs, into a new
  `PCDoctor-eventlogs-...` folder next to the runs, with a README. These are
  Windows' own files, **not scrubbed**: they hold user names, program and
  file paths, network names and more. They are **never** put in the run zip
  and **never** uploaded: the collector zips only the run folder, and the
  server and the upload service keep only the run file names listed below.
  They stay on the PC until you delete them. The Security log is never
  saved.

## What it never reads

- **No names.** Not the computer name, not user names, not the Windows owner.
- **No serial numbers.** Not of the PC, the board, the disks or the memory.
- **No keys.** Not the BitLocker recovery key or its ID, not the Windows product key or any part of it.
- **No network identity.** No IP or MAC addresses, no Wi-Fi names (SSID) or access point addresses (BSSID), also not in the network test.
- **No files.** No file names, folders, documents, or browser data. The
  exception is program file names: the startup list and the busiest programs
  (from collector 1.0.9, see the table above) keep the program's file name
  (for example `OneDrive.exe`), never its folder.
- **No list of what is installed, beyond what starts with Windows and what
  was busiest, and only the drawing programs' names.** From collector 1.0.9
  the startup list names the programs set to start with Windows and the
  busiest programs at the time of the check (at most 20); a program that is
  installed but neither starts with Windows nor was running is not named.
  PresentMon sees every program that draws to the screen; the collector keeps
  the frame rows of the one program being tested and deletes the rest before
  the run is saved. From collector 1.0.1 it keeps, for each of the others (at
  most 20), its program file name (for example `chrome.exe` or
  `Discord.exe`), how many frames it drew and how much GPU time it used, in
  `manifest.json` (`capture.presentmon.other_programs`). The owner decided
  this on 2026-12-02: a capped game lost to a browser on a second screen, and
  the names show such a wrong pick at once. It names the programs that
  presented frames to the screen during the capture - windows, but also
  overlays and helpers such as a launcher's overlay (`SocialClubHelper.exe`
  on the owner's PC) - and nothing that never drew. No window titles, pages
  or files. The names reach whoever can open the run on the dashboard,
  including a private run link; they are not sent to the AI helper.
  Collector 1.0.0 and earlier keep only the count. From 1.0.2, when the
  program was chosen by GPU time and another program that could have been
  chosen drew more frames, that one program's name and frame count are also
  kept (`capture.presentmon.more_frames_elsewhere`) and written in the same
  words to `collector.log` ("... drew more frames; ... was kept"). It can be a
  program outside the 20 listed, so a run names at most 21 programs.
  During a capture the collector also notes which program's window is in
  front, but stores only a yes/no per second for whether it was the game's
  (`game_foreground` in `sensors.csv`), never the other program's name. From
  1.0.3 it also looks while it waits for the game before the capture; that
  keeps only a yes/no in `manifest.json` (`capture.load_at_start.game_in_front`),
  and the name of the program in front is used for the comparison in memory
  and never written.
- **No volume labels** (people name drives after themselves).

As a second line of defence, any text taken from Windows (event messages) is
scrubbed before it is saved: user-folder paths, serial numbers, the computer
name and the current user name are replaced with placeholders. From collector
1.0.6 the same scrub covers every line of `collector.log`, every warning in
`manifest.json`, the power plan name, disk names and the sensor names in
`sensors_raw.json`. From collector 1.0.9 every file or folder path in that
text becomes `<path>`, not only user folders: a file-system corruption event
(Ntfs 55) can name the damaged file, for example
`"\Users\John\Documents\Tax 2025.pdf"`, without a drive letter or as
`\Device\HarddiskVolume3\...`. Only paths that name no person stay: disk and
device names such as `\Device\Harddisk1\DR1` (the diagnosis reads the disk
number from them), drive roots such as `C:\`, volume names and Windows'
System32 folder (driver names).

This is tested, not just promised: on every change, CI runs the collector on a
real Windows machine and fails if the computer name, the user name or a serial
number appears anywhere in the output (`collector/tests/Invoke-IntegrationTest.ps1`).

## What goes over the network

The collector download from a release or a PC Doctor server fetches nothing
from the internet. The temperature driver's installer and libraries are
inside it too. (It talks to the network only to upload a run to your
PC Doctor server, when you give it one.)

There is one case where the checked PC makes a request by itself. A copy of
the collector without PresentMon (a git checkout) fetches it at the first
capture: one download from github.com, kept only if it is the exact file
expected (pinned SHA-256) and Intel signed it. The request sends nothing
about the PC. GitHub sees the PC's IP address, as it does for any download.
`-NoDownload` switches this off; the capture then has no frame times.

There is a second case, for the temperature driver. A git copy of the
collector does not have the driver's installer and libraries. Only after you
answer yes at the driver question, it fetches them: PawnIO's installer from
github.com and the libraries from nuget.org (`Get-TemperatureTools.ps1`).
Each file must match its pinned SHA-256, and the installer must also carry
namazso's signature. The requests send nothing about the PC. GitHub and
nuget.org see the PC's IP address, as for any download. Answer no and nothing
is fetched.

The master computer makes the same one download when `Start-PCDoctor.cmd`
starts it without Docker (or when its Docker image is built), so that the
collector it offers has PresentMon inside.

### The update check (portable dashboard and Setup, from dashboard 1.0.0)

The PC Doctor window on the master computer asks GitHub whether a newer
dashboard release is out: about 15 seconds after it starts, then once a day
while it runs. It is one ordinary HTTPS request,
`GET https://api.github.com/repos/HU3YN/PC-Doctor/releases?per_page=100`, with
the User-Agent `PC-Doctor-update-check`, no token, no cookie and nothing about
the PC, its user, its runs or its version (the comparison with this copy's
version, from its `VERSION.txt`, happens on the PC). GitHub sees the master
computer's IP address, as for any visit to github.com. If a newer release is
out, the window shows a line and a "Download the update" button that opens the
release page in the browser; nothing is downloaded or installed by itself. A
failure (no network, GitHub's limit for requests without a token) is written
to `launcher.log` only, as its kind (for example `HTTP 403`), and the check
is tried again an hour later. Untick "Check
for updates" in the window to stop it (`checkUpdates` in `launcher.json`).
The PCs being checked never make this request: the collector has no update
check.

PC Doctor's Setup itself sends nothing anywhere. It installs into
`%LOCALAPPDATA%\Programs\PC Doctor` and registers the uninstaller in the
current user's part of the registry; the data folder, `%LOCALAPPDATA%\PC
Doctor`, is kept on update and kept on uninstall unless you answer yes to
deleting it.

## What is uploaded

Nothing, unless you upload it. The collector writes a folder and a zip next to
itself. You upload the zip by dropping it on the dashboard, by giving the
collector `-UploadUrl`, or (from 1.0.7) by answering yes when a collector
downloaded from a dashboard on another PC asks "Send the result to <that
dashboard's address>?" (its `send-to.txt`; with no answer, a no, or
`-NonInteractive`, nothing is sent). The server keeps only the known files from the zip
(`manifest.json`, `specs.json`, `events.json`, `events_all.json` (only there
with `-AllEvents`), `disks.json`, `presentmon.csv`, `sensors.csv`,
`sensors_raw.json`, `collector.log`) and ignores anything else, `.evtx` files
included.

Open any of them in Notepad - they are plain text. The format is described in
[run-format.md](run-format.md).

## Who can see what

Everything stored - runs, findings, the work log, photos - is visible only to
the signed-in master. Someone without an account can upload a run and open
that one run through a private link; the link's key is random, and only a
hash of it is stored. They cannot list or open anything else. A test fails
the build if any part of the API is left open by accident
(`api/tests/test_auth.py`).

For "Before and after", the web page keeps the private-link keys of up to ten
checks sent from that browser (uploaded on the page, or opened by the
collector that sent them), with their dates, in the browser's own storage.
Nothing else is kept there and none of it is sent anywhere else. "Forget the
checks uploaded from this browser" on a result page clears it; do that on a
shared computer.

The master's password is stored as a salted scrypt hash. Sign-in sessions are
random tokens kept in an HttpOnly cookie; the database holds only their hashes.

## Signing in with Discord or Google

This is optional and off until the master sets it up ([oauth.md](oauth.md)).

- **What is asked for.** The smallest scope each provider has: `identify` on
  Discord, `openid` on Google. No email, no friends list, no servers.
- **What is stored.** The provider's name and its id for the person (Discord's
  user id, Google's `sub`) - nothing else: no name, email or picture
  (`Identity` in `api/pcdoctor_api/models.py`). The account gets a made-up
  username such as `discord-1a2b3c4d` and no password. The provider's access
  token is used once to read the id and is not kept.
- **What a member can see.** Only the runs they uploaded while signed in, and
  of those only the diagnosis: not the master's notes, not the work log, not
  similar cases from other people's runs (`/api/me` in
  `api/pcdoctor_api/routers/runs.py`). They can delete their own runs. Every
  master-only route answers 403 to a member, and a test checks each one
  (`api/tests/test_auth.py`).
- **Who can sign in.** With `PCDOCTOR_OAUTH_SIGNUP=false` (the default), only
  identities the master has linked. With `true`, anyone with a Discord or
  Google account gets a member account. The master can remove members; their
  identities go with them.

## Notifications and the Discord bot

- **The webhook** (`PCDOCTOR_NOTIFY_WEBHOOK_URL`, optional) is sent one line
  when a guest uploads a run: the verdict and the headline, e.g. "New guest
  run (warning): GPU runs hot". Never the private link, the label, the PC's
  parts list or anything about who sent it (`api/pcdoctor_api/services/notify.py`).
- **The bot** (`bot/`) uploads a file someone gives it to `/diagnose` as a
  guest, under a fixed file name (the person's own file name is not sent),
  and replies with the summary. The reply is visible only to that person
  unless they choose to show the summary to the channel; the private link
  always goes to them alone. The bot keeps nothing. Its token (`PCDOCTOR_BOT_TOKEN`) only gives it a higher
  upload limit; it cannot read any run.

## Live view

Optional. When the master starts a live session and the capture collector is
given its address (`--live-url`), the collector sends frame times and sensor
readings while it runs - the same numbers that end up in `presentmon.csv`
and `sensors.csv`, without program names. They are held in memory (or in
Redis) for at most 6 hours, never written to the database, and visible only
to the master. The session's address can only add samples; it reads nothing.

## Test center

The Test center page starts the PC Doctor window's tests (Check this PC, the
disk, network, memory, CPU load and power tests, the full bench workup and
the monitor) and shows their progress. Nothing new leaves the PC. The page
and the window talk through one folder on this PC (`bench` in PC Doctor's
data folder, readable only by this Windows user): the dashboard server writes
one small request file per start or stop (the test's name and its fixed
options, such as a drive letter, a size or a duration, and the time), and
the window writes `status.json` with the test's progress. The progress holds
only numbers (temperatures, speeds, error counts, ping times to the router
and two public addresses named by those fixed words, Wi-Fi signal strength in
percent) and fixed words, never user or computer names, paths, network
names, IP or MAC addresses. The server checks every field before the page
gets it, drops anything else, and replaces anything that looks like a folder
path in a message with `[folder]`. Only the master sees it, and tests can be
started only from the browser on this PC. Request files are deleted by the
window once read; the results are saved and uploaded to this PC's own
dashboard exactly as when the tests are started from the window's buttons.

## The monitor and the CPU load test (from collector 1.0.9)

**Monitor this PC** in the portable dashboard's PC Doctor window runs the
collector's monitor (`collector/Watch-PCDoctor.ps1`). It reads the same
sensors as a capture: temperatures, loads, clock speeds, power, fan speeds,
voltages, memory and drive use, as LibreHardwareMonitor or Windows report
them. It sends them only to this PC's own dashboard (`127.0.0.1`), to a live
session the PC Doctor window opened: every second the named readings of
`sensors.csv` (CPU and GPU temperature, load, clock, power, fan, VRAM and
RAM use) and, every 2 seconds, the full sensor list: each part's name (for
example the CPU or graphics card model, a drive model, a network adapter
name) and its sensors' names, values and units. The names pass through the
same scrubber as event text, so a path, the computer name or the user name
in one is removed. No program names, no file names, nothing about the
person. Like any live session it is held in memory for at most 6 hours, never
written to the database, and only the signed-in master can watch it.

The **CPU load test** (and the **power test**, the same CPU load while the
browser runs its graphics load test) runs arithmetic on every CPU thread and
counts wrong answers. When it ends, the monitor saves a normal run
(`PCDoctor-stress-<date>.zip`: `manifest.json` with the score and the error
count, `specs.json`, `events.json`, `disks.json`, `sensors.csv`, the same
fields as a capture, no frame times) and the PC Doctor window uploads it to
the same dashboard and opens the diagnosis.

The temperature driver works as for a capture: only after a yes, removed
when the monitor stops. If the monitor's window is closed instead, a hidden
helper started with it removes the driver once the window is gone.

## Photos

Photos sent through a QR link are **stored** on the master (they are the
record of a PC that could not run the collector). Before storing, each photo
is re-encoded, which removes the location, phone model and other hidden data
cameras put in the file. Only the master can view or delete them. The link a
phone uses can add photos for 12 hours and can read nothing.

A photo uploaded directly on the "Won't start" page is read in memory and not
stored. Either way: photograph the PC, not people or paperwork.

If the optional AI helper is switched on and you press its button, that photo
or text is sent to Anthropic's API. It is never sent automatically.

## Device tests

The **Device tests** page (`/device-tests`) runs in the browser on the PC
being checked and sends nothing. The microphone and camera are asked for only
when you click Start; the sound goes to the level bar and the picture to the
page, nothing is recorded or uploaded, and both stop on Stop, when the page is
left and (the camera) when the tab is hidden. The browser allows them only on
a secure address or `localhost`, so the server's Permissions-Policy allows
them for its own pages (`microphone=(self), camera=(self)`) and for no other
site or frame. The keys pressed are counted on the page, never typed text
kept. The marks and notes stay in the browser tab (session storage) until it
is closed. The results text holds the marks, key and button counts, the
loudest microphone level and the camera's picture size, never the device names
(a headset's name can include its owner's). It leaves the page only when you
copy it or press **Add to the run's notes** (master only), which saves it in
that run's notes on this server.

## The work log

The work log is your own notes about repairs. The rule is the same: the
machine and the fix, never the customer. The form says so, and an entry that
looks like it contains an email address, a phone number, a serial number or a
customer's name is flagged with a warning. Your own job number is fine.

## Service reports

The **Service report** page builds a printable sheet from a run in the
browser, from what the dashboard already shows; printing or saving it as a
PDF goes through the browser's own print window, and nothing is sent anywhere
to make it.

- **The shop's details** (name, contact lines, a footer line) are typed on
  the Account page and stored in this dashboard's database (`settings`
  table). Only the signed-in master can read or change them; a guest's
  printed result never shows them.
- **The customer's name, the device, the work done and the notes** are typed
  on the report page. They stay in that browser tab unless you press Save.
  Saved, they go with a work-log entry: the device and the work done in the
  entry's own fields, the customer's name and the notes in two separate
  fields (`customer`, `customer_note` on `work_log`). This is the one place a
  customer's name is kept, and only because you chose to save it. Those two
  fields never leave the database: they are left out of the work-log export
  (JSON, CSV and Markdown), the search, similar jobs and anything sent to the
  AI helper. Deleting the entry deletes them; clear the field and save to
  remove just the name.
- **A guest's version** ("Print this result" on a private link) has the
  diagnosis only: no shop details, no customer, no notes, no work log.
- **The summary** at the top of the sheet is written in the browser from the
  findings and from the work done and notes typed on the page; it is not
  stored anywhere, and the customer's name is not part of it.

## Job board and check-in slip

- **The job board** (Board in the menu) shows each work-log entry's stage
  (checked in, diagnosing, waiting for parts, waiting for the customer, ready
  for pickup, picked up) and since when it has been there (`stage`,
  `stage_since` on `work_log`). Neither holds anything about the customer.
  The board shows the title, the device, the job number, how long the job has
  been in, and the linked run's verdict; never the customer's name. Master
  only, like the rest of the work log. The stage and its time are in the
  work-log export and come back on import.
- **The check-in slip and claim tag** print from an entry in the browser,
  with the same print styles as the service report: job number, date in, the
  machine, the symptoms and the shop's details. The customer's name is printed
  only if it was already saved with a service report; otherwise the slip has a
  line to write it on by hand, and what is written on paper is never stored.
  Nothing is sent anywhere to print it.

## The copy left by the PostgreSQL upgrade

The move from PostgreSQL 16 to 19 (December 2026) copies the database into a
new volume and keeps the old one as a backup: the `pgdata` Docker volume, or
the `pgdata` folder on the database volume in Kubernetes. That backup is a
full copy of the database at the time of the upgrade - runs, work log,
accounts and private links. Anything deleted in the dashboard afterwards is
still in it. Once the upgraded database has everything, remove it: `docker
volume rm <project>_pgdata` (README, "By hand"), or delete the folder on the
Kubernetes volume.

## For shop machines (KT Electronics)

- Ask the owner before running the collector on a shop or customer machine.
- Never put customer names, serial numbers or customer data in this
  repository, in sample data, or in the work log's own fields. A customer's
  name belongs only in the service report's Customer field, saved only when
  you need it (see "Service reports" above).
- A run's label (set with `-Label`, or by renaming the run on the dashboard;
  the collector no longer asks for one) is yours to choose: "bench 3, GPU
  swap", never a customer's name.
