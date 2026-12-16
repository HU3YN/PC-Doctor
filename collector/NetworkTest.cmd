@echo off
rem PC Doctor network test - double-click this file.
rem
rem For "my internet is slow" and "the Wi-Fi drops": it runs
rem Test-PCDoctorNetwork.ps1, which pings the router and two public servers
rem (1.1.1.1 and 8.8.8.8) once a second, times a few DNS lookups and reads
rem the Wi-Fi signal. It downloads nothing and changes nothing on this PC.
rem It needs no administrator rights, so it does not ask for them.
rem
rem Anything you add after the file name is passed on, for example:
rem   NetworkTest.cmd -Seconds 600
setlocal

rem Opened from inside the zip, Windows copies only this one file to a temp
rem folder, so the rest of the collector is not next to it.
if not exist "%~dp0Test-PCDoctorNetwork.ps1" (
  echo PC Doctor cannot find its other files next to this one.
  echo This usually means it was opened from inside the zip. Close this window,
  echo right-click the zip, choose "Extract All...", open the folder it makes
  echo and double-click NetworkTest.cmd in there.
  echo.
  pause
  exit /b 1
)

rem Full path: a bare name is looked for in this folder first.
set "PCDOCTOR_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PCDOCTOR_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Test-PCDoctorNetwork.ps1" %*
echo.
pause
