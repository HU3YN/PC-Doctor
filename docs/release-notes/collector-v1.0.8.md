# Collector v1.0.8 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.7

Hardening from an independent security review of 1.0.7's "send the result
back" feature (2026-12-14), and one new reading.

- New: whether Windows is waiting for a restart to finish installing updates
  (`restart_pending` in `specs.json`, from the two registry keys Windows
  Update and component servicing set for that). The diagnosis then notes it.

- The result link handed from the administrator window to the first window
  is written more carefully: the temp folder must not be a junction or link,
  and the side file is created new, so a file or link planted where it goes
  makes the hand-off stop (the link is then only printed). Before, malware
  already running as the same user could in principle have pointed that
  write, made as administrator, at another file.
- Addresses and links are checked to the very end of the text (a value
  ending in a line break no longer passes), and send-to.txt is checked
  case-sensitively, so a look-alike letter such as the Kelvin sign is not
  read as a "k".
