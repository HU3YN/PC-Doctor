# Dashboard v1.0.1 - release notes

The release workflow appends everything below the line to the notes it
writes (SHA-256 of both downloads, verify commands, bundled versions).

---

## The short version

Download **PCDoctor-Setup-1.0.1.exe**, run it, leave "Diagnose this PC now"
ticked, and wait about 15 minutes. PC Doctor checks the PC, tests the drive,
network, CPU and memory by itself, and opens one page: **Your PC's health**,
with each part marked Replace, Repair, Update or change a setting, Working or
Not tested, why, and what to do.

## New since 1.0.0

- **Diagnose this PC**: one click (or the box at the end of Setup) runs the
  whole diagnosis hidden. Windows asks once for administrator rights.
- **Your PC's health**: one plain page per diagnosis instead of the detailed
  run page. The details and the customer's service report are one click away.
  A diagnosis's steps are grouped by their own id, so two identical laptops
  checked the same week are never mixed up, and a customer's link only ever
  shows that customer's diagnosis.
- **Test center**: every test (check, workup, CPU load, power, memory, disk,
  network, monitor) starts from the Tests page and runs hidden, with live
  numbers on the page. No console windows.
- **First start**: fewer questions; the account setup page says when a
  diagnosis is already running.
- Fixes from two bug hunts in the Test center, Setup and the update check
  (Setup points an old start-with-Windows shortcut at the installed copy, one
  Setup at a time, the update check retries after an hour).

## Still to know

- The files are not code-signed: Windows shows "Windows protected your PC";
  choose More info, then Run anyway.
- Upgrading from 1.0.0 keeps your runs, work log and settings.
