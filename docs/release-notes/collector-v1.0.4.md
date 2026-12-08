# Collector v1.0.4 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.3

The wait for the game says what to do and shows that it is still going.
Nothing new is collected and the start check itself is unchanged.

- **Clearer words.** A game behind the PC Doctor window can keep presenting
  frames while doing almost no drawing: GTA V on the owner's PC used under 1%
  of the 3D engine there, so 1.0.3 said "Nothing seems to be running" while
  the game was running. It now says no game is drawing in front yet, and to
  start the game or switch to it.
- **A visible countdown.** The waiting line ends with the time left
  ("- 2:29 left"), so the wait never looks stuck. In the 1.0.3 test Enter was
  pressed because nothing seemed to move, which starts the capture anyway.
- **Enter is explained** as "only to capture anyway", and a capture started
  that way carries its own warning instead of "the PC looked idle".
- **`collector.log` says how the wait ended:** the game in front and
  drawing, Enter, or the 3-minute limit.

## Tested on

- The Pester tests (new ones for the waiting line) on PowerShell 7.4 for
  Linux in a cloud container, and in CI on GitHub's Windows runner on Windows
  PowerShell 5.1 and PowerShell 7.
- Not yet on the owner's PC.
