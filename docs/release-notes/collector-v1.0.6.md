# Collector v1.0.6 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.5

Fixes from a security audit (2026-12-10). Nothing new is collected, and
less of the PC's own text can reach the log.

- **Programs run as administrator no longer search the user's folders for
  DLLs.** PresentMon, the temperature reader and installer, nvidia-smi and
  Windows' own tools now start from System32 or their admin-only copy, with
  a PATH of only Windows and Program Files folders. Before, a DLL put in a
  folder on the user's own PATH, or next to the collector in Downloads, by a
  program running without administrator rights could load into one of them
  if it looked for a DLL it does not ship.
- **Windows' folders come from Windows.** Paths to System32, the admin-only
  temp folders and the temperature reader's PowerShell were built from the
  `%SystemRoot%` environment variable, which a program running as the user
  can set. They now come from Windows itself. `PCDoctor.cmd` starts `fltmc`
  and PowerShell by full path, not by a bare name looked up in its own
  folder first.
- **The log and warnings are scrubbed as a whole.** Messages from the
  PresentMon and temperature-tool downloads, and Windows' error text in
  warnings, could name `C:\Users\<name>` folders; every line of
  `collector.log` and every warning in `manifest.json` now goes through the
  same scrub as event text. Old `Documents and Settings` paths are scrubbed
  too, as are the power plan name, disk names and sensor names in
  `sensors_raw.json`.
- **A PresentMon file in a layout PC Doctor does not know is not kept.** It
  would hold every program on screen with no way to keep only the game's.
  The run says why its frame times are missing.
- **Text from a server is printed safely.** The diagnosis headline and an
  upload error are printed without control characters, so a server cannot
  rewrite what the console shows.

## Tested on

- The Pester tests (new ones for each change) on PowerShell 7.4 for Linux in
  a cloud container, and in CI on GitHub's Windows runner on Windows
  PowerShell 5.1 and PowerShell 7.
- Not yet on the owner's PC.
