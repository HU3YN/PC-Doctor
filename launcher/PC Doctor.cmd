@echo off
rem Double-click to start PC Doctor. It runs in the background with an icon
rem by the clock; right-click the icon to open it, let other PCs in, or quit.
if not exist "%~dp0python\pythonw.exe" (
    echo This folder is incomplete: python\pythonw.exe is missing. Unzip the whole download again.
    pause
    exit /b 1
)
start "" "%~dp0python\pythonw.exe" "%~dp0app\launcher\start.pyw"
