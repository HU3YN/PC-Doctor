# Collector v1.0.3 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.2

The capture starts when the game is being played, and launchers are never
taken for the game. Nothing new is collected.

- **Waits for the game in front.** Before, a capture started as soon as any
  program was drawing, even behind the console window. Now a program drawing
  must also own the window in front (in most of the three readings). Until
  then the collector says the game is not in front and waits, up to 3
  minutes, as it already did for an idle PC; Enter still starts it anyway.
  With nothing drawing, the loads decide as before, so a CPU stress test
  still counts. When Windows cannot say which window is in front, the check
  is skipped, as before.
- **Launchers and overlays are never the game.** SocialClubHelper.exe,
  Steam, the Epic, EA, Battle.net, Ubisoft and GOG launchers, Discord, the
  NVIDIA overlay and the Xbox Game Bar are left out when the program to test
  is chosen, at the start and when the frames are kept, like the Windows
  shell already was. On 2026-12-07 a capture started at the command line kept
  Rockstar's launcher helper instead of GTA V. Only that name was seen in a
  real capture; the others are those programs' usual process names.
- **The run records it** (`load_at_start.game_in_front`), and the dashboard
  says "game not in front" instead of "idle" for a capture that started
  without it.

This does not leave out a burst of hitches while a round or mission loads
with the game in front; that is the analysis' job (rules 2026.12.2: one
burst followed by smooth play is a note, not stutter).

## Tested on

- The Pester tests (new ones for these cases) on PowerShell 7.4 for Linux in
  a cloud container, and in CI on GitHub's Windows runner on Windows
  PowerShell 5.1 and PowerShell 7.
- Not yet on the owner's PC.
