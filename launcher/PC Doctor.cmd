@echo off
rem Double-click to start PC Doctor. It runs in the background with an icon
rem by the clock; right-click the icon to open it, let other PCs in, or quit.
if not exist "%~dp0python\pythonw.exe" (
    echo This folder is incomplete: python\pythonw.exe is missing. Unzip the whole download again.
    pause
    exit /b 1
)
rem -I: Python ignores PYTHONPATH, PYTHONHOME and the current folder, so
rem another Python on this PC (or a stray .py file) cannot get in the way.
start "" "%~dp0python\pythonw.exe" -I "%~dp0app\launcher\start.pyw"
