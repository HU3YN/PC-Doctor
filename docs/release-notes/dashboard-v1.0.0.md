# Dashboard v1.0.0 - release notes

The release workflow appends everything below the line to the notes it
writes (SHA-256 of both downloads, verify commands, bundled versions).

---

## What it is

The first release of the PC Doctor dashboard for the master PC in the shop:
the place where results from the collector are diagnosed, kept and shared,
with the PC Doctor window for running the tests on the master PC itself.
Everything it needs is inside: Python, the dashboard, the collector (with
PresentMon and the temperature tools) and photo reading.

## Which download

- **PCDoctor-Setup-1.0.0.exe**: the easy way. Run it and click Install. It
  needs no administrator rights: it installs for your Windows account only,
  into `%LOCALAPPDATA%\Programs\PC Doctor`, adds a Start menu shortcut (and
  a desktop one if ticked) and lists PC Doctor in Settings > Apps. Windows
  SmartScreen warns because the file is not code-signed: choose More info >
  Run anyway, after checking the SHA-256 or the attestation above.
- **PCDoctor-dashboard-windows.zip**: the same files, nothing installed.
  Unzip it into your own folders (Documents, not `C:\` or a USB stick) and
  double-click `PC Doctor.cmd`.

Both keep your data (account, runs, photos, work log, settings) in
`%LOCALAPPDATA%\PC Doctor`, outside the program, so switching from the zip
to the Setup, updating or uninstalling keeps it.

## New in this release

- **Setup.** Installs, updates and uninstalls like any other program.
  Running a newer Setup later closes PC Doctor first, replaces the program
  and keeps the data. The uninstaller closes PC Doctor, removes the program
  folder and the shortcuts, then asks whether to delete the data too (No by
  default). "Remove PC Doctor from this PC..." in the PC Doctor window starts
  the same uninstaller for an installed copy.
- **Update check.** At start and then once a day the PC Doctor window asks
  GitHub whether a newer dashboard release is out. If one is, the window
  says so at the top with a "Download the update" button that opens the
  release page in your browser. Nothing is downloaded or installed by
  itself. The request is one ordinary HTTPS request to api.github.com and
  sends nothing about the PC or you (docs/privacy.md). Untick "Check for
  updates" in the window to stop it.
- The dashboard reports version 1.0.0 (it was 0.1.0 in git copies).

## What was checked, and where

- On GitHub's Windows runner, for every change: the zip is built, unzipped
  and its launcher self-check passes (server, window, Check this PC, CPU load
  test, update check logic); the Setup is built from that zip, installed
  silently for the runner's user, the installed copy's self-check passes
  from `%LOCALAPPDATA%\Programs\PC Doctor` (and finds that folder safe), a
  second Setup run closes the running copy and keeps the data, and the
  uninstaller removes the program, the shortcuts and the Settings > Apps
  entry and keeps the data.
- Not yet on a real PC: the SmartScreen prompt, the Setup's pages and the
  uninstaller's data question by hand, and the update line appearing once a
  second dashboard release exists.
