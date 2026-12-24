PC Doctor - dashboard for Windows
=================================

Python, the dashboard, the collector and photo reading are all in this
folder. There are two ways to get it, with the same files: the Setup
(PCDoctor-Setup-<version>.exe) or this zip.

DOWNLOAD AND DIAGNOSE (three steps)
  1. Download: https://github.com/HU3YN/PC-Doctor/releases/latest, then
     under Assets PCDoctor-Setup-<version>.exe. Run it. If Windows shows
     "Windows protected your PC", choose More info > Run anyway.
  2. Click Install, then Finish with "Diagnose this PC now" ticked. When
     Windows asks to allow Windows PowerShell to make changes, choose Yes.
  3. Wait about 15 minutes. PC Doctor checks the PC and tests the drive,
     the network, the CPU and the memory by itself. Your browser then shows
     what is wrong, which parts are likely failing (replace), what to
     repair, update or change, what works, and what was not tested.
  The first time the browser also asks for a name and a password; the
  diagnosis runs meanwhile. Later: the "Diagnose this PC" button in the
  PC Doctor window runs it again.

INSTALL WITH SETUP (the easy way)
  1. Run PCDoctor-Setup-<version>.exe from the dashboard release.
     Windows SmartScreen may say it protected your PC: choose More info >
     Run anyway. The Setup is not code-signed (check it with the SHA-256 or
     "gh attestation verify" on the release page).
  2. Click Install. No administrator rights are needed: it installs for
     your Windows account only, into %LOCALAPPDATA%\Programs\PC Doctor,
     with a Start menu shortcut and, if ticked, a desktop shortcut.
  3. Leave "Diagnose this PC now" (or only "Start PC Doctor") ticked and
     click Finish. Your browser opens PC Doctor. The first time, choose a
     name and a password.

  To update, run the newer Setup: it closes PC Doctor first, replaces the
  program and keeps your data. To remove it: Settings > Apps > Installed
  apps > PC Doctor > Uninstall (see REMOVE).

START FROM THE ZIP (portable, nothing installed)
  1. Unzip the whole folder somewhere it can stay, inside your own folders
     (for example Documents). Not straight into C:\, onto a second drive
     or onto a USB stick: there other accounts on this PC could change its
     files, so PC Doctor warns, and Check this PC and the tests will
     not run.
  2. Double-click "PC Doctor.cmd".
     Windows may warn that the file came from the internet. Choose Run
     (or More info > Run anyway). The files are not code-signed.
  3. Your browser opens PC Doctor. The first time, choose a name and a
     password. That is all the setup there is.

  After the first start there is a "PC Doctor" shortcut on the desktop and
  in the Start menu. (An installed copy leaves its shortcuts to Setup.)

THE TEST CENTER
  Every check and test runs in the background, with no black command
  window. Start them and watch them live in the dashboard: Tests in the
  menu (the Test center, http://127.0.0.1:8080/bench). It shows each
  test's progress, time left and live numbers (CPU temperature, power and
  clock, memory passes and errors, disk speed, ping times and Wi-Fi
  signal), has a Stop button, and opens the result when it is done. Tests
  that need administrator rights still show Windows' own question first:
  answer Yes on this PC. The Test center starts tests only on the PC that
  runs PC Doctor, from its own browser (not from another PC or phone).
  Stop ends a test early and keeps what it measured so far, which is
  still sent. Quitting PC Doctor stops a running test.

