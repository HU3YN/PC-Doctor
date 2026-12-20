# Run format (version 1)

A run is one folder written by the collector, zipped for upload. Every file is
plain text and every file is optional: the analyzer uses what is there and
says what it could not check.

| File | Contents |
|---|---|
| `manifest.json` | What was collected, when, how. `schema_version`, `run_id`, `collector` (name, version), `started_at` / `finished_at` (UTC, ISO 8601), `mode` (`quick`, `capture`, `memory_test` for a memory test run, `disk_test` for a disk test run, `network_test` for a network test run, or `stress` for a CPU load test from the monitor, from 1.0.9), `label`, `capture`, `event_window_days`, `is_admin`, `warnings` |
| `specs.json` | `os`, `system` (manufacturer, model, `type`: desktop / laptop / server), `cpu[]`, `gpu[]`, `memory` (`total_bytes`, `slots_total`, `modules[]`: `slot`, `capacity_bytes`, `speed_mhz`, `configured_speed_mhz`, `manufacturer`, `part_number`, `type`, `form_factor`, `bank`), `motherboard`, `bios`, `power_plan`, `power_plan_guid`, `battery`, `device_problems` (from 1.0.7: `name`, kept only for hardware classes, `class`, `problem_code`; `null` when Windows could not list them), `page_file` (from 1.0.7: `automatic`, `files`, `total_mb`; no paths), `restart_pending` (from 1.0.8: `true` when Windows waits for a restart to finish updates, `null` when unreadable), `safety` (from 1.0.9, quick check and capture only: what to know before a repair, see below), `battery_report` (from 1.0.9, laptops only: Windows' own battery report, see below), `startup` (from 1.0.9: what starts with Windows and the busiest programs, see below) |
| `events.json` | `window_days`, `collected_at`, `events[]` (`time`, `provider`, `id`, `level`, `log`, `message`, `data`), `errors[]` |
| `events_all.json` | Optional, only with `-AllEvents` (from collector 1.0.9). `window_days`, `collected_at`, `logs`, `levels`, `max_events`, `truncated`, `events[]` (`time`, `log`, `provider`, `id`, `level`, `message`), `errors[]` |
| `disks.json` | `physical_disks[]` (`name`, `media_type`, `bus_type`, `health_status`, `operational_status`, `size_bytes`, `firmware`, `reliability`, `number`) and `volumes[]` (`drive_letter`, `file_system`, `size_bytes`, `free_bytes`, `health_status`, `is_system`, `disk_number`: the `number` of the disk holding it, from 1.0.7) |
| `presentmon.csv` | PresentMon's own output, filtered to one program. Any PresentMon header style is accepted (see `workers/pcdoctor_analysis/presentmon.py`) |
| `sensors.csv` | One row per sample: `elapsed_s` then the fixed columns below. An empty cell means "no reading" |
| `sensors_raw.json` | One snapshot of LibreHardwareMonitor's sensor names, for debugging the mapping on unusual hardware |
| `collector.log` | What the collector did and any warnings |

`capture` in the manifest: `requested_seconds`, `actual_seconds`,
`target_process`, `presentmon` (`used`, `version`, `exit_code`, `frames`,
`other_processes_removed`), `sensors` (`source`, `interval_seconds`, `samples`).
`sensors.source` is `librehardwaremonitor`, `librehardwaremonitorlib` (read through the temporary driver, since 2026-11-24), `windows+nvidia-smi` or `windows`.

## Optional fields added later

Runs written before these fields existed are still valid: a missing field
means the same as `null`.

- `disks.json` `physical_disks[].number` (added 2026-11-15): the Windows disk
  number as an integer (from `Get-PhysicalDisk`'s `DeviceId`), the "Disk 3"
  that disk events name. `null` if Windows gave none. A disk event naming a
  number that no listed disk has is a drive that is not plugged in now (or one
  Windows does not list as a physical disk).
- `specs.json` `memory.modules[].bank` (added 2026-11-15): the module's
  `BankLabel` from Windows, trimmed, at most 40 characters, `null` if empty.
  On some boards every module has the same `slot` (e.g. `DIMM 1`) and only
  `bank` tells the channels apart (e.g. `P0 CHANNEL A` / `P0 CHANNEL B`).
- `manifest.json` `capture.load_at_start` (added 2026-11-17): what the
  collector saw just before the capture began - `busy` (`true`, `false`, or
  `null` when the PC gave no load reading), `gpu_load_pct` and `cpu_load_pct`
  (medians of three readings) and `waited_seconds` (how long it waited for a
  game or stress test to start). "Busy" is a GPU at 30% or more, a CPU at
  50% or more, or a program drawing with the GPU. `drawing_process` (added
  2026-11-29) is about the busiest program, other than the Windows shell, the
  console and game launchers, using the GPU's 3D engine at 1% or more in most
  of the three readings: its name when it is the program that was captured
  (e.g. `GTA5.exe`), `another program` when it is not, or `null`;
  `drawing_3d_pct` is its 3D use in percent, or `null`. No other program's
  name is stored here. `game_in_front` (added 2026-12-08, collector 1.0.3):
  `true` when the drawing program owned the window in front in most of the
  readings, `false` when it did not (the capture then waits, unless the CPU is
  busy with a quiet GPU, a stress test, from 1.0.5), `null` when nothing was
  drawing or the window in front could not be told. Older runs lack the field.
- `manifest.json` `capture.presentmon.gpu_busy_seconds` and
  `capture.presentmon.other_programs` (added 2026-12-02, collector 1.0.1):
  the kept program's GPU time in seconds (the sum of PresentMon's
  `MsGPUBusy`, `null` if none was recorded), and one entry per program whose
  rows were removed, at most 20, most GPU time first: `name` (the program
  file, e.g. `chrome.exe`, at most 64 characters, passed through the same
  scrubber as event text), `frames` and `gpu_busy_seconds` (or `null`). The
  kept program is the one
  with the most GPU time, not the most frames (a capped game draws fewer
  frames than a browser on a 360 Hz screen).
- `manifest.json` `capture.presentmon.picked_by` and
  `capture.presentmon.more_frames_elsewhere` (added 2026-12-08, collector
  1.0.2): how the kept program was chosen - `named` (`-Process`), `gpu_time`
  or `frames` (no GPU time was recorded) - and, when a program that could
  have been chosen (never a Windows shell process) drew more frames than the
  kept one, its `name` and `frames`; otherwise `null`.
- `manifest.json` `capture.temperature_driver` (added 2026-11-24): present
  when the collector considered the temperature driver (PawnIO). `name`
  (`PawnIO`), `version`, `already_installed` (it was on the PC before the
  capture; then it is used and left alone), `asked` (the collector asked "Install
  it for this capture?"), `installed_by_collector` and `removed` (`true` once
  the collector removed it and checked nothing was left; `null` if it did not
  install it), and `files_fetched` (added 2026-11-29: `true` when a copy
  without the files - from git - fetched them after the yes, through
  Get-TemperatureTools.ps1). `capture.sensors.source` is
  `librehardwaremonitorlib` when the sensors were read this way.
- `specs.json` `displays` (added 2026-11-24): a list with one entry per screen
  attached to the desktop: `adapter`, `resolution` (e.g. `2560x1440`),
  `refresh_hz` (the current rate as an integer, the way Windows gives it - 59
  means about 60), `max_refresh_hz_at_resolution` (the highest rate Windows or
  the driver offers at the current resolution, or `null`), `max_refresh_hz`
  (the highest at any resolution, or `null`), `monitor` (the model name from
  the screen's EDID, or `null`) and `monitor_max_refresh_hz` (the highest rate
  in the mode list Windows reads from the screen through WMI
  (`WmiMonitorListedSupportedSourceModes`), or `null`). That list is often
  incomplete: it can miss the high refresh modes, which live in the EDID's
  extension blocks. Since Windows only offers modes the screen accepts, a
  listed maximum below `max_refresh_hz` or `max_refresh_hz_at_resolution` means
  the list is incomplete, and the collector records `null` instead (since
  2026-12-01; older runs can hold such a low number, and the analyzer and the
  web page ignore it). A value equal to or above what Windows offers is kept:
  above it, it suggests the cable or port is the limit. A `null` proves
  nothing. `gpu[].refresh_hz` stays as it was.
- `specs.json` `device_problems` (added 2026-12-13, collector 1.0.7): one
  entry per device Device Manager shows with a problem, at most 50: `name`
  (kept only for hardware classes), `class` and `problem_code` (Windows'
  `ConfigManagerErrorCode`, e.g. 28 for no driver). An empty list means none;
  `null` means Windows could not list them.
- `specs.json` `page_file` (added 2026-12-13, collector 1.0.7): `automatic`
  (Windows manages the size), `files` (how many page files are in use) and
  `total_mb`. No paths.
- `disks.json` `volumes[].disk_number` (added 2026-12-13, collector 1.0.7):
  the `number` of the physical disk that holds the drive letter, or `null`.
- `events_all.json` (added 2026-12-15, collector 1.0.9): a whole optional
  file, written only when the collector is run with `-AllEvents`. Every
  Critical, Error and Warning event from the System, Application and Setup
  logs in the event window (never the Security log), newest first, at most
  2,000 events and 2.5 MB of compact JSON (`truncated` is `true` when more
  were found). Each event has `time`, `log`, `provider`, `id`, `level` and
  `message`; the message is passed through the same scrubber as event text
  (paths become `<path>`, the computer and user name are replaced) and cut to
  600 characters. No event data fields. `errors` lists logs that could not be
  read. The analyzer reads it with its own 3 MB limit and the rules do not use
  it: it is shown on the run page's "Event log" (`GET /api/runs/{id}/events`).
  The `.evtx` files of `-ExportEventLogs` are never part of a run.
- `specs.json` `restart_pending` (added 2026-12-14, collector 1.0.8): `true`
  when Windows waits for a restart to finish installing updates, `false` when
  not, `null` when the registry could not be read.
- `specs.json` `safety` (added 2026-12-16, collector 1.0.9): written by
  `Collect-PCDoctor.ps1` (quick check and capture), not by the load, disk,
  memory or network tests. Each part is read on its own and is `null` when it
  could not be read; without administrator rights some parts fall back to
  what a normal user can read. Fields: `elevated` (the collector ran as
  administrator); `bitlocker` (`source`: `wmi` from Win32_EncryptableVolume
  as administrator, or `shell` from Explorer's "BitLocker protection"
  property; `drives`: at most 26 fixed drives, removable ones left out, each
  `drive` (`C:`), `system` (holds Windows), `encrypted`, `protection` (`on`,
  `off`, `suspended`: encrypted with the key in the clear until resumed,
  `locked`), `conversion` (`encrypted`, `decrypted`, `encrypting`,
  `decrypting`, `encryption_paused`, `decryption_paused`) and
  `percent_encrypted` (WMI only); an unknown value is `null`, never `off`);
  `tpm` (`present`, `ready`: on, activated and owned, `null` without
  administrator rights, `version`: `2.0` or `1.2`, `source`: `wmi` or
  `devices` for Device Manager); `firmware` (`uefi` or `legacy`, from
  GetFirmwareType); `secure_boot` (Windows' `UEFISecureBootEnabled` flag;
  `false` on legacy BIOS); `activation` (`status`: `licensed`, `unlicensed`,
  `grace`, `notification`, `non_genuine`, or `null`; `license_status`, the
  number behind it; `grace_days`, only in a grace period; `edition`, the
  registry's `EditionID` such as `Professional` or `Core`); `system_restore`
  (`enabled`, from Windows' `RPSessionInterval` flag, on when system
  protection is on for at least one drive, `false` when turned off by policy;
  `points_read`, whether the restore points could be listed, which needs
  administrator rights; `restore_points`, how many; `newest_restore_point`
  (UTC) and `newest_age_days`); `system_drive` (`drive`, `free_bytes`,
  `size_bytes` of the Windows drive). Never collected: BitLocker recovery
  keys or their IDs, volume IDs, product keys or any part of one, restore
  point descriptions, the account that signs in. The API passes these field
  by field to the run page (`capture_facts.safety`), with every value checked
  for type and for the words above; anything else becomes `null`.
- `specs.json` `battery_report` (added 2026-12-16, collector 1.0.9): only on
  a PC with a battery (WMI `BatteryStaticData` or `Win32_Battery`), where the
  collector loads `PCDoctorBattery.psm1` and runs
  `powercfg /batteryreport /output <file> /xml` from System32. The file goes
  to a new folder (one only Administrators and SYSTEM can open when run as
  administrator, else the user's Temp), is read with DTDs refused, no
  resolver and a 16 MB cap, and is deleted. Missing on desktops and older
  runs; `null` when the report lists no battery. Fields: `source`
  (`powercfg /batteryreport`), `error` (`null`, or why the report could not be
  made or read; the numbers are then `null`), `report_time` (UTC),
  `batteries` (at most 4: `model` (the report's battery name, such as
  `DELL 1VX1H93`), `manufacturer`, `chemistry` (such as `LiP`, `LION`),
  `design_capacity_mwh`, `full_charge_capacity_mwh`, `cycle_count`),
  `design_capacity_mwh` and `full_charge_capacity_mwh` (summed over the
  batteries that have both), `cycle_count` (the highest; `null` when the
  battery reports 0 or none), `chemistry` (the first battery's),
  `capacity_history` (the report's last 12 periods, oldest first: `start`,
  `end` (dates), `design_capacity_mwh`, `full_charge_capacity_mwh`,
  `cycle_count`), `capacity_history_first` (the report's oldest period, when
  it is not among those 12, for the long-term trend), `capacity_history_periods`
  (how many periods the report had), `life_estimate` (the latest period with
  an estimate: `active_seconds_full_charge`, `active_seconds_design`,
  `standby_seconds_full_charge`, `standby_seconds_design`, `period_end`),
  `life_estimate_since_install` (the same fields from the report's estimate
  over all observed use) and `recent_usage` (counts only: `entries`,
  `on_battery`, `on_ac`, `active`, `active_on_battery`, `sleep`, `other`,
  `first_day`, `last_day`). Capacities outside 500 mWh to 500 Wh and
  estimates over 31 days are `null`. Never kept: the battery's serial number
  (read only to mask it if it is part of the name), the computer name and the
  BIOS and system fields the report also holds. Microsoft does not document
  the XML; the collector looks names up ignoring namespace and case, as an
  attribute or a child element. The `power.battery_*` rules read it; the
  run page shows it as "Battery".
- `specs.json` `startup` (added 2026-12-16, collector 1.0.9): every check
  loads `PCDoctorStartup.psm1` and reads what starts with Windows and the
  busiest programs; read-only. Missing on older runs. Fields: `source`,
  `error` (`null`, or which parts could not be read, such as `the scheduled
  tasks could not be read`; the rest is still listed), `items_total` (how many
  items were found), `truncated` (`true` when more than 150 were found; the
  first 150 are kept), `items[]` and `processes`. Each item: `name` (the
  registry value, shortcut, task or service display name; scrubbed like other
  text from Windows, account SIDs replaced by `<sid>`, at most 80
  characters), `source` (`run`, `run_once`, `startup_folder`, `task` or
  `service`), `scope` (`user` for HKCU and the user's Startup folder,
  `machine` otherwise), `enabled` (Task Manager's on/off switch from the
  StartupApproved keys: `true`, `false`, or `null` when unknown; no value
  there means on; a scheduled task is off when the task is disabled;
  services are always `true`), `file` (the program's file name only, such as
  `OneDrive.exe`; for `rundll32` and `regsvr32` the DLL they run), `folder`
  (the kind of folder it is in: `temp`, `windows`, `program_files`,
  `programdata`, `appdata`, `user_folder`, `other`, or `unknown` when the
  command gives no folder; worked out on the PC from the full path, which is
  not kept), `found` (`false` when the file is not there, `null` when it
  could not be looked at), `publisher` (the file's CompanyName, else the
  signer's organisation; the signer when the CompanyName claims Microsoft
  and a valid signer is someone else; at most 64 characters; before
  2026-12-19 the signer came first, so drivers' helper programs signed by
  Microsoft's hardware compatibility signer showed Microsoft), `signature` (`valid`, `none`,
  `invalid` for a hash mismatch or untrusted signer, or `null` when not
  checked: at most 80 checks per run, and Microsoft's files in the Windows
  folder are not checked) and `microsoft` (the publisher is Microsoft). The
  Run and RunOnce keys read are `Software\Microsoft\Windows\CurrentVersion\Run`
  and `...\RunOnce` in HKLM (also under `WOW6432Node`) and HKCU; scheduled
  tasks are those outside `\Microsoft\` with an enabled logon or boot trigger;
  services are those set to Automatic and running, other than svchost-hosted
  ones and those whose program's publisher is Microsoft. `processes`:
  `sample_seconds` (the time between the two readings, about 1),
  `logical_processors`, `process_count` (processes seen, Idle and PC Doctor's
  own left out) and `top[]` (the 10 busiest by CPU and the 10 by memory, each
  program once, busiest first: `name` (the process name, such as `chrome`),
  `instances` (copies running), `cpu_pct` (the share of the whole CPU between
  the readings, `null` when Windows does not give a protected process's
  times) and `memory_mb` (working set, all copies added)). The processes are
  read first, before the rest of the startup reading. The `os.*` startup
  rules read it; the run page shows it as "Startup programs".
- `manifest.json` `capture.foreground` (added 2026-11-30): counts for the
  `game_foreground` column of `sensors.csv`: `samples_known` (cells that are
  `0` or `1`) and `samples_game_foreground` (cells that are `1`). The game is
  matched by the process IDs in PresentMon's kept rows, or by its name when
  there are none; no name of another program is stored.
- `manifest.json` `memory_test` (added 2026-12-16, collector 1.0.9): the
  result of the memory test (`collector/Test-PCDoctorMemory.ps1`). Such a run
  has `mode` `memory_test`, a `specs.json` (for the RAM modules) and no
  events, disks or capture. `null` when the test could not be prepared (the
  reason is in `warnings`). Fields: `duration` (`quick`, `standard` or
  `until_stopped`), `passes_planned` (the fewest whole passes: 1, 3, or
  `null` for until stopped), `min_seconds` (from 2026-12-19: the shortest
  time the test runs, in whole passes: 180 for quick, 900 for standard,
  `null` for until stopped or in older runs, which ran exactly
  `passes_planned` passes), `passes_completed`, `finished` (every planned
  pass ran and, when `min_seconds` is set, at least that long), `stop_reason`
  (`null`, `stopped` by the person, `low_memory` when other programs needed
  the memory, `error`), `patterns` (the pattern names, in the order they
  run), `bytes_tested` (the test area at the start), `bytes_at_end`,
  `bytes_given_back` (released during the test because free memory fell
  under half the reserve), `bytes_total_physical`,
  `bytes_available_at_start`, `bytes_reserved` (kept free: 1 GiB or 15% of
  the RAM, whichever is larger), `pages_locked` (all of the area was locked in
  RAM, so none of it went to the page file), `threads`, `duration_seconds`
  (the test itself, not the allocation), `speed_gb_per_s` (GiB of the test
  area covered per second, summed over every write or read sweep),
  `errors_total` (every failed read is counted), `errors_by_pattern` (pattern
  name to count, every pattern listed), `error_bits` (at most 16 entries,
  most first: `bit` 0-63 of the 64-bit word and `count`), and
  `first_errors` (the first 20 of at most 200 kept by the test: `pass`
  (from 1), `pattern`, `expected` and `read` as `0x` and 16 hex digits,
  `differing_bits` the same way, `bit_numbers`, and `offset`, the byte offset
  inside the test area; never a real address).
- `manifest.json` `disk_test` (added 2026-12-16, collector 1.0.9): the
  result of the disk test (`collector/Test-PCDoctorDisk.ps1`). Such a run
  has `mode` `disk_test`, a `specs.json`, a `disks.json` (every disk's health,
  as in a check) and no events or capture. `null` when the drive could not be
  tested (too little free space, a network or CD drive, the test could not be
  prepared; the reason is in `warnings`). Fields: `drive_letter` (one capital
  letter), `file_bytes` (the test file), `seconds_per_test`, `unbuffered`
  (always `true`: every read and write bypassed Windows' file cache and every
  write went straight to the drive), `media_type`, `bus_type`, `disk_name`,
  `disk_number` (from the disks.json entry of the disk that holds the drive
  letter; `null` when that is not known, as for Storage Spaces or some USB
  drives), `file_system`, `free_bytes_before`, `prepare_seconds` and
  `prepare_mb_per_s` (writing the test file once, front to back, before the
  tests), `prepare_completed`, `results` (one entry per planned test, `null`
  when it did not run: `seq_read`, `seq_write` (1 MiB blocks, one at a time),
  `rand_read_qd1`, `rand_write_qd1` (4 KiB at random 4 KiB-aligned places,
  one at a time), `rand_read_qd32`, `rand_write_qd32` (the same with 32
  threads, one request each; left out with `-NoQueueDepth32`); each has
  `block_bytes`, `queue_depth`, `write`, `random`, `seconds` (how long it
  really ran), `ios`, `bytes`, `mb_per_s` (decimal MB, 1,000,000 bytes, per
  second), `iops`, `latency_median_ms`, `latency_p99_ms` (from bins about
  2.5% wide), `latency_max_ms` and `completed` (ran its whole time)),
  `verify_errors` (4 KiB blocks whose tag read back wrong: every block starts
  with a tag made from its place in the file, and every read checks it),
  `first_verify_error_offset` (byte offset in the test file, or `null`),
  `io_error` (`null`, or `test`, `code` (the Windows error code, 0 when there
  was none) and `message` (scrubbed like event text, at most 300
  characters)), `stop_reason` (`null`, `stopped`, `error`), `cleaned_up`
  (the test folder was removed; the file itself is always deleted by Windows
  when it is closed) and `health` (`null`, or a copy of that disk's
  `health_status`, `temperature_c`, `wear_pct`, `read_errors_uncorrected`,
  `write_errors_uncorrected` and `power_on_hours` from disks.json),
  `bitlocker_start` and `bitlocker_end` (the tested drive's BitLocker state
  read just before and just after the timed tests: `null` when it could not
  be read or the drive is not listed, or `protection`, `conversion` and
  `percent_encrypted` as in `specs.json` `safety.bitlocker`; never a key or a
  volume ID. A drive BitLocker is `encrypting` or `decrypting` is busy
  rewriting itself, so its speeds are not judged). The
  `storage.slow_disk` and `storage.disk_test_errors` rules read it; a field
  of the wrong shape counts as missing. The run page shows it as a table
  (`capture_facts.disk_test` of `GET /api/runs/{id}`, field by field).
- `manifest.json` `network_test` (added 2026-12-16, collector 1.0.9): the
  result of the network test (`collector/Test-PCDoctorNetwork.ps1`). Such a
  run has `mode` `network_test`, usually a `specs.json`, and no events, disks
  or capture. Fields: `requested_seconds`, `seconds` (how long the pings
  really ran), `stopped_early`, `interval_seconds` (1: one ping per target
  per second), `timeout_ms` (1500: a slower reply counts as lost),
  `gateway_found` (whether the PC had a router to ping), and `targets`, a list
  with the router first (`name` `router`, `kind` `gateway`; left out when no
  router was found) and then `1.1.1.1` and `8.8.8.8` (`kind` `internet`).
  Each target has `sent`, `received`, `lost`, `loss_pct`, `min_ms`,
  `median_ms`, `avg_ms`, `p95_ms` (nearest rank), `max_ms`, `jitter_ms` (the
  average change between one reply and the next), `loss_bursts` (runs of
  lost pings in a row), `longest_loss_burst` (in pings, so seconds) and
  `lost_at_seconds` (the first 100 losses, seconds into the test). No IP
  address of the router or the PC is recorded. `dns`: `name` (the name
  looked up, `www.msftconnecttest.com`), `server` (`router` when the PC's DNS
  server is the router, `other`, or `null` when there was none; never its
  address), `lookups`, `failed`, `times_ms` (one per lookup, `null` for a
  failed one), `min_ms`, `median_ms`, `max_ms`; the lookups go straight to the
  DNS server over UDP, so Windows' cache does not answer them. `adapter`:
  `kind` (`wifi`, `ethernet` or `other`), `description` (the adapter model,
  as Windows names it), `link_speed_mbps` (the negotiated speed; for Wi-Fi the
  current rate), `driver_version`, `driver_date` (`yyyy-MM-dd`),
  `driver_provider`, `virtual`. No connection name, MAC address or IP
  address. `wifi` (`null` unless the adapter is Wi-Fi): `read`,
  `not_read_reason` (`location_off`, `service_off`, `no_interface` or
  `not_read`), `language` (`english`, or `other` when Windows is in another
  language: then only the signal and `roams` are read), `samples` (netsh is
  read every 10 seconds and at the end), `samples_not_connected`,
  `signal_pct` (the last reading), `signal_pct_min`, `signal_pct_avg`,
  `rssi_dbm`, `rssi_dbm_min`, `rssi_dbm_avg` (newer Windows only), `band`
  (`2.4 GHz`, `5 GHz` or `6 GHz`), `band_from` (`netsh`, or `channel` when
  older Windows gave only the channel), `channel`, `radio_type` (for example
  `802.11ax`), `receive_rate_mbps`, `transmit_rate_mbps`, and `roams` (how
  often the access point changed during the test). The network's name
  (SSID), the access point's address (BSSID) and the profile name are never
  recorded; the BSSID is only compared in memory to count `roams`. The four
  `network.*` rules read it; every other rule ignores it.
- `manifest.json` `capture.overhead` (added 2026-11-24): what the collector
  itself cost during the capture. `seconds` (the capture's actual length),
  `logical_processors`, then `collector`, `presentmon` and `temperature_reader`
  (each `null` when that process was not running), each with `cpu_seconds`,
  `avg_core_pct` (average % of one core), `avg_total_pct` (average % of the
  whole CPU) and `peak_working_set_mb` (`null` if unreadable); and
  `total_avg_total_pct`, the three `avg_total_pct` added up.

- `manifest.json` `stress_test` (added 2026-12-16, collector 1.0.9): the
  CPU load test or power test run from the monitor (`collector/Watch-PCDoctor.ps1`;
  `mode` is then `stress`, there is no `presentmon.csv`, and `sensors.csv`
  covers the test from its start). `kind` (`cpu` or `power`; a power test is
  the same CPU load with the browser's graphics load test running at the
  same time), `requested_seconds`, `seconds` (how long it really ran),
  `stopped_early` (`true` when the technician stopped it before the end),
  `threads` (one per logical processor), `work_units` (units finished, all
  threads), `units_per_second` (the score: work units per second, all
  threads) and `units_per_second_per_thread` (a list, one per thread),
  `errors` (results that differed from the known answer, all threads),
  `errors_per_thread` (a list), `first_error_seconds` (seconds into the test,
  or `null`), `check` (what each unit computes, in words), and
  `peak_cpu_power_w` / `peak_gpu_power_w` (the highest `cpu_power_w` and
  `gpu_power_w` in `sensors.csv` during the test, or `null` without a
  reading), `load_version` (the load test's version: missing in runs of
  version 1; 2 from 2026-12-19), `load` (the kernel that ran: `vector` for
  `Vector<T>`, AVX2 on most PCs, on Windows PowerShell 5.1 from collector
  1.0.10 with the bundled `tools/lhm/System.Numerics.Vectors.dll`;
  `vector4` for SSE, 4 numbers per instruction; `scalar` for plain code;
  from version 2) and `load_lanes`
  (numbers per instruction: 8 with AVX2, 4, or 1). A work unit is a fixed
  floating-point and integer sequence whose answer is worked out once when
  the test starts and compared bit for bit after every unit. Version 1 was
  one chain of square roots and divisions that kept the CPU waiting (a
  Ryzen 7 9800X3D drew 84 W under it); version 2 turns 1024 pairs of
  numbers and mixes 2048 integers, 1024 passes per unit, in 16 KB per
  thread, so every floating-point unit stays busy. Every kernel computes
  the same numbers, and a vector kernel is used only when its answer equals
  the scalar kernel's. The score depends on the load test version, the
  kernel and the PowerShell it ran in, so compare scores only between runs
  with the same `load_version` and `load`. The `cpu.stress_errors` rule
  reads it (and names the version next to the score); every other rule ignores
  it, and a field of the wrong shape counts as missing. In a stress run
  `capture.temperature_driver.removed` is `null`: the driver is still in use
  when the run is saved, and the monitor removes it when it stops.

## Progress file (-ProgressJson, not part of a run)

Added 2026-12-20, collector 1.0.10. The PC Doctor window starts the tests
with a hidden window and shows their progress in its Test center. It passes
`-ProgressJson <file>` and `-StopFile <file>` to `Collect-PCDoctor.ps1`
(kind `check`), `Test-PCDoctorDisk.ps1` (`disk`),
`Test-PCDoctorNetwork.ps1` (`network`), `Test-PCDoctorMemory.ps1`
(`memory`) and `Watch-PCDoctor.ps1` (`cpu`: the CPU load test, the power
test and the monitor). The file is never put in a run or uploaded.

The script writes `<file>.tmp` (created new each time) and moves it over
`<file>`, so a reader never sees half a file; UTF-8 without a byte-order
mark, one line, at most about once a second (never less than 0.95 s apart):

```json
{"v":1,"kind":"disk","phase":"Random read 4 KiB, QD1","percent":57.3,"elapsed_s":48,"remaining_s":30,
 "live":{"test":"rand_read_qd1","mb_s":61.4,"iops":14990,"errors":0},"done":false}
```

- `phase`: short plain text, or `monitoring` for the monitor without a test.
- `percent`: 0 to 100, or `null` when there is no end (the monitor, a memory
  test until stopped shows the share of the current pass).
- `elapsed_s`: whole seconds since the script started. `remaining_s`: whole
  seconds, or `null` when unknown.
- `live`, numbers only (`null` when unknown), never a name, path, network
  name or address:
  - `check`: `step`: `specs`, `safety`, `startup`, `events`, `disks` or
    `upload` (`null` while a capture runs; then `percent` is the capture's
    own).
  - `disk`: `test`: `prepare` (making and writing the test file), `seq_read`,
    `seq_write`, `rand_read_qd1`, `rand_write_qd1`, `rand_read_qd32`,
    `rand_write_qd32`, or `null` (health reading, cleaning up); `mb_s` (decimal
    MB/s now); `iops` (worked out from `mb_s` and the test's block size,
    `null` while preparing); `errors` (blocks that read back wrong so far).
  - `network`: `targets`: `[{"name":"router"|"1.1.1.1"|"8.8.8.8","last_ms",
    "loss_pct","median_ms"}]` in the order pinged (no router entry when none
    was found; `last_ms` `null` when the last ping was lost), and
    `wifi_signal_pct` (`null` on a cable or when unread).
  - `memory`: `pass` (from 1, `null` before testing), `passes_min` (the fewest
    passes, 0 until stopped), `pattern` (e.g. `checkerboard`), `gb_s`,
    `gb_tested` (GiB under test), `errors`.
  - `cpu`: `threads`, `units_per_s`, `errors`, `load` (`vector`, `vector4` or
    `scalar`), all `null` without a load test running, and `cpu_temp_c`,
    `cpu_power_w`, `cpu_clock_mhz` from the sensors.

The last write has `"done":true` and three more fields: `outcome` (`ok`,
`stopped` or `error`), `message` (plain text) and `zip` (the run zip's file
name only, such as `PCDoctor-disktest-20261220-101500.zip`, or `null` when
no zip was made). `phase` is then `Finished`, `Stopped` or `Stopped on an
error`; with `ok`, `percent` is 100 and `remaining_s` 0.

`-StopFile`: polled about once a second; once the file exists the test stops
as if its stop key was pressed and saves what it has (`outcome` `stopped`).
A check skips its remaining steps (a stopped check has `specs.json` and
whatever else was read before; `events.json` and `disks.json` are left out
rather than written empty) and a capture ends early. The monitor stops a
running load test (saved) and ends. A process that ends without a `done`
write (killed, or the window closed) has failed.

## sensors.csv columns

`cpu_temp_c`, `cpu_load_pct`, `cpu_core_max_load_pct`, `cpu_clock_mhz`,
`cpu_perf_pct` (speed relative to rated speed, from Windows' "% Processor
Performance" counter whatever `sensors.source` is; with a LibreHardwareMonitor
source it was empty before 2026-12-01, and since then any of `cpu_load_pct`,
`cpu_perf_pct` and `cpu_clock_mhz` that LibreHardwareMonitor left empty is
filled from Windows' counters for the same second; the Rust capture
collector fills it only when it falls back to Windows' counters),
`cpu_power_w`,
`gpu_temp_c`, `gpu_hotspot_c`, `gpu_load_pct`, `gpu_clock_mhz`, `gpu_power_w`,
`gpu_fan_rpm`, `gpu_vram_used_pct`, `ram_used_pct`, then, always last,
`game_foreground` (added 2026-11-30): `1` if the captured game
(`capture.target_process`) owned the foreground window at that sample, `0` if
another window (or none) did, empty if unknown (no target process, or the
foreground could not be read). A gap in the frames while it is `0` is the
player alt-tabbing, not a freeze. Files from before 2026-11-30 lack the column.

Decimals always use a dot. Readings outside a sane range (a temperature of 0
or 255) are ignored by the analyzer.

## Changing the format

Add fields freely: readers ignore what they do not know. A change that would
make an old reader misread a file needs a new `schema_version`; the analyzer
warns when it meets a version it does not know. The collector CI job feeds
real collector output to the analyzer, so the two cannot drift apart silently.
