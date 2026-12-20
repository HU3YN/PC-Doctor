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