THE PC DOCTOR WINDOW
  Starting PC Doctor opens a small PC Doctor window. Its buttons start the
  same tests as the Test center, and one line shows how far the running
  test is:
    - Diagnose this PC               the main button: the whole diagnosis
                                     by itself, about 15 minutes (Check
                                     this PC, Disk test 1 GB on the
                                     Windows drive, Network test 2
                                     minutes, CPU load test 5 minutes with
                                     the temperature, quick Memory test).
                                     Windows asks once. The Test center
                                     shows it live; at the end the health
                                     summary opens: what to replace,
                                     repair, update or change.
    - Check this PC                  about a minute: crashes, shutdowns,
                                     failing drives. Windows asks to allow
                                     it; the diagnosis then opens by itself.
    - Game capture                   5 minutes while you play: stutter,
                                     heat. Start the game first.
    - Memory test                    tests the RAM: Quick (whole passes
                                     for 3 minutes), Standard (15 minutes,
                                     at least three passes), or Windows'
                                     own test at the next restart, which
                                     also reaches the memory Windows uses.
                                     Windows asks to allow it; the result
                                     opens by itself. Errors mean a bad
                                     stick or slot, or XMP/EXPO settings
                                     the PC cannot run; a clean result is
                                     good evidence, not proof.
    - Disk test                      how fast a drive reads and writes,
                                     and whether what it wrote reads back
                                     the same, with a test file of 1 GB or
                                     4 GB that is deleted afterwards; also
                                     the drive's health. Choose the drive
                                     (the Windows drive by default).
                                     Windows asks to allow it; the result
                                     opens by itself.
    - Network test                   for "the internet is slow" and "the
                                     Wi-Fi drops": 2, 10 or 30 minutes of
                                     pings to the router and to 1.1.1.1
                                     and 8.8.8.8, DNS times and the Wi-Fi
                                     signal. No administrator rights
                                     needed. Loss to the router means a
                                     local problem (Wi-Fi, cable, adapter);
                                     loss only beyond it means the modem,
                                     line or ISP. The result opens by
                                     itself.
    - Full bench workup              several tests one after another, by
                                     themselves, so you can start it and
                                     walk away. Tick the steps: Check this
                                     PC, Disk test (1 GB on the Windows
                                     drive), Network test (2 minutes), CPU
                                     load test (5 minutes, with or without
                                     the CPU temperature driver) and a
                                     quick Memory test; the dialog shows
                                     about how long they take (about 17
                                     minutes for all). Windows asks to
                                     allow it once, at the start: all the
                                     steps then run by themselves. Each
                                     result is sent to PC Doctor as it is
                                     ready. At the end the PC Doctor
                                     window lists each step (passed,
                                     failed with WARNING or CRITICAL, or
                                     skipped) and the Runs page opens. The
                                     same button stops it: the step
                                     running ends early and keeps its
                                     result so far, the rest do not run.
    - Stop the test                  shown while a test runs: ends it
                                     early, keeping its result so far.
    - Save event logs                the System, Application and Setup
                                     event logs as .evtx files for Event
                                     Viewer: the last 30 days or the whole
                                     logs. Windows asks to allow it. They
                                     go into a new PCDoctor-eventlogs-...
                                     folder in app\collector\runs, which
                                     opens when they are saved. They hold
                                     user names and program paths, so
                                     they stay on this PC: never in a
                                     run, never uploaded. Delete them
                                     when the job is done.
    - Monitor this PC                live temperatures, loads, clocks and
                                     power in your browser every second,
                                     with the full sensor list. Windows
                                     asks to allow it. It runs in the
                                     background: Stop the test (or Stop in
                                     the Test center) ends it, and Show
                                     the live page brings its page back.
    - CPU load test                  every CPU thread at full load for the
                                     time you choose (5 minutes by default),
                                     every result checked for calculation
                                     errors; then the diagnosis (heat,
                                     throttling, errors, score) opens by
                                     itself. The power test is the same
                                     while you start the graphics load test
                                     on the live page in the browser, which
                                     opens for it.
    - Open PC Doctor / Open the Test center
                                     the dashboard, or its Test center, in
                                     your browser
    - Let other PCs and phones in    so other PCs on your network can
                                     download the collector and phones can
                                     send photos. Trusted networks only.
                                     The address to type on them is shown.
                                     The first time, Windows Firewall asks
                                     about Python: allow it on private
                                     networks only. Switching it restarts
                                     PC Doctor: a running monitor's live
                                     page ends (stop the monitor and start
                                     it again).
    - Start PC Doctor when I sign in to Windows
    - Check for updates              on by default: at start and then once
                                     a day PC Doctor asks GitHub whether a
                                     newer dashboard release is out. If one
                                     is, the window says so at the top,
                                     with a "Download the update" button
                                     that opens the release page in your
                                     browser. Nothing is downloaded or
                                     installed by itself. The request is an
                                     ordinary HTTPS request to
                                     api.github.com and sends nothing about
                                     this PC or you; if it fails, only the
                                     log says so. Untick it to stop asking.
    - Open the data folder / Open the log
    - Quit PC Doctor                 asks first while a check, test or
                                     the monitor is still running
    - Remove PC Doctor from this PC...
  Closing the window keeps PC Doctor running in the background. Start PC
  Doctor again (the desktop shortcut) to bring the window back. There is
  also a PC Doctor icon by the clock with the main items (open, let other
  PCs in, start with Windows, quit), but Windows 11 often hides new icons
  (under the ^ arrow, if it shows one).

  PC Doctor opens at http://127.0.0.1:8080 (or the next free port). Your
  browser keeps that address; you can bookmark it. An older copy used
  http://localhost:8080 instead: after updating, sign in once more.

YOUR DATA
  Runs, photos, the work log and settings are kept in
      %LOCALAPPDATA%\PC Doctor
  not in the program folder, so updating or uninstalling the program keeps
  them. To update an installed copy, run the newer Setup. To update the zip:
  Quit from the PC Doctor window, unzip the new version, start it (the
  shortcuts move to the new copy), then delete the old folder.
  Back up the work log from the dashboard (Work log > Back up) now and then.

  Optional settings go in a file named .env in that folder, for example
      ANTHROPIC_API_KEY=...
  for the AI helper. Quit and start PC Doctor again after changing it.

REMOVE
  Installed with Setup: Settings > Apps > Installed apps > PC Doctor >
  Uninstall, or "Remove PC Doctor from this PC..." in the PC Doctor window,
  which starts the same uninstaller. It closes PC Doctor, removes the
  program folder and the shortcuts, then asks whether to delete your data
  too; No (the default) keeps it for a later install. To keep a copy of the
  work log first, use Work log > Back up in the dashboard.

  From the zip: in the PC Doctor window, click "Remove PC Doctor from this PC...". It
  asks twice, can save everything as one zip in your Documents folder
  first, then stops PC Doctor and deletes your account, runs, photos, work
  log, settings and the shortcuts. Then delete this folder yourself (it
  cannot delete itself while it runs; the window opens it for you).

  If you ever let other PCs in, Windows Firewall keeps an entry for this
  folder's Python. Removing it needs an administrator: Control Panel >
  Windows Defender Firewall > Allow an app or feature through Windows
  Defender Firewall > Change settings, select the Python entry whose
  details name this folder, Remove. The same list fixes it if you once
  chose Cancel there and other PCs cannot get in.

INSIDE
  python\      Python (the Python Software Foundation's Windows build)
  tesseract\   Tesseract OCR (UB Mannheim's Windows build), for photos
  app\         the PC Doctor dashboard, collector and this launcher
  VERSION.txt  which versions these are (the update check reads the
               first line)
  INSTALLED.txt  only in a copy installed by Setup
