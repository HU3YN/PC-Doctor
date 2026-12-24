<#
.SYNOPSIS
    Tries PC Doctor's Setup the way a technician uses it, on a Windows
    machine that can be changed freely (GitHub's runner): install, start,
    update over the running copy, uninstall. Exits 1 on the first problem.

.DESCRIPTION
    1. A silent install for this user: the program files, the Start menu and
       desktop shortcuts, the Settings > Apps entry, and a start-with-Windows
       shortcut that a copy unzipped elsewhere made now starts this copy.
    2. Unless -SkipCheck: the installed copy's own PCDoctor-Tray.ps1 -Check
       (server, window, Check this PC, CPU load test, update check), with
       its data in a throwaway folder, and it must find its folder safe.
    3. Start it from its Start menu shortcut, then run Setup again: Setup
       must close it first and keep the data folder.
    4. Start it again, then the silent uninstall: it must close it, remove
       the program folder, the shortcuts and the Settings > Apps entry, and
       keep the data folder, and remove the start-with-Windows shortcut.
    Uses the real per-user places (%LOCALAPPDATA%\Programs\PC Doctor and
    %LOCALAPPDATA%\PC Doctor), so run it only where that does no harm.

.PARAMETER Setup
    PCDoctor-Setup-<version>.exe.

.PARAMETER SkipCheck
    Leave out step 2 (the release workflow has already run -Check on the
    unzipped copy).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Setup,
    [switch]$SkipCheck
)

$ErrorActionPreference = 'Stop'
$Setup = [System.IO.Path]::GetFullPath($Setup)
$app = Join-Path $env:LOCALAPPDATA 'Programs\PC Doctor'
$homeDir = Join-Path $env:LOCALAPPDATA 'PC Doctor'
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Doctor.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Doctor.lnk'
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'PC Doctor.lnk'
$logs = Join-Path ([System.IO.Path]::GetTempPath()) "pcdoctor-setup-test-$PID"
New-Item -ItemType Directory -Path $logs -Force | Out-Null

