# Collector v1.0.10 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## Tests run from the PC Doctor window, without a console

The check, disk, network and memory tests, the CPU load and power tests and
the monitor can now be started by the PC Doctor window's Test center with a
hidden window, and show their progress there instead of in a console:

- Every test script takes `-ProgressJson <file>`: about once a second it
  writes a small JSON file with the step, the percent, the time gone and
  left, and the live numbers of that test (disk MB/s and IOPS; ping times,
  losses and the Wi-Fi signal; memory pass, pattern, speed and errors; CPU
  work units, errors, temperature, power and clock). Only fixed words and
  numbers go in it, never a name, a path, a network name or an address. The
  last write says whether the test finished, was stopped or failed, and
  names the zip. Format: docs/run-format.md, "Progress file".
- Every test script takes `-StopFile <file>`: once the file appears the test
  stops as if its stop key was pressed and saves what it has. A stopped
  quick check keeps what it read so far and leaves out the event and disk
  files it did not read, so the diagnosis does not take them for "no
  problems". The monitor stops a running load test (saved) and ends.
- Without these parameters the scripts work as before.
