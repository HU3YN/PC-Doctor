# Collector v1.0.5 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.4

Three fixes to the "game in front" check of 1.0.3, found by an independent
code review. Nothing new is collected.

- **A CPU stress test counts again while something else draws.** With a
  browser, a video or a wallpaper app drawing behind Prime95, 1.0.3 and 1.0.4
  waited 3 minutes and then warned that the game was not in front. A busy CPU
  with a quiet graphics card now counts as a stress test. A game loading
  behind the console still waits, since it keeps the graphics card busy too.
- **No window in front counts as "not known".** On a locked PC or in a
  session with no desktop, Windows reports no foreground window; that was
  taken as "the game is not in front". It is now treated as before 1.0.3.
- **Games whose window belongs to another process.** A browser game draws in
  a GPU process that does not own the window; a program with the same name
  as the window in front now counts as in front. For a Store app, whose
  window belongs to ApplicationFrameHost.exe, which app is in front is
  treated as not known.

- **Run-time C# compiled in an admin-only folder** (an independent security
  review, 2026-12-09). Windows PowerShell 5.1 compiles the collector's small
  C# helpers (screen modes, GPU counters, the window in front, the
  temperature reader's library loader) through the user's Temp folder and
  loads the result from there; when run as administrator, a program of the
  same user without administrator rights could swap the file first. They now
  compile in a new folder only Administrators can write to. Present in every
  release before this one.
- **The result is easy to find.** When a run ends, the `runs` folder opens
  with the new zip selected, ready to drag into a chat or onto the dashboard
  (not after a successful upload, and not when run from a script). The last
  line no longer speaks of "the master PC".

- **Opened from inside the zip?** Double-clicking `PCDoctor.cmd` without
  unzipping first made Windows copy just that file to a temp folder, and the
  run failed with a PowerShell error. It now says to use "Extract All..."
  first, before asking for administrator rights.

## Tested on

- The Pester tests (new ones for each case) on PowerShell 7.4 for Linux in a
  cloud container, and in CI on GitHub's Windows runner on Windows PowerShell
  5.1 and PowerShell 7.
- Not yet on the owner's PC.