function Get-Server {
    @(Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" | Where-Object { $_.CommandLine -match 'pcdoctor_api' })
}

function Get-AppsEntry {
    Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
        Where-Object { (Get-ItemProperty -LiteralPath $_.PSPath).DisplayName -eq 'PC Doctor' }
}

function Invoke-Setup([string]$Name) {
    $log = Join-Path $logs "$Name.log"
    $run = Start-Process -FilePath $Setup -Wait -PassThru -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/TASKS=desktopicon', "/LOG=`"$log`""
    if ($run.ExitCode -ne 0) {
        Get-Content -LiteralPath $log -Tail 40 -ErrorAction SilentlyContinue
        throw "Setup ($Name) ended with exit code $($run.ExitCode)."
    }
    "$Name`: Setup exit code 0"
}

function Start-Installed {
    # As the Start menu shortcut does, with the data in the usual place.
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($menu)
    Remove-Item -LiteralPath (Join-Path $homeDir 'server.url') -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $link.TargetPath -ArgumentList $link.Arguments -WorkingDirectory $link.WorkingDirectory
    foreach ($i in 1..90) {
        $urlFile = Join-Path $homeDir 'server.url'
        if (Test-Path -LiteralPath $urlFile) {
            $url = (Get-Content -LiteralPath $urlFile -Raw).Trim() -replace 'localhost', '127.0.0.1'
            try { if ((Invoke-RestMethod "$url/api/health" -TimeoutSec 3).status -eq 'ok') { "installed copy answers at $url"; return } } catch { }
        }
        Start-Sleep -Seconds 1
    }
    Get-Content -LiteralPath (Join-Path $homeDir 'launcher.log') -Tail 20 -ErrorAction SilentlyContinue
    throw 'The installed copy did not start from its Start menu shortcut.'
}

try {
    # 1. Install, over a start-with-Windows shortcut that a copy unzipped
    #    by hand made (the PC Doctor window's Set-Shortcut).
    $old = (New-Object -ComObject WScript.Shell).CreateShortcut($startup)
    $old.TargetPath = 'C:\PC Doctor zip\PCDoctor\python\pythonw.exe'
    $old.Arguments = '-I "C:\PC Doctor zip\PCDoctor\app\launcher\start.pyw" --background'
    $old.Save()
    Invoke-Setup 'install'
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($startup)
    if ($link.TargetPath -ne "$app\python\pythonw.exe" -or $link.Arguments -ne "-I `"$app\app\launcher\start.pyw`" --background") {
        throw "After the install the start-with-Windows shortcut starts '$($link.TargetPath) $($link.Arguments)'."
    }
    'install: the start-with-Windows shortcut now starts the installed copy'
    foreach ($path in @("$app\python\pythonw.exe", "$app\app\launcher\PCDoctor-Tray.ps1", "$app\VERSION.txt", "$app\INSTALLED.txt", "$app\unins000.exe", $menu, $desktop)) {
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing after the install: $path" }
    }
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($menu)
    if ($link.TargetPath -ne "$app\python\pythonw.exe" -or $link.Arguments -ne "-I `"$app\app\launcher\start.pyw`"") {
        throw "The Start menu shortcut starts '$($link.TargetPath) $($link.Arguments)'."
    }
    $entry = Get-AppsEntry
    if (-not $entry) { throw 'PC Doctor is not in Settings > Apps (HKCU).' }
    "Settings > Apps: $((Get-ItemProperty -LiteralPath $entry.PSPath).DisplayName) $((Get-ItemProperty -LiteralPath $entry.PSPath).DisplayVersion)"

    # 2. The installed copy's own check, its data in a throwaway folder (the
    #    check deletes that folder at its end).
    if (-not $SkipCheck) {
        $checkHome = Join-Path $logs 'check-home'
        $out = Join-Path $logs 'check-out.txt'
        $err = Join-Path $logs 'check-err.txt'
        $env:PCDOCTOR_HOME = $checkHome
        try {
            $check = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err `
                -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$app\app\launcher\PCDoctor-Tray.ps1`"", '-Check'
            $null = $check.Handle   # without this, Windows PowerShell can lose the exit code
            $finished = $check.WaitForExit(480000)
        } finally { Remove-Item Env:\PCDOCTOR_HOME -ErrorAction SilentlyContinue }
        $text = @(Get-Content -LiteralPath $out, $err -ErrorAction SilentlyContinue)
        $text
        if (-not $finished) { throw 'The installed copy''s -Check did not finish in 8 minutes.' }
        if ($check.ExitCode -ne 0) { Get-Content -LiteralPath (Join-Path $checkHome 'launcher.log') -ErrorAction SilentlyContinue; throw 'The installed copy''s -Check failed.' }
        if (-not ($text -contains 'folder open to other accounts: no')) { throw 'The installed copy found its folder open to other accounts.' }
        if (-not ($text -match 'installed by Setup: yes')) { throw 'The installed copy does not know it was installed.' }
    }

    # 3. Update over the running copy.
    Start-Installed
    Invoke-Setup 'update'
    if ((Get-Server).Count) { throw 'Setup did not close the running PC Doctor before updating it.' }
    if (-not (Select-String -LiteralPath (Join-Path $homeDir 'launcher.log') -Pattern 'quit: Setup asked' -Quiet)) { throw 'launcher.log does not say Setup closed PC Doctor.' }
    if (-not (Test-Path -LiteralPath (Join-Path $homeDir 'data'))) { throw 'The update lost the data folder.' }
    foreach ($path in @("$app\python\pythonw.exe", "$app\INSTALLED.txt", $menu, $desktop)) {
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing after the update: $path" }
    }
    'update: PC Doctor was closed first, files replaced, data kept'

    # 4. Uninstall while it runs.
    Start-Installed
    $uninstaller = Join-Path $app 'unins000.exe'
    Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$(Join-Path $logs 'uninstall.log')`""
    # The uninstaller runs a copy of itself from the temp folder and returns
    # at once: wait for the program folder to go.
    foreach ($i in 1..120) {
        if (-not (Test-Path -LiteralPath $app)) { break }
        Start-Sleep -Seconds 1
    }
    if (Test-Path -LiteralPath $app) {
        Get-ChildItem -LiteralPath $app -Recurse -Force | Select-Object -First 20 | ForEach-Object { "left: $($_.FullName)" }
        Get-Content -LiteralPath (Join-Path $logs 'uninstall.log') -Tail 40 -ErrorAction SilentlyContinue
        throw 'The uninstaller left the program folder.'
    }
    if ((Get-Server).Count) { throw 'PC Doctor was still running after the uninstall.' }
    foreach ($path in @($menu, $desktop, $startup)) { if (Test-Path -LiteralPath $path) { throw "The uninstaller left $path." } }
    if (Get-AppsEntry) { throw 'PC Doctor is still in Settings > Apps after the uninstall.' }
    if (-not (Test-Path -LiteralPath (Join-Path $homeDir 'data'))) { throw 'The silent uninstall deleted the data folder (it must keep it).' }
    'uninstall: closed PC Doctor, removed the program, shortcuts and Settings > Apps entry, kept the data'
    'Setup test passed.'
} catch {
    Write-Host "FAIL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
} finally {
    Remove-Item -LiteralPath $startup -Force -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'PCDoctor-Tray\.ps1|pcdoctor_api' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
# Reached only when every step passed (a failure exits 1 above). Without
# this, the exit code of the last program run here (an uninstaller, a
# taskkill) leaked out and failed the CI step after "Setup test passed."
exit 0
