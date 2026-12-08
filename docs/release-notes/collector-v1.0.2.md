# Collector v1.0.2 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.1

Small fixes, found by a code review and on the owner's PC; nothing new is collected.

- **The "drew more frames" note is right in every case.** It no longer
  names a Windows process the collector never picks (dwm.exe, explorer.exe),
  and it appears only when the program was chosen by GPU time. Before, with
  no GPU time recorded, it said "kept because it used the GPU most" when the
  frame count had decided.
- **The run says how the program was chosen** (`picked_by`: named, GPU time
  or frames) and, when another program that could have been chosen drew more
  frames, which one (`more_frames_elsewhere`). The dashboard uses these.
- **All other programs count** for that check, not only the 20 listed.
- **Questions wait for your answer.** Keys pressed while the PC was being
  read (an Enter, say) used to answer the next question at once, so the
  temperature driver question could go by as a "no" before anything could be
  typed (owner's PC, 2026-12-08). Each question now reads only what is typed
  after it appears, and `collector.log` records how the driver question was
  answered. With 1.0.1, `-InstallTemperatureDriver` skips the question.

## Tested on

- GitHub's Windows runner: the Pester tests on Windows PowerShell 5.1 and
  PowerShell 7, including new ones for these cases.
- 1.0.1, which picks the program the same way, ran three captures on the
  owner's PC on 2026-12-07 and kept GTA5.exe each time.
