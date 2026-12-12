PC Doctor - dashboard for Windows
=================================

Nothing to install: Python, the dashboard, the collector and photo reading
are all in this folder.

START
  1. Unzip the whole folder somewhere it can stay (for example Documents).
  2. Double-click "PC Doctor.cmd".
     Windows may warn that the file came from the internet. Choose Run
     (or More info > Run anyway). The files are not code-signed.
  3. Your browser opens PC Doctor. The first time, it asks for a setup code:
     it is shown in a message by the clock (and under the icon's menu).
     Type it in to create your master account.

  After the first start there is a "PC Doctor" shortcut on the desktop and
  in the Start menu.

THE ICON BY THE CLOCK
  PC Doctor keeps running in the background while the icon is there (it may
  be under the ^ arrow). Click it to open the dashboard. Right-click for:
    - Let other PCs and phones in    so other PCs on your network can
                                     download the collector and phones can
                                     send photos. Trusted networks only.
    - Address for other PCs          the address to type on them
    - Start with Windows             start in the background at sign-in
    - Open the data folder / log
    - Quit PC Doctor

YOUR DATA
  Runs, photos, the work log and settings are kept in
      %LOCALAPPDATA%\PC Doctor
  not in this folder. To update: Quit from the icon, unzip the new version,
  start it (the shortcuts move to the new copy), then delete the old folder.
  Back up the work log from the dashboard (Work log > Back up) now and then.

  Optional settings go in a file named .env in that folder, for example
      ANTHROPIC_API_KEY=...
  for the AI helper. Quit and start PC Doctor again after changing it.

REMOVE
  Quit from the icon, then delete this folder and the PC Doctor shortcuts
  (desktop, Start menu, and shell:startup if you used Start with Windows).
  Delete %LOCALAPPDATA%\PC Doctor too to remove your data.

INSIDE
  python\      Python (the Python Software Foundation's Windows build)
  tesseract\   Tesseract OCR (UB Mannheim's Windows build), for photos
  app\         the PC Doctor dashboard, collector and this launcher
  VERSION.txt  which versions these are
