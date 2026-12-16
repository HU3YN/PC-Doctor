@echo off
rem PC Doctor disk test - double-click this file.
rem
rem It asks Windows for administrator rights, like PCDoctor.cmd (the drive's
rem wear, temperature and error counters need them), and then runs
rem Test-PCDoctorDisk.ps1: it writes one test file of its own to the drive you
rem choose, times reads and writes on it, deletes it, and reads that drive's
rem health. Your own files are never opened.
rem
rem Anything you add after the file name is passed on, for example:
rem   DiskTest.cmd -Drive D -SizeMB 2048
setlocal

rem Opened from inside the zip, Windows copies only this one file to a temp
rem folder, so the rest of the collector is not next to it.
if not exist "%~dp0Test-PCDoctorDisk.ps1" (
  echo PC Doctor cannot find its other files next to this one.
  echo This usually means it was opened from inside the zip. Close this window,
  echo right-click the zip, choose "Extract All...", open the folder it makes
  echo and double-click DiskTest.cmd in there.
  echo.
  pause
  exit /b 1
)

rem "fltmc" only works for an administrator, so it is a quick way to check.
rem Full paths: a bare name is looked for in this folder first.
set "PCDOCTOR_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%SystemRoot%\System32\fltmc.exe" >nul 2>&1
if %errorlevel%==0 goto run
if "%PCDOCTOR_NO_ELEVATE%"=="1" goto run

rem The administrator window cannot see a mapped network drive (Windows keeps
rem those per sign-in), so from one it would not find its own files.
set "PCDOCTOR_SELF=%~f0"
"%PCDOCTOR_PS%" -NoProfile -Command "$p = [string]$env:PCDOCTOR_SELF; if ($p.StartsWith('\\')) { exit 3 }; try { if ([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($p)).DriveType -eq 'Network') { exit 3 } } catch { }; exit 0"
if %errorlevel%==3 (
  echo PC Doctor is on a network drive, which the administrator window cannot see.
  echo The disk test runs without administrator rights. To run it as
  echo administrator, copy the PC Doctor folder to this PC ^(for example the
  echo Desktop^) and run it from there.
  echo.
  goto run
)

echo The PC Doctor disk test runs as administrator, like the check.
echo Windows will ask you to allow it.
rem This window stays open (not elevated) and opens the diagnosis in the
rem browser when the administrator window hands its link back, so the
rem browser never runs as administrator.
set "PCDOCTOR_ARGS=%*"
set "PCDOCTOR_DIR=%~dp0"
"%PCDOCTOR_PS%" -NoProfile -ExecutionPolicy Bypass -Command "try { Import-Module (Join-Path $env:PCDOCTOR_DIR 'PCDoctorCollector.psm1') -DisableNameChecking -ErrorAction Stop; exit (Start-PCDoctorElevated -Self $env:PCDOCTOR_SELF -Arguments $env:PCDOCTOR_ARGS) } catch { exit 1 }"
if %errorlevel%==0 exit /b 0
echo.
echo Continuing without administrator rights.

:run
"%PCDOCTOR_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Test-PCDoctorDisk.ps1" %*
echo.
pause
