# Dashboard v1.1.0 - release notes

The release workflow appends everything below the line to the notes it
writes (SHA-256 of both downloads, verify commands, bundled versions).

---

## One window, no browser

PC Doctor is now a single window. Press **Start** (or leave "Diagnose this
PC now" ticked in Setup) and it runs, one after another and with no other
windows:

- the specs, drive health and Windows' crash and error history,
- a drive speed test (when the Windows drive has 8 GB free),
- a 5-minute CPU stress test with live temperature, watts, clock and
  calculation errors,
- a quick memory test.

While a test runs the window shows what is being tested and the live
numbers. When it is done the same window shows the results: what to
replace or fix, the specs, temperatures and power, test results, and every
crash or error found. **Save report** keeps a copy as a web page.

No browser, account, sign-in or server is used, and nothing is uploaded.
Windows asks once for administrator rights when PC Doctor starts. Results
are kept in `%LOCALAPPDATA%\PC Doctor\diagnoses`.

Not covered: the GPU is checked (name, driver, crash history, temperature)
but not load-tested.
