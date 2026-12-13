# Collector v1.0.7 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.6

Fixes from a review of how the collector behaves on PCs other than the
owner's (2026-12-13). Three new things are collected:
- which disk holds each drive letter (`disk_number` in `disks.json`), so the
  diagnosis can say when Windows runs from a slow hard disk;
- the devices Device Manager shows with a problem (`device_problems` in
  `specs.json`): the problem code, the device class, and the name only for
  hardware classes such as graphics, disks and network. Bluetooth, audio,
  phone, printer and input devices can carry a name a person gave them, so
  their names are not kept.
- whether Windows has a page file (`page_file` in `specs.json`: how many,
  their total size, and whether Windows manages it; not where they are).

- CPU temperature from the release zip: unzipping with Explorer marks every
  file as downloaded, and the copies the collector makes for the temperature
  driver kept that mark, so Windows could refuse to load the
  LibreHardwareMonitor libraries. The marks are now removed from those copies
  after their SHA-256 has been checked against the pins.
- The note "disk counters need administrator rights" was shown even to an
  administrator when one drive (a USB drive, or one behind RAID or Intel RST)
  did not pass its counters on. It now says that only when the collector is
  not an administrator; otherwise it says how many drives could not be read
  and why that is common.
- Downloaded from a PC Doctor dashboard on another PC, the zip holds
  `send-to.txt` with the dashboard's address. The collector asks whether to
  send the result there, and after a yes the diagnosis opens in the browser
  by itself, also when the collector ran as administrator: the first
  PCDoctor.cmd window, which is not elevated, opens it.
- One question fewer: the collector no longer asks for a run label (almost
  everyone skipped it; a run can be renamed on the dashboard, and `-Label`
  still sets one).
- Started from a mapped network drive, the administrator window could not
  see that drive and wrongly said the collector had been opened from inside
  the zip. It now says it is on a network drive and runs without
  administrator rights (suggesting a copy on this PC for the full check).
- Windows on ARM: the temperature driver is an x64 driver, so it is no longer
  offered there (the run says why).
- The temperature-driver question also takes "j", "ja", "o", "oui", "s", "si"
  and "sim" as yes.
