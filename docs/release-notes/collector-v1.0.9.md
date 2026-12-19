# Collector v1.0.9 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.8

From the first full bench workup on a real PC (Ryzen 9800X3D, 32 GB DDR5,
2026-12-18):

- The memory test runs for a set time in whole passes: Quick at least
  3 minutes, Standard at least 15 minutes and three passes (see below).
- The Full bench workup dialog's estimates come from that run's timings with
  a margin: about 17 minutes for every step, where it said about 32 and the
  run took 9.5. The time limits stay generous.
- Startup programs name the file's own company before its signer. Realtek's
  and AMD's helpers in the driver store are signed by Microsoft's hardware
  compatibility signer and showed "Microsoft Corporation". A file that
  claims to be Microsoft's but is validly signed by someone else still shows
  the signer.

Fixes from an independent review of 1.0.8 (2026-12-15).

- Event messages keep no file names. A file-system corruption event (Ntfs
  55) can name the damaged file, for example
  `"\Users\John\Documents\Tax 2025.pdf"`, without a drive letter or as
  `\Device\HarddiskVolume3\...`, which the scrub missed: it removed only user
  folders that start with a drive letter. Now every file or folder path in
  text taken from Windows becomes `<path>` (quoted or not, UNC and `\\?\`
  paths too), and the rest of the message stays. Disk and device names such
  as `\Device\Harddisk1\DR1`, which the diagnosis reads the disk number
  from, drive roots, volume names and System32 paths are kept.
- As administrator, PowerShell modules load only from Windows' own folder
  and Program Files. Before, the first place Windows PowerShell looked was
  the user's `Documents\WindowsPowerShell\Modules`, so a module put there by
  a program running without administrator rights, named like one the
  collector uses, could have loaded into the elevated collector. The usual
  module path is put back before the script ends.
- Sending a run to an https dashboard works on Windows PowerShell 5.1
  without the PC's strong-crypto setting: the upload now offers TLS 1.2 (and
  TLS 1.3 on Windows 11 and Server 2022). Before, it could offer only SSL 3
  and TLS 1.0, which servers refuse.
- The signature check on programs run as administrator (PresentMon,
  nvidia-smi, the PawnIO installer) compares the certificate's CN and O
  fields exactly, with case. Before, a pattern over the whole subject could
  also match inside another quoted field, such as
  `O="Foo, CN=Intel Corporation"`.
- Not in the collector zip, the PC Doctor window of the portable dashboard:
  Quit and the switch to the local network no longer fail when the server
  process has already ended.

## New: checks before a repair

The quick check and the capture now read what a technician must know before
touching the PC, and the run page shows it at the top under "Before you
start": BitLocker or device encryption per fixed drive (get the recovery key
before a BIOS update or a motherboard, TPM or drive change), the TPM, UEFI
or legacy BIOS and Secure Boot, Windows activation, System Restore and its
newest restore point, and free space on the Windows drive. The console says
straight away when a drive is encrypted or Windows is not activated. Without
administrator rights some of it falls back to what a normal user can read
(restore points and TPM readiness are then not read). No recovery key,
product key or volume ID is read or kept. Three new checks:
`safety.bitlocker_on` (a note), `safety.windows_not_activated` (a warning; a
grace period is a note) and `safety.no_restore_point` (a note).

## New: a memory test

- `MemoryTest.cmd` (and the Memory test button in the PC Doctor window)
  tests the RAM from inside Windows: it takes the free memory beyond a
  reserve (1 GB or 15% of the RAM, whichever is larger), runs solid,
  checkerboard, walking ones and zeros, own address, moving inversions and
  seeded random patterns over it on every CPU thread, and reads them back.
  Quick runs whole passes for at least 3 minutes, Standard for at least 15
  minutes and three passes, or it runs until you stop it (one pass took
  9.5 seconds over 14.1 GB on a DDR5 desktop, so a one-pass Quick test was
  too short to be good evidence). The record says how long it had to run
  (`min_seconds`); a clean run shorter than 3 minutes is called some
  evidence, not good evidence. It gives
  memory back if other programs need it. The test is C# compiled when it
  starts; nothing is downloaded.
- The result is a run with a new `memory_test` field in `manifest.json` and
  the usual `specs.json`; the new rule `memory.test_errors` reports errors as
  critical with the steps to find the stick, and a clean run as a note with
  its limits (a test inside Windows cannot reach the memory Windows uses).
- "Windows memory test at next restart" opens Windows Memory Diagnostic and
  explains its two buttons; the next check reads its result from the event
  log.
- Not yet run on a real PC.
New in 1.0.9 (2026-12-15): more from the event log, only when asked for.

- `-AllEvents` adds `events_all.json` to the run: every critical, error and
  warning event from the System, Application and Setup logs in the event
  window (at most 2,000, newest first), each message scrubbed like other
  event text and cut to 600 characters. The dashboard shows them in a new
  "Event log" section on the run page, with filters, counts per source and
  id, a plain line for the events PC Doctor knows, and a mark on the ones
  the diagnosis used. It is uploaded with the run; off unless asked for.
- `-ExportEventLogs` saves the System, Application and Setup logs as
  `.evtx` files for Event Viewer, the last `-EventDays` days or with
  `-WholeEventLogs` the whole logs, in a new `PCDoctor-eventlogs-...` folder
  next to the run, which opens afterwards. `-EventLogsOnly` does only that,
  with no run. The files hold user names and program paths: they stay on
  the PC, are never put in the zip and never uploaded. The Security log is
  not saved.
- Not in the collector zip, the PC Doctor window of the portable dashboard
  has a "Save event logs" button that runs the collector with
  `-EventLogsOnly` (asks for the last 30 days or the whole logs first).

## New: a disk speed and health test

- `DiskTest.cmd` (`Test-PCDoctorDisk.ps1`) tests one drive: it writes a
  new test file of its own (1 GB by default) in a new folder at the root of
  the drive, past Windows' file cache, and times sequential reads and writes
  (1 MiB) and random 4 KiB reads and writes at queue depth 1 and 32, giving
  MB/s, IOPS and latency (median and 99th percentile). Every block read is
  checked against what was written. The file is deleted on every exit,
  even if the window is closed; existing files are never opened. It needs
  three times the file plus 5 GB free.
- The same run holds that drive's health (wear, temperature, error
  counters, hours) and every disk's `disks.json`, as a check does. New
  `disk_test` field in `manifest.json`; new rules `storage.slow_disk` (far
  below what an NVMe SSD, SATA SSD or hard disk should do) and
  `storage.disk_test_errors` (wrong data read back, or a hardware error).
- Not in the collector zip, the PC Doctor window of the portable dashboard
  has a Disk test button (asks for the drive and 1 GB or 4 GB). Not yet run
  on a real PC.

- The disk test reads the tested drive's BitLocker state before and after
  the timed tests (`bitlocker_start` and `bitlocker_end` in `disk_test`;
  never a key or a volume ID). While BitLocker is encrypting or decrypting
  the drive, the console warns that the speeds will be low, and the
  diagnosis calls the result not a fair measure instead of a slow drive.
  Found on a real laptop whose healthy NVMe drive measured 253 MB/s while
  BitLocker decrypted it in the background.

## Diagnosis changes from a real thin laptop

- RAM soldered to the board (LPDDR, or a slot named "on board") is no
  longer called slow because it runs below the chips' rating, and no laptop
  is told to turn on XMP. Laptop memory runs at the speed the laptop maker
  set.
- Firmware speed limits (Kernel-Processor-Power 37) on a laptop are a note
  about routine power management on battery, unless the same run measured
  a slow busy CPU or thermal throttling. Desktops are unchanged.
- The BitLocker note says "decrypting C: (36% still encrypted)" while
  BitLocker is decrypting, instead of only "suspended".

## New: a network test

- `NetworkTest.cmd` (no administrator rights needed) runs
  `Test-PCDoctorNetwork.ps1` for "my internet is slow" and "the Wi-Fi drops"
  jobs: for 2, 10 or 30 minutes (or `-Seconds`) it pings the router and
  1.1.1.1 and 8.8.8.8 once a second each, times 5 DNS lookups, and reads the
  adapter (Wi-Fi or Ethernet, link speed, driver) and the Wi-Fi signal, band,
  channel and radio type from netsh. Nothing is downloaded.
- The result is a run with `mode` `network_test` and a new `network_test`
  field: per target the pings sent and lost, min/median/95th
  percentile/max, jitter and runs of lost pings. No SSID, BSSID, MAC or IP
  address is recorded. Four new rules (`network.packet_loss`,
  `network.high_latency`, `network.weak_wifi`,
  `network.old_adapter_driver`) tell a local problem (router lost pings too)
  from the line or ISP; the run page shows a "Network test" table.
- Not in the collector zip, the PC Doctor window has a Network test button
  (2, 10 or 30 minutes). Not yet run on a real PC.

## New: a live monitor and a CPU load test

- A live monitor, `Watch-PCDoctor.ps1`: this PC's temperatures, loads,
  clocks and power once a second in its window and, with `-LiveUrl`, on the
  dashboard's live page (the named readings every second, the full sensor
  list every 2 seconds). The portable dashboard's PC Doctor window starts it
  with **Monitor this PC**. The temperature driver is handled as in a
  capture, and also removed when the window is closed.
- A CPU load test in the monitor (**CPU load test** in the PC Doctor window,
  or L in the monitor): every CPU thread at full load for 1 to 30 minutes,
  every result checked against a known answer. It is saved as a run (mode
  `stress`) with the score and the error count (`stress_test` in
  `manifest.json`), uploaded by the PC Doctor window and diagnosed: heat and
  throttling as for a capture, and calculation errors as critical
  (`cpu.stress_errors`, rules 2026.12.17). A power test (P) is the same
  while the browser runs its graphics load test, with the CPU and GPU power
  peaks recorded.
- The CPU load test is much heavier (load test version 2, 2026-12-19). The
  first version ran one chain of square roots and divisions, each step
  waiting for the last: on a Ryzen 7 9800X3D the CPU drew 84 W and stayed
  at 54 C, so a weak cooler or an unstable undervolt would pass. Now each
  thread turns 1024 pairs of numbers with multiply and add and mixes 2048
  integers, all in 16 KB so it stays in the core's cache, with vector
  instructions where the PC has them: `Vector<T>` (8 numbers per instruction
  with AVX2) in PowerShell 7, or on Windows PowerShell 5.1 when another
  program installed System.Numerics.Vectors 4.1; otherwise Vector4 (SSE, 4
  numbers); plain code as the last choice. A vector kernel is used only
  when it gets exactly the plain code's answer. Each result is still
  checked bit for bit. `stress_test` gains `load_version` (2), `load` and
  `load_lanes`; the Monitor page shows the score as v2, and the diagnosis
  names the version next to the score. Scores are not comparable with the
  first version. PowerShell 7 also built the load test without the JIT
  optimizer (debug mode); it is now built optimized. Not yet measured on a
  real PC: only a run on the 9800X3D will show how much more power and heat
  it gives.
- The temperature reader also writes each sensor's part name and type (for
  the monitor's sensor list); captures ignore them.
- Not proven on real hardware yet: the monitor, the load test and the
  driver removal on a closed window were written without a Windows PC to
  hand; CI runs the unit tests, a 30-second load test and the PC Doctor
  window's own check on GitHub's Windows runner.
- A capture started while the monitor uses the temperature driver leaves the
  driver alone and reads without it, instead of removing it as a leftover.
