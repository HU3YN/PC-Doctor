# Collector v1.0.10 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.9

- The CPU load test uses AVX2 in the PC Doctor window. Windows PowerShell
  5.1 has no `Vector<T>` of its own, so the load test ran the Vector4
  kernel (SSE, 4 numbers per instruction): on a Ryzen 7 9800X3D it drew
  112 W at 65 C, well under the chip's limit of about 162 W. Now it takes
  `Vector<T>` from `tools\lhm\System.Numerics.Vectors.dll` (package 4.6.1
  from nuget.org, MIT, assembly 4.1.6.0, no other files needed), which the
  zip already carried for the temperature reader. The file is read once,
  checked against its SHA-256 in `temperature-tools.json`, and loaded from
  those checked bytes. With AVX2 that is 8 numbers per instruction, the
  same kernel PowerShell 7 runs. When the file is missing or not the pinned
  one, the load test runs Vector4 as before, and plain code after that. A
  vector kernel is still used only when it gets exactly the plain code's
  answer.
- The load test version stays 2: the numbers are the same, but the score of
  a `vector` run is not comparable with a `vector4` run (`load` in
  `stress_test` says which ran).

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
