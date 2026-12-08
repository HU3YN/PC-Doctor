# Collector v1.0.1 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.0

A fix for picking the wrong program, and a little more about the programs
that were not kept. Everything else is as in 1.0.0; its notes describe what
the collector does, changes and never collects.

- **The game is now the program that used the GPU most, not the one that
  drew the most frames.** On the owner's PC (2026-12-02), GTA V held to
  165 FPS lost to Chrome on a second 360 Hz screen: Chrome drew more frames,
  so its frame times were kept and the game's removed. The collector now adds
  up each program's GPU time per frame (PresentMon's `MsGPUBusy`) and keeps
  the one with the most; the frame count decides only when PresentMon
  recorded no GPU time. `-Process game.exe` still names the game yourself.
- **When another program drew more frames than the one kept, the collector
  names it** at the end of the capture, so a wrong pick is seen at once.
- **Privacy change: the run now records the other drawing programs' names.**
  For each program whose frame rows were removed (at most 20), `manifest.json`
  keeps its program file name (for example `chrome.exe`), how many frames it
  drew and how much GPU time it used (`capture.presentmon.other_programs`),
  and the kept program's GPU time. Only programs that drew to the screen
  during the capture, no window titles, pages or files. 1.0.0 kept only their
  count. If you check other people's PCs, tell them: docs/privacy.md has the
  full list.

## Tested on

- GitHub's Windows runner: the Pester tests, including one with the shape of
  the 2026-12-02 run (a game with fewer frames but more GPU time than a
  browser, and the names of the programs removed), and the quick and capture
  runs.
- Not yet on a real PC: the first capture from this zip on the owner's PC is
  the check.
- Update 2026-12-08: on the owner's PC (2026-12-07) three captures from this
  zip kept GTA5.exe without `-Process`.
