# The rules engine

Each rule is one small function that looks for one kind of fault and returns
findings written the way a technician would explain them. The code is in
`workers/pcdoctor_analysis/rules/`; `pcdoctor-analyze rules` prints this list.

A rule answers one of three ways, and the dashboard shows which:

- **found** - here is the problem, the numbers behind it, and what to check next
- **passed** - it looked and found nothing wrong
- **not checked** - the run does not contain the data it needs (it never guesses)

## What it detects

| Code | Kind | Detects | Needs |
|---|---|---|---|
| `hardware.whea_fatal` | Processor | The hardware reported an error it could not recover from. | the Windows event log |
| `hardware.whea_corrected` | Processor | The hardware keeps making errors that it manages to correct - an early warning. When every error is on the PCIe link, the text says a few are common (often with PCIe power saving on) and suggests turning power saving off; the severity is the same. | the Windows event log |
| `power.unexpected_shutdown` | Power / PSU | The PC lost power or froze and was forced off, without a blue screen. | the Windows event log |
| `stability.bluescreen` | Windows / software | Windows crashed with a stop code (blue screen); links a disk error just before it, and for 0x9F on a USB drive hints at the drive failing to power down. | the Windows event log |
| `gpu.driver_timeout` | Graphics card | The graphics driver stopped responding and Windows restarted it. | the Windows event log |
| `storage.io_errors` | Storage (SSD / HDD) | Windows logged bad blocks, drive resets, I/O retries or file-system corruption; names the drive, for a USB drive or card says so and softens the advice, and says how old the errors are unless one was logged during the capture. | the Windows event log |
| `memory.diagnostic_failed` | Memory (RAM) | Windows Memory Diagnostic found bad memory. | a Windows Memory Diagnostic result in the event log |
| `memory.test_errors` | Memory (RAM) | PC Doctor's own memory test read back values different from what it wrote: critical, with the steps to find the cause (XMP/EXPO off, one stick at a time in the first slot, reseat, the board's QVL, replace the stick). Names the patterns that failed, and whether the same one or two data bits failed every time (one chip or contact) or many (settings as likely). A clean run is a note that says what was covered, how long it ran, and that a test inside Windows cannot reach the memory Windows uses; a clean run under 3 minutes, or one stopped before a full pass, is called some evidence, not good evidence (one pass takes seconds on a modern PC). | the `memory_test` field of a memory test run (collector 1.0.9) |
| `cpu.firmware_speed_limit` | Processor | The firmware is holding the processor below full speed (Kernel-Processor-Power 37). A warning when one processor was held back 10 minutes in total or the busy CPU ran below 90% of its rated speed in the capture; otherwise a note. On a laptop (system type laptop, or no system type and a battery; a desktop with a UPS battery stays a desktop) a long total alone is a note: thin laptops lower the CPU speed on battery as routine power management, and it matters only if the laptop is slow under load on its charger. A laptop still warns when the same run measured a slow busy CPU or thermal throttling. | the Windows event log |
| `cpu.stress_errors` | Processor | The CPU load test (or power test) from the monitor got a wrong answer from a calculation with a known result: the CPU, its overclock or undervolt, memory or power is unstable under full load (critical). A clean test is a note with its score. | a CPU load test or power test run from the monitor (`stress_test` in manifest.json) |
| `cpu.raptor_lake_bios` | Motherboard / BIOS | An Intel 13th or 14th Gen desktop CPU runs on a BIOS older than Intel's stability fix. | CPU name and BIOS date from the collector |
| `performance.stutter` | Performance | Uneven frame times: spikes, hitches, or 1% lows far below the average. Frames over 1 second are left out of these numbers and reported separately; the text also says when frames stop well before the capture ends. One burst of hitches within a minute, then at least two minutes of smooth play, is a note, not stutter. | a PresentMon capture |
| `performance.long_freezes` | Performance | Gaps of more than 1 second between frames that were not alt-tabs: a loading screen or pause menu, or a real freeze. A warning only when the collector saw the game in the foreground through the gap; otherwise information. Gaps while another window had the foreground are left out (see "Long gaps and alt-tabs" below). | a PresentMon capture; the `game_foreground` column of sensors.csv to tell alt-tabs apart |
| `performance.composed_presentation` | Performance | 80% or more of the game's frames went through Windows' desktop compositor (PresentMon `PresentMode` starting with "Composed:"): windowed, or borderless without independent flip. Some added input lag; a setting, not a fault (info only). | the PresentMode column of a PresentMon capture |
| `performance.gpu_limited` | Performance | The graphics card is the limit on frame rate (normal in most games). | GPU load from sensors, or GPU busy time from PresentMon |
| `performance.cpu_limited` | Performance | The processor is the limit on frame rate while the graphics card waits. | GPU and CPU load from sensors |
| `storage.disk_unhealthy` | Storage (SSD / HDD) | Windows reports a disk as unhealthy, or the disk has uncorrectable errors. | disk health from the collector |
| `storage.ssd_worn` | Storage (SSD / HDD) | An SSD has used most of its rated write life. | disk reliability counters (needs administrator) |
| `storage.drive_hot` | Thermal / cooling | A drive runs hot enough to slow itself down or wear faster. | disk reliability counters (needs administrator) |
| `storage.low_space` | Storage (SSD / HDD) | A volume is almost full. | volume sizes from the collector |
| `storage.slow_disk` | Storage (SSD / HDD) | PC Doctor's own disk test measured a drive far slower than any working drive of its kind (warning): sequential reads under 800 MB/s for an NVMe SSD, 250 for a SATA SSD, 30 for a hard disk (a nearly full old laptop disk reads 40-50 MB/s near the inner edge of the platter); sequential writes under 150, 80 and 12 MB/s (writes are sent straight to the drive, so these floors are low); a typical random 4 KiB read (QD1) over 1, 2 and 40 ms, or one read in a hundred over 50, 50 and 500 ms (stalls). Advice per kind (M.2 slot and heat for NVMe, SATA 3 port, cable and AHCI for SATA, a failing hard disk). A normal result, or a USB, RAID or unknown drive (not judged), is a note with the numbers. When the test recorded BitLocker encrypting or decrypting the drive (collector 1.0.9, `bitlocker_start` / `bitlocker_end`), a slow result is a note: the drive was busy, test again when BitLocker has finished. Tests shorter than 1.5 s or with fewer than 20 requests are not judged. | the `disk_test` field of a disk test run (collector 1.0.9) |
| `storage.disk_test_errors` | Storage (SSD / HDD) | During PC Doctor's disk test a block read back with data that was not written there, or the drive refused a read or write with a hardware error (Windows errors 21, 23, 27, 29, 30, 31, 121, 483, 1117, 1167, 1392): critical, back up first. Any other error that stopped the test (a full disk, for example) is a note. | the `disk_test` field of a disk test run (collector 1.0.9) |
| `storage.windows_on_hdd` | Storage (SSD / HDD) | Windows runs from a hard disk, not an SSD (a note, not a fault). | disk types and which disk holds C: (collector 1.0.7; older runs only when every internal disk is a hard disk) |
| `memory.single_channel` | Memory (RAM) | Only one memory module is fitted, or the sticks all sit on one channel, so the RAM runs in single-channel mode. | memory modules from the collector |
| `memory.slow_speed` | Memory (RAM) | The RAM runs slower than it is rated for - the XMP/EXPO profile is probably off. Soldered memory (LPDDR, a slot named "on board", or a laptop that lists no DIMM or SODIMM) passes: it runs at the speed the laptop maker set. A laptop with plug-in sticks gets a note without XMP advice. The stutter and CPU-limited advice also leaves XMP out on a laptop. | memory module speeds from the collector |
| `memory.mixed_modules` | Memory (RAM) | The memory modules are different sizes or different models. | memory modules from the collector |
| `memory.ram_exhausted` | Memory (RAM) | The PC ran out of free memory during the run. | RAM usage from sensors |
| `gpu.vram_exhausted` | Graphics card | The graphics card ran out of video memory during the run. | VRAM usage from sensors |
| `driver.gpu_missing` | Driver | No real graphics driver is installed (Microsoft Basic Display Adapter). | graphics adapters from the collector |
| `driver.gpu_old` | Driver | The graphics driver is old. | graphics driver dates from the collector |
| `driver.device_problem` | Driver | Device Manager shows a device with a problem: a missing or damaged driver, or a device Windows stopped (code 43). Disabled and unplugged devices are left out. A warning for graphics, disk, storage controller or processor; a note otherwise. | Device Manager's list (collector 1.0.7) |
| `os.power_saver_plan` | Windows / software | Windows is set to the Power saver plan, which caps CPU speed. | the active power plan from the collector |
| `os.windows_10_end_of_support` | Windows / software | The PC runs Windows 10, which no longer gets regular security updates. | Windows edition from the collector |
| `os.no_page_file` | Windows / software | Windows has no page file, so programs crash when the RAM fills up. Not checked when Windows says it manages one but none is in use. | page file settings (collector 1.0.7) |
| `os.long_uptime` | Windows / software | Windows has run for a week or more without a restart (a note, not a fault). | the last start time from the collector |
| `os.restart_pending` | Windows / software | Windows is waiting for a restart to finish installing updates (a note, not a fault). | the restart flags Windows sets (collector 1.0.8) |
| `safety.bitlocker_on` | Windows / software | A fixed drive is encrypted with BitLocker or Windows device encryption, with protection on, locked or suspended: make sure the customer has the recovery key before a BIOS or firmware update, or a motherboard, TPM or drive change, or the data may be locked out. A note, never a fault (most new laptops encrypt); the run page's "Before you start" box shows it at the top. Drives whose state could not be read are left out; none read is "not checked". A drive BitLocker is encrypting or decrypting right now is named with its progress ("decrypting C: (36% still encrypted)"), with a line that a disk test run meanwhile is not a fair measure. | the drive encryption status from the collector (1.0.9; Win32_EncryptableVolume as administrator, else Explorer's BitLocker property). Never the recovery key or its ID |
| `safety.windows_not_activated` | Windows / software | Windows is not activated, has no licence or was found not genuine (a warning), or runs on an activation grace period (a note, with the days left): tell the customer before the repair, so it is not put down to the work. | the activation status from the collector (1.0.9, SoftwareLicensingProduct). Never the product key |
| `safety.no_restore_point` | Windows / software | System Restore is off, it is on with no restore point, or the newest restore point is 30 days old or more: make one before changing drivers or updates (a note). When the restore points could not be listed (no administrator rights) and System Restore is on, it passes. | the System Restore setting and restore points from the collector (1.0.9) |
| `os.many_startup_items` | Windows / software | 15 or more programs that are on start when someone signs in (Run and RunOnce keys, Startup folders, logon and boot tasks; Windows' own in the Windows folder not counted): slow start-up and memory held (a note). Names the ones on a short list that are commonly not needed at start-up (game stores, chat and music apps, Edge pre-launch, iTunes helper, Acrobat tray helper, the Java update checker, download programs) and counts the services from other publishers. | the startup list (collector 1.0.9) |
| `os.startup_from_temp` | Windows / software | Something that is on starts with Windows from a Temp folder, where installed programs do not live: worth a look, never called malware (a warning). RunOnce entries are left out, since installers use them to finish after a restart, and so are entries whose file is gone (the missing-file note reports those). | the startup list (collector 1.0.9) |
| `os.unsigned_startup` | Windows / software | Something that is on starts with Windows from a file with no signature, or one that does not check out: worth a look, often a small tool or a script (a note). Not checked when no signature was checked. | the startup list (collector 1.0.9) |
| `os.startup_missing_file` | Windows / software | Something that is on starts at sign-in from a file that is no longer there: a leftover that can show an error at sign-in (a note). Services are left out. | the startup list (collector 1.0.9) |
| `display.refresh_below_max` | Peripheral / display | A screen runs at a much lower refresh rate than it can do. | the screens and their refresh rates from the collector |
| `power.battery_worn` | Power / PSU | The laptop battery has lost a large part of its capacity: a warning from 40% lost, a note from 30%. With Windows' battery report (collector 1.0.9) it also says the run time Windows estimates now against new, and the cycle count against the typical rating; next steps: replace below about 60-70% of design, check for swelling, a worn battery can slow the CPU on battery, check for a charge limit. | battery capacities from the collector (the battery report's when present, else WMI) |
| `power.battery_wear_fast` | Power / PSU | The battery report's history shows the battery losing capacity faster than usual (3+ points of design a month over 4+ weeks); says when it would reach 60% at that rate. | the capacity history from Windows' battery report (collector 1.0.9) |
| `power.battery_cycles_high` | Power / PSU | The battery has done 500+ charge cycles, around what many laptop batteries are rated for (hedged: ratings run from about 300 to 1000+), while it is not yet worn enough for `power.battery_worn` (a note). | the battery's cycle count (not every battery reports one) |
| `power.battery_calibration` | Power / PSU | The full charge capacity rose by 5+ points of design from one period to the next (a battery does not regain capacity): calibrate the gauge before judging the battery (a note). A change of design capacity (another battery) is not counted. | the capacity history from Windows' battery report (collector 1.0.9) |
| `power.battery_drain_high` | Power / PSU | The battery holds 80%+ of its design capacity but Windows estimates under 2.5 hours with the screen on from a full charge: something draws a lot of power (a note with what to check, including a charge limit). | battery health and Windows' battery life estimate (collector 1.0.9) |
| `thermal.cpu_hot` | Thermal / cooling | The processor runs too hot under load. | CPU temperature from sensors |
| `thermal.cpu_throttling` | Thermal / cooling | The processor slows itself down when it gets hot. | CPU temperature and CPU clock speed from sensors |
| `thermal.gpu_hot` | Thermal / cooling | The graphics card runs too hot under load. | GPU temperature from sensors |
| `thermal.gpu_throttling` | Thermal / cooling | The graphics card cuts its clock speed when it gets hot. | GPU temperature, clock speed and load from sensors |
| `network.packet_loss` | Network | Pings were lost during a network test. Loss to the router is a problem inside the house (Wi-Fi signal or interference, a cable or port, the adapter or its driver); a clean router with loss to both public hosts points at the modem, the line or the ISP. 2% or more is a warning, 10% or more critical; one public host dropping pings while the other answers is ignored (that host's own limit). Nothing answering at all is critical; a router that answers no ping while the internet answers is left out (some routers ignore pings). Needs 30 pings to a target. A clean test is a note with the router and internet times. | the `network_test` field of a network test run (collector 1.0.9) |
| `network.high_latency` | Network | Slow or uneven replies during a network test: from the router a median of 30 ms or more, 1 ping in 20 over 100 ms or jitter of 20 ms or more (busy or interfered Wi-Fi, a device uploading); with a quick router, from the better public host a median of 100 ms or more, 1 in 20 over 300 ms, or jitter of 30 ms or more on both (a slow or full line, bufferbloat). A warning; needs 20 replies. | the `network_test` field of a network test run (collector 1.0.9) |
| `network.weak_wifi` | Network | The Wi-Fi signal averaged under 40%, or the RSSI under -70 dBm, during a network test: slow and dropping, whatever the plan. A warning, with the steps (closer, 5 GHz near the router and 2.4 GHz far away, antennas, driver, a cable). Not checked when netsh could not be read. | the Wi-Fi facts of a network test run, read from netsh |
| `network.old_adapter_driver` | Driver | The network adapter's driver is four years old or more: a warning for Wi-Fi (old Wi-Fi drivers often drop or connect slowly), a note for Ethernet. Drivers dated 2006-06-21 (shipped inside Windows) are not judged. | the adapter's driver date from a network test run |
| `thermal.shutdown` | Thermal / cooling | Windows shut the PC down because a temperature sensor hit its critical limit. | the Windows event log |

## Long gaps and alt-tabs

A gap of more than a second between frames is what an alt-tab looks like, and
also what a real freeze looks like. On the owner's GTA V capture (2026-11-29)
all four 1.9-2.6 s gaps were alt-tabs, so an unexplained gap is no longer a
warning.

- **Clock.** PresentMon and the sensor log share no clock. Both start with the
  capture, and PresentMon's timestamp column counts from when it started
  recording, so the first frame's timestamp is taken as its time into the
  capture (the same clock as `elapsed_s` in sensors.csv). On the GTA V capture
  each gap lines up with sensor samples where the GPU load drops to 0-2%. To
  allow for a couple of seconds of offset, each gap is checked with 2 s of
  slack on both sides.
- **With the `game_foreground` column** (newer collectors, one flag per 1 s
  sample): any sample in that window where another window had the foreground
  makes the gap an alt-tab, and it is not counted as a freeze. A gap where every
  sample says the game had the foreground is a likely freeze and raises a
  **warning** naming only those gaps. If every gap was an alt-tab the rule
  passes and the report gets a short note instead (or the stutter finding
  mentions them, when it fires).
- **Without the column** (older runs), or with unknown samples: the same
  hedged text as before, at **info** severity. The real case shows an
  ambiguous gap is usually an alt-tab, so it should not turn the verdict to
  "warning" on its own; the warning is kept for when the record proves the game
  was on screen.
- Gap times and "frames start / stop at" are given on the capture clock, and
  the frame-time chart is shifted onto the same clock as the sensor charts.

**One burst, then smooth play** (rules 2026.12.2). A run whose hitches (spikes
of 100 ms or more) all fall within 60 s, followed by at least 2 minutes of
play that would not be called stutter on its own, is not reported as stutter:
the report gets a note naming the burst instead. Before the burst and after it
together must have no hitch and fewer spikes a minute than the stutter limit;
the 1% low is judged on the part after the burst only, because the part before
can be a menu or loading screen at a steady lower frame rate. 2 s either side
of the burst are left out. Why: a level, round or mission loading in does this
once, and the owner labelled two such GTA V runs smooth (a mission start, 5
hitches within one second; a golf round loading, 8 hitches in 32 s; each
followed by smooth play). The limits were chosen with those two runs and the
two real stutter runs (hitches spread over 4.5 minutes) in view, so they agree
with the labels by construction; the next captures are the test. Settings:
`Thresholds.burst_max_span_s`, `burst_min_after_s`, `burst_pad_s`.

From rules 2026.12.4 (an independent code review, 2026-12-08): the spans
are measured in play time, with long gaps (pauses, alt-tabs) left out, the
same clock as the time after the burst and the frame-time model's windows;
the times shown stay on the capture clock. The note appears only when the
burst changed the verdict (the run would have been stutter by the numbers), so
a run with one ordinary hitch gets no note.

**Hitches at separate times** (rules 2026.12.3). Two or more hitches that do
not all fall within one 60 s span are stutter however few there are for the
length of the run, and the finding says so with their times. Why: the owner
labelled a run with two hitches of about 300 ms, two minutes apart, at a
steady 180 FPS otherwise, stutter ("it was noticeable"); by spikes a minute
(1.1) and 1% low (121 of 180 FPS) it passed. A single hitch, or hitches within
one burst, still go by the rate and the one-burst rule above. The frame-time
model already called that run stutter (flagged windows more than 60 s apart).
Chosen with the eight real cases in view: agreement with the labels, not a
test.

**Only a launcher or Windows drew** (rules 2026.12.5, 2026-12-10). When the
program whose frames are kept is a game launcher, the console or part of
Windows (`NEVER_THE_GAME` in `presentmon.py`), the frame-time checks are
skipped and a note says so. Why: collector 1.0.1 kept Rockstar's launcher
helper (SocialClubHelper.exe) on the owner's PC on 2026-12-07 and named it as
the target in the manifest; the analyzer took that as a program chosen by
hand and reported "Stutter: 1% low is 11 FPS against 239 FPS average" for the
launcher. Collectors from 1.0.3 do not pick launchers. Found by running the
dashboard against the owner's uploaded runs.

## Severity

- **Critical** - hardware is failing, data is at risk, or the PC is unstable.
- **Warning** - a real problem that hurts performance or reliability.
- **Info** - worth knowing; often explains the numbers rather than a fault
  (a GPU-limited game is normal).

Within a severity, causes are listed before symptoms: an overheating CPU is
the headline, the stutter it causes comes after it. A laptop battery wearing
out comes after heat: it is not a power supply fault and explains nothing else
the run measured. Disk errors only on a USB
drive or memory card, or only on a drive that is not connected now, come
after what the capture measured: they do not explain how the PC itself runs.
The disk error finding says a game may have frozen only when an error was
logged during the capture; otherwise it says how many days old the newest
error is.

## Thresholds

Every number is in one place: `Thresholds` in `workers/pcdoctor_analysis/model.py`.
They are **starting values** from common technician practice and component
limits - not measured optimums. Phase 2 tunes them against real labeled
captures, recording the score before and after each change.

| Threshold | Value | Reasoning |
|---|---|---|
| Frame spike | more than 2x the median of the previous 30 frames, and at least 8 ms longer | Relative to recent frames, so a slow scene is not a "spike"; the 8 ms floor ignores wobble nobody can feel at high FPS |
| Hitch | a spike of 100 ms or more | Clearly felt as a freeze |
| Stutter warning | 4+ spikes a minute, or 1% low under 45% of the average | Judged without the long gaps below |
| Long gap | a frame of more than 1 second | Usually an alt-tab, loading screen or pause menu, but can be a real freeze; reported with count, total, longest and times, never counted into the 1% low |
| Frames stopped early | last frame 15+ seconds before the capture ended (or first frame 15+ seconds after it began) | The game was closed or in the background; said in the finding text, and "you switched away" when the foreground record shows another window |
| Composed frames | 80%+ of the frames with a known PresentMode are "Composed: ..." | "Hardware Composed: Independent Flip" (a multiplane overlay) does not count; "Other" and empty values are left out |
| GPU-limited | median GPU load 95%+ | Not judged in a CPU load test or power test from the monitor: there is no game, and a power test loads the graphics card on purpose |
| CPU-limited | median GPU load under 85% while the busiest core is 85%+ | The GPU is waiting. Not judged in a load test from the monitor, which leaves the graphics card idle on purpose (nor is the run called an idle capture) |
| CPU hot | held 90 °C+ for 10 seconds in a row, or 85 °C+ for a quarter of the run; critical when held at 100 °C+ (hot and slowing down below that is a warning; the throttling rule reports the slowdown). A peak of 90 °C+ that never lasts 10 seconds is only a note | A single 1-second reading (a boost burst or a sensor blip) is not a cooling fault. Judged on a held time, not a percentile, so a short heat soak in a long capture still counts. Many CPUs throttle at 95-100 °C, and recent Ryzen and high-end Core chips run into the 90s by design, so this is read together with the throttling rule. It says the CPU slows itself down at its limit; it does not talk about shutdowns, which happen well above that |
| CPU throttling | clock 15%+ lower at 90 °C+ than below 85 °C, both under load | Compares the run with itself; idle clock drops are ignored. A clock column where one value covers 90%+ of the readings is a label, not a measurement (on AMD Ryzen, LibreHardwareMonitor's "Cores (Average)" can stay at one P-state value all run), so the Windows performance counter is used instead; with neither, the check says "not checked", never "passed" |
| GPU hot | core 87 °C+ (critical 95 °C+), hot spot 100 °C+ (critical 110 °C+); on an AMD Radeon card the hot spot warns only above 110 °C, critical only with the core at 87 °C+ or the GPU throttling rule firing; on any card, a warning when the hot spot stays more than 25 °C above the core for 10 seconds | AMD has described hot spot readings up to about 110 °C as normal for its Radeon cards. A Ryzen's built-in "Radeon Graphics" next to an NVIDIA card does not count as a Radeon card. A large gap between hot spot and core points at paste or cooler mounting. The title names the reading that tripped the check |
| Drive hot | SSD 70 °C+, hard drive 55 °C+, a drive of unreported type 70 °C+ | The advice follows the drive: M.2 heatsink for NVMe, airflow for a SATA SSD, enclosure airflow for a drive Windows reports as "Unspecified" (common in USB enclosures) |
| SSD worn | 80%+ of rated life used (critical 95%+) | |
| Low space | under 10% free, or under 15 GB on the Windows drive; a drive other than Windows' under 10% free but with 50 GB+ left is info only | Only an SSD (found through the volume's disk number) gets the "a nearly full SSD gets slower" sentence and the 15-20% advice |
| RAM / VRAM full | 95% / 97%+ for the worst 5% of the run | A single momentary peak does not count |
| Firmware speed limit | warning when one processor was held back 600+ seconds in total over the event window (from "for N seconds" in each Kernel-Processor-Power 37 message), or the capture measured the busy CPU under 90% of its rated speed (median); otherwise info | Short limits are logged on healthy PCs too. Seconds are added up per processor, because Windows can log one event per processor for the same limit |
| Unexpected shutdowns | any is a warning; 3+ in 30 days is critical | |
| Slow refresh rate | a higher rate is offered that is 1.2x+ and 20 Hz+ above the current one | So 59 vs 60 Hz (the same mode) never fires. If Windows offers no higher rate but the screen's own list does, the finding points at the cable or port |
| Long time since a restart | 7+ days (info only) | Fast Startup keeps Windows running across Shut down, so only Restart resets it |
| Many startup programs | 15+ on at sign-in, not counting Windows' own (info only) | A clean Windows 11 PC with its drivers' helpers has well under 10; a PC slow to start usually has 20 or more. Services are counted in the text, not toward the 15, since most are drivers' and security software's |
| Battery worn | 40%+ of design capacity lost is a warning, 30%+ a note | Shops usually replace a battery below about 60-70% of design |
| Battery wearing fast | 3+ points of design capacity lost per 30 days, over at least 28 days of history; the latest figure is the median of the last three periods | Typical wear in normal use is well under 2 points a month; the median keeps one odd gauge reading from making or hiding a trend |
| Battery cycles | 500+ (info only, and only while the battery is under 30% worn) | Many laptop batteries are rated for about 500 cycles to 80% of design; the real rating is on the maker's spec sheet |
| Battery gauge jump | full charge up 5+ points of design between two periods with the same design capacity (info only) | Capacity only goes down; a rise is the gauge recalibrating |
| Short run time | under 2.5 hours on a full charge, screen on, with the battery at 80%+ of design (info only) | Windows' estimate follows recent use, so it is a hint, not a measurement |
| Old graphics driver | 18+ months (info only) | Windows' own built-in drivers are skipped: they are all dated 2006-06-21 |

## Adding a rule

1. Write a function in the right file under `rules/`, decorated with `@rule(...)`.
   Return `None` for "no data", `[]` for "fine", or a list of `Finding`s.
2. Write the summary for a person: what was seen, what it means, in plain
   words. Put the numbers in `evidence` and the steps in `next_checks`.
3. Add tests in `workers/tests/test_rules.py`: it fires on the fault, stays
   quiet just under the line, and returns `None` without its data.
4. Bump `RULES_VERSION` in `pcdoctor_analysis/__init__.py`. Stored runs then
   show "analysed with older rules" and can be re-analysed in one click.
