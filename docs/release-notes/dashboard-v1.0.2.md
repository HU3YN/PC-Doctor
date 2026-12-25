# Dashboard v1.0.2 - release notes

The release workflow appends everything below the line to the notes it
writes (SHA-256 of both downloads, verify commands, bundled versions).

---

## Fixes since 1.0.1

The health summary (Your PC's health) after a review of every fault type:

- Heat found while the CPU test ran is no longer cleared by a quick check
  of the idle PC afterwards; only a later load test that runs cool clears it.
- Disk errors are put on the right drive when Windows renumbered the disks
  between two runs (for example after a USB stick was plugged in).
- Two drives of the same model are two parts; a failure the drive only
  names by model is shown as "one of the 2 drives", never guessed.
- A newer check of a USB drive replaces an older finding about it.
- A part that was read but only has a note (a battery that lost a little
  capacity, for example) shows as working, not "not tested".
- Headline wording.

Privacy and the share links:

- Sending in a copy of someone's result zip no longer opens their whole
  diagnosis: a link only gets the rest of a diagnosis when its own upload
  belonged to it.
- A diagnosis's id must be a random GUID (what PC Doctor sends).

The health page:

- The link PC Doctor opens at the end of a diagnosis remembers the check in
  this browser (for a later before-and-after) and takes a signed-in
  technician to the full view.
- Each result in "Based on N results" is named by its test, and a customer's
  link only shows Details links that lead somewhere.

Upgrading from 1.0.0 or 1.0.1 keeps your runs, work log and settings.
