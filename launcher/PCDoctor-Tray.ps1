<#
.SYNOPSIS
    Starts the PC Doctor dashboard server in the background, with a small
    PC Doctor window (and an icon by the clock) to open it, let other PCs in,
    start with Windows, or quit.

.DESCRIPTION
    Part of the portable dashboard (Build-Portable.ps1). Started by
    "PC Doctor.cmd" or a PC Doctor shortcut through start.pyw, so no console
    window shows. Starting it again while it runs brings its window back.
    Windows 11 often hides new icons by the clock, so the window, not the
    icon, is the main way in. Expects the bundle layout:

      <bundle>\python\python.exe, pythonw.exe
      <bundle>\tesseract\tesseract.exe        (optional)
      <bundle>\app\web, app\collector, app\launcher (this script)

    Data, settings and the log live in %LOCALAPPDATA%\PC Doctor, outside the
    bundle, so a new version unzipped elsewhere keeps everything. Put a .env
    there for optional settings (for example ANTHROPIC_API_KEY).

.PARAMETER Background
    Started with Windows: do not open the browser.

.PARAMETER Check
    Start the server, check that it answers, build (but do not show) the
    window, the icon and its menu, make the shortcuts in a test folder, stop
    again. Used by CI.
#>
[CmdletBinding()]
param(
    [switch]$Background,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$bundle = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$python = Join-Path $bundle 'python\python.exe'
$pythonw = Join-Path $bundle 'python\pythonw.exe'
$startPyw = Join-Path $PSScriptRoot 'start.pyw'
$iconFile = Join-Path $PSScriptRoot 'pcdoctor.ico'
$tesseractDir = Join-Path $bundle 'tesseract'

$homeDir = $env:PCDOCTOR_HOME
if (-not $homeDir) { $homeDir = Join-Path $env:LOCALAPPDATA 'PC Doctor' }
$dataDir = Join-Path $homeDir 'data'
$settingsFile = Join-Path $homeDir 'launcher.json'
$logFile = Join-Path $homeDir 'server.log'
$pidFile = Join-Path $homeDir 'server.pid'
$urlFile = Join-Path $homeDir 'server.url'   # where it really runs (the port can move)
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
$launcherLog = Join-Path $homeDir 'launcher.log'

# Every request this script makes goes to the server on this PC. Without this,
# Windows PowerShell can spend seconds looking for a proxy before each one.
[System.Net.WebRequest]::DefaultWebProxy = $null

function Write-LauncherLog([string]$Text) {
    try {
        if ((Test-Path -LiteralPath $launcherLog) -and (Get-Item -LiteralPath $launcherLog).Length -gt 1MB) {
            Move-Item -LiteralPath $launcherLog -Destination "$launcherLog.old" -Force
        }
        Add-Content -LiteralPath $launcherLog -Encoding ASCII -Value "$(Get-Date -Format 's')  $Text"
    } catch { }
}

# ---------------------------------------------------------------- settings

function Read-Settings {
    $defaults = [ordered]@{ lan = $false; port = 8080; shortcutsMade = $false }
    if (Test-Path -LiteralPath $settingsFile) {
        try {
            $saved = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
            # Only a real true lets other PCs in: a hand-edited "false" (a
            # string) would otherwise count as true and open the server to
            # the network.
            foreach ($name in @('lan', 'shortcutsMade')) {
                if ($saved.$name -is [bool]) { $defaults[$name] = $saved.$name }
            }
            $port = 0
            if ([int]::TryParse([string]$saved.port, [ref]$port)) { $defaults.port = $port }
        } catch { }
    }
    if ($defaults.port -lt 1024 -or $defaults.port -gt 65535) { $defaults.port = 8080 }
    return $defaults
}

function Save-Settings {
    $script:settings | ConvertTo-Json | Set-Content -LiteralPath $settingsFile -Encoding ASCII
}

$script:settings = Read-Settings

# ---------------------------------------------------------------- server

function Test-PortFree([int]$Port, [string]$Address) {
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Parse($Address)), $Port
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) { $listener.Stop() }
    }
}

function Invoke-TaskKill {
    # Ends a process and its children. taskkill writes to stderr when the
    # process is already gone, and in Windows PowerShell 5.1 native stderr
    # under $ErrorActionPreference = 'Stop' becomes a terminating error, so
    # Quit or the LAN switch failed (review 2026-12-15). Here errors do not
    # stop and its output is dropped; the exit code is not needed. From
    # System32, not looked up on the PATH.
    param([int]$ProcessId)
    $ErrorActionPreference = 'Continue'
    try {
        & (Join-Path ([Environment]::SystemDirectory) 'taskkill.exe') /PID $ProcessId /T /F 2>$null | Out-Null
    } catch { }
}

function Stop-OldServer {
    # A server left behind by a launcher that was killed (not quit). Only one
    # of ours: its command line names pcdoctor_api and this bundle's Python.
    if (-not (Test-Path -LiteralPath $pidFile)) { return }
    $oldId = 0
    [void][int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$oldId)
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    if ($oldId -le 0) { return }
    $old = Get-CimInstance Win32_Process -Filter "ProcessId = $oldId" -ErrorAction SilentlyContinue
    if ($old -and $old.CommandLine -and $old.CommandLine.Contains('pcdoctor_api') -and $old.CommandLine.Contains($bundle)) {
        Invoke-TaskKill -ProcessId $oldId
        Start-Sleep -Milliseconds 500
    }
}

function Start-Server {
    Stop-OldServer
    $bind = '127.0.0.1'
    if ($script:settings.lan) { $bind = '0.0.0.0' }
    # The saved port, or the next free one if another program has it.
    $port = $script:settings.port
    foreach ($try in 0..20) {
        if (Test-PortFree -Port ($script:settings.port + $try) -Address $bind) { $port = $script:settings.port + $try; break }
    }
    $script:port = $port
    # What the browser opens and the launcher asks. Not "localhost": Windows
    # tries ::1 first, where the server does not listen, so another program
    # (or another account on this PC) listening on [::1] at this port would
    # get the browser, and the password typed into it, instead of PC Doctor.
    # The launcher's own requests also waited ~2 s for ::1 to fail.
    $script:url = "http://127.0.0.1:$port"
    $script:direct = $script:url
    Set-Content -LiteralPath $urlFile -Value $script:url -Encoding ASCII

    if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).Length -gt 5MB) {
        Move-Item -LiteralPath $logFile -Destination "$logFile.old" -Force
    }
    $env:PCDOCTOR_DATA_DIR = $dataDir
    $env:PCDOCTOR_WEB_DIST = Join-Path $bundle 'app\web'
    $env:PCDOCTOR_COLLECTOR_DIR = Join-Path $bundle 'app\collector'
    # Nothing sits in front of this server, so the first account can be made
    # from this PC without the setup code (other PCs still need it).
    $env:PCDOCTOR_LOCAL_SETUP = '1'
    if ((Test-Path -LiteralPath (Join-Path $tesseractDir 'tesseract.exe')) -and -not $env:PATH.Contains($tesseractDir)) {
        $env:PATH = "$tesseractDir;$env:PATH"   # photo reading finds tesseract.exe on PATH
    }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
    # cmd only to send the server's output to the log; /d skips AutoRun.
    # python -I: PYTHONPATH and PYTHONHOME (set by another Python on this PC)
    # are ignored, and the working folder below is not searched for modules,
    # so only the bundle's own packages are imported.
    $info.Arguments = '/d /c ""' + $python + '" -I -m pcdoctor_api --host ' + $bind + ' --port ' + $port + ' >> "' + $logFile + '" 2>&1"'
    $info.WorkingDirectory = $homeDir   # so a .env in the PC Doctor folder is read
    $info.UseShellExecute = $false
    # A new random key each start, given only to the server (not to this
    # window's own environment, so nothing started from here inherits it).
    # With it, and only from this PC, "Monitor this PC" can open a live
    # session without the master's sign-in (POST /api/live/launcher).
    $keyBytes = New-Object byte[] 32
    $random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($keyBytes) } finally { $random.Dispose() }
    $script:launcherKey = [Convert]::ToBase64String($keyBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    $info.EnvironmentVariables['PCDOCTOR_LAUNCHER_KEY'] = $script:launcherKey
    $info.CreateNoWindow = $true
    $script:server = [System.Diagnostics.Process]::Start($info)
    Set-Content -LiteralPath $pidFile -Value $script:server.Id -Encoding ASCII
    # Live sessions live in the server's memory: a monitor that was sending
    # to the server before this start now sends to a session that is gone
    # (it stops sending at the first 404), and its live page no longer opens.
    if ($script:monitorRun) { $script:monitorRun.orphaned = $true }
    $script:startedAt = Get-Date
    $script:state = 'starting'
}

function Stop-Server {
    if ($script:server -and -not $script:server.HasExited) {
        Invoke-TaskKill -ProcessId $script:server.Id
        $script:server.WaitForExit(10000) | Out-Null
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    $script:state = 'stopped'
}

function Test-Health {
    try {
        return ((Invoke-RestMethod -Uri "$script:direct/api/health" -TimeoutSec 3 -UseBasicParsing).status -eq 'ok')
    } catch {
        $script:healthError = $_.Exception.Message
        return $false
    }
}

function Get-SetupCode {
    # The one-time code that proves you are at this PC, until the master
    # account exists.
    try {
        if ((Invoke-RestMethod -Uri "$script:direct/api/auth/status" -TimeoutSec 3 -UseBasicParsing).setup_needed) {
            $codeFile = Join-Path $dataDir 'setup-code.txt'
            if (Test-Path -LiteralPath $codeFile) { return (Get-Content -LiteralPath $codeFile -Raw).Trim() }
        }
    } catch { }
    return $null
}

function Get-LanAddresses {
    # The address other PCs can reach: the adapter with a default gateway
    # (the real network) first. Virtual adapters (WSL, Docker, Hyper-V) come
    # last or not at all: their 172.x addresses are not reachable from a
    # laptop on the same Wi-Fi.
    $found = New-Object System.Collections.Generic.List[string]
    try {
        Get-NetIPConfiguration -ErrorAction Stop |
            Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } |
            ForEach-Object { $_.IPv4Address } |
            ForEach-Object { if ($_.IPAddress -and -not $found.Contains($_.IPAddress)) { $found.Add($_.IPAddress) } }
    } catch { }
    if ($found.Count -eq 0) {
        try {
            Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
                Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Docker|VirtualBox|VMware|Loopback' } |
                ForEach-Object { if (-not $found.Contains($_.IPAddress)) { $found.Add($_.IPAddress) } }
        } catch { }
    }
    return @($found | ForEach-Object { "http://${_}:$script:port" })
}

function Get-PublicNetworks {
    # Names of the connected networks Windows treats as public. On those,
    # Windows Firewall keeps other PCs out even after "allow on private
    # networks", so letting them in silently does nothing.
    try {
        return @(Get-NetConnectionProfile -ErrorAction Stop |
            Where-Object { "$($_.NetworkCategory)" -eq 'Public' -and "$($_.IPv4Connectivity)" -in @('Subnet', 'LocalNetwork', 'Internet') } |
            ForEach-Object { [string]$_.Name })
    } catch { return @() }
}

function Get-FolderOpenToOthers {
    # Whether another account on this PC could change the files PC Doctor runs
    # from. Unzipped into C:\ itself (C:\PCDoctor) or onto a second drive,
    # the folder inherits "Authenticated Users: Modify", so any other user
    # could swap the collector that "Check this PC" runs as administrator, or
    # the Python that holds this user's data. Under the user's own folders
    # (Documents, Desktop, Downloads) only they, SYSTEM and the
    # administrators can. Returns the first such folder, or $null. A drive
    # without permissions (FAT, exFAT: most USB sticks) counts as open.
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # SYSTEM, Administrators, TrustedInstaller, CREATOR OWNER (applies to
    # whoever made the file, so only to files someone could already create)
    # and this user.
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464', 'S-1-3-0', $me)
    $write = [System.Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    foreach ($folder in @($bundle, (Join-Path $bundle 'python'), (Join-Path $bundle 'app\collector'), $PSScriptRoot)) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        try {
            $acl = Get-Acl -LiteralPath $folder
            if ($trusted -notcontains $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value) { return $folder }
            foreach ($rule in @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))) {
                if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
                if (($rule.FileSystemRights -band $write) -eq 0) { continue }
                if ($trusted -notcontains $rule.IdentityReference.Value) { return $folder }
            }
        } catch {
            return $folder
        }
    }
    return $null
}

# ---------------------------------------------------------------- shortcuts

function Set-Shortcut([string]$Path, [string]$Arguments) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $pythonw
    $link.Arguments = "-I $Arguments"   # isolated, as in PC Doctor.cmd
    $link.WorkingDirectory = $bundle
    $link.IconLocation = "$iconFile,0"
    $link.Description = 'PC Doctor dashboard'
    $link.Save()
}

function Get-ShortcutPaths([string]$Root) {
    if ($Root) {
        return @{ desktop = Join-Path $Root 'Desktop.lnk'; menu = Join-Path $Root 'StartMenu.lnk'; startup = Join-Path $Root 'Startup.lnk' }
    }
    return @{
        desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Doctor.lnk'
        menu    = Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Doctor.lnk'
        startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'PC Doctor.lnk'
    }
}

function Update-Shortcuts([string]$Root) {
    # First start: a desktop and a Start menu shortcut. Later starts: point
    # any that exist at this copy (a new version unzipped somewhere else).
    $paths = Get-ShortcutPaths $Root
    $first = -not $script:settings.shortcutsMade
    foreach ($kind in @('desktop', 'menu')) {
        if ($first -or (Test-Path -LiteralPath $paths[$kind])) { Set-Shortcut $paths[$kind] "`"$startPyw`"" }
    }
    if (Test-Path -LiteralPath $paths.startup) { Set-Shortcut $paths.startup "`"$startPyw`" --background" }
    if ($first -and -not $Root) { $script:settings.shortcutsMade = $true; Save-Settings }
}

# ---------------------------------------------------------------- window and icon

$script:quitting = $false

function Invoke-Safely([scriptblock]$Action) {
    # Every click and tick goes through here: an error is written to
    # launcher.log instead of vanishing (or stopping the launcher).
    try { & $Action } catch { Write-LauncherLog "error: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage)" }
}

function Open-Dashboard { Start-Process $script:url }

function Show-Balloon([string]$Text, [string]$Kind = 'Info') {
    if ($script:icon -and $script:icon.Visible) {
        $script:icon.ShowBalloonTip(8000, 'PC Doctor', $Text, [System.Windows.Forms.ToolTipIcon]::$Kind)
    }
}

function Set-Tip([string]$Text) {
    # NotifyIcon.Text may not exceed 63 characters.
    if ($Text.Length -gt 63) { $Text = $Text.Substring(0, 63) }
    if ($script:icon) { $script:icon.Text = $Text }
}

function Switch-Lan {
    if (-not $script:settings.lan) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Other PCs and phones on this network will be able to open PC Doctor, download the collector and send photos. Stored runs and the work log still need your sign-in.`n`nIt uses plain HTTP: do this only on a network you trust (home, the shop), never on public Wi-Fi. If Windows asks, allow it on private networks.`n`nLet them in?",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    }
    if (-not (Confirm-ServerRestart)) { return }
    $script:settings.lan = -not $script:settings.lan
    Save-Settings
    Stop-Server
    Start-Server
    Set-Tip 'PC Doctor - restarting'
    Update-Menu
}

function Confirm-ServerRestart {
    # The LAN switch restarts the server. A running monitor's live session
    # is in the server's memory and ends with it; an upload in progress
    # fails. Say so first.
    $what = @()
    if ($script:monitorRun -and -not $script:monitorRun.orphaned) { $what += 'The monitor keeps running, but its live page ends: stop it (Q in its window) and start it again afterwards. A load test it runs is still sent.' }
    if ($script:checkRun -and $script:checkRun.upload) { $what += 'The result being sent now does not arrive: its zip opens afterwards, to drop on the Runs page.' }
    if (-not $what) { return $true }
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "PC Doctor restarts its server for this.`n`n$($what -join "`n`n")`n`nGo on?",
        'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
    return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Switch-Startup {
    $path = (Get-ShortcutPaths).startup
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    else { Set-Shortcut $path "`"$startPyw`" --background" }
    Update-Menu
}

function Copy-LanAddress {
    # @(): with one address the function's array unrolls to a string, and
    # $addresses[0] was its first letter ("h"), which went to the clipboard.
    $addresses = @(Get-LanAddresses)
    if (-not $addresses) {
        [System.Windows.Forms.MessageBox]::Show('No network address was found. Is this PC connected to a network?', 'PC Doctor') | Out-Null
        return
    }
    [System.Windows.Forms.Clipboard]::SetText($addresses[0])
    [System.Windows.Forms.MessageBox]::Show("Open this on the other PC or phone (it is copied):`n`n$($addresses -join "`n")`n`nBoth must be on the same network. If it does not open, set this PC's network to Private in Windows Settings > Network.", 'PC Doctor') | Out-Null
}

function Show-Window {
    if (-not $script:window) { return }
    $script:window.Show()
    $script:window.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    Set-WindowFit
    # Bring it in front even when another program has the focus.
    $script:window.TopMost = $true
    $script:window.Activate()
    $script:window.TopMost = $false
}

function Confirm-Quit {
    # Quitting stops the server: a check or test still running cannot send
    # its result, and a running monitor's live page ends.
    if (-not $script:checkRun -and -not $script:monitorRun) { return $true }
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "A check, test or the monitor is still running.`n`nQuit anyway? Its result is not sent to PC Doctor (the zip stays in app\collector\runs, to drop on the Runs page later), and the monitor's live page ends. The monitor keeps running until you press Q in its window.",
        'Quit PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
    return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Exit-Tray {
    $script:quitting = $true
    $script:timer.Stop()
    Stop-Server
    $script:icon.Visible = $false
    $script:icon.Dispose()
    if ($script:window) { $script:window.Close(); $script:window.Dispose() }
    [System.Windows.Forms.Application]::Exit()
}

# ---- "Check this PC": run the collector that ships in this bundle, then
# upload its zip from here and open the diagnosis. The collector asks Windows
# for administrator rights itself (PCDoctor.cmd) and, as administrator, never
# opens a browser; this launcher is not an administrator, so it does the
# upload and opens the result. No paths are passed to the collector (they can
# hold spaces): it writes to its own "runs" folder, which is watched here.
$collectorDir = Join-Path $bundle 'app\collector'
$collectorRuns = Join-Path $collectorDir 'runs'
$script:checkRun = $null

function Test-CheckBusy {
    # One check, test or upload at a time ($script:checkRun). Asked again
    # after every question: the timer keeps ticking while a question is
    # open, and the monitor's load test result can take $script:checkRun
    # meanwhile (a new run would have replaced it, and its result was never
    # sent).
    if (-not $script:checkRun) { return $false }
    [System.Windows.Forms.MessageBox]::Show('A check or test is already running, or its result is being sent. Its window shows how far it is.', 'PC Doctor') | Out-Null
    return $true
}

function Start-Check([string]$Mode) {
    if (Test-CheckBusy) { return }
    $arguments = '-Mode Quick -NonInteractive'
    $limit = 15
    if ($Mode -eq 'Capture') {
        $go = [System.Windows.Forms.MessageBox]::Show(
            "Start your game first, then click OK.`n`nThe capture starts 15 seconds later and runs for 5 minutes while you play. Keep the game on screen.",
            'Game capture', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Information)
        if ($go -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $temps = [System.Windows.Forms.MessageBox]::Show(
            "Also read the CPU temperature?`n`nThat needs a small driver (PawnIO). It is installed for the capture and removed again afterwards.",
            'Game capture', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        $arguments = '-Mode Capture -Seconds 300 -StartDelay 15 -NonInteractive'
        if ($temps -eq [System.Windows.Forms.DialogResult]::Yes) { $arguments += ' -InstallTemperatureDriver' } else { $arguments += ' -NoTemperatureDriver' }
        $limit = 25
    }
    # The collector asks for administrator rights; it must not run as
    # administrator from files another account could have changed.
    if ($script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1') {
        Write-LauncherLog "check refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run its check as administrator from there.`n`nQuit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents), start it from there and check again. Your data stays where it is.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if (Test-CheckBusy) { return }
    $before = @()
    if (Test-Path -LiteralPath $collectorRuns) { $before = @(Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' | ForEach-Object { $_.FullName }) }
    Start-Process -FilePath (Join-Path $collectorDir 'PCDoctor.cmd') -ArgumentList $arguments -WorkingDirectory $collectorDir
    $script:checkRun = @{ before = $before; started = Get-Date; limit = $limit; zip = $null; size = -1; upload = $null; kind = 'check' }
    Write-LauncherLog "check started: $arguments"
    Update-Menu
}

function Get-ZipKind([string]$Name) {
    # Which kind of run wrote a zip in the runs folder, by its name (the
    # names the collector's scripts give them).
    if ($Name -like 'PCDoctor-memtest-*') { return 'memory' }
    if ($Name -like 'PCDoctor-disktest-*') { return 'disk' }
    if ($Name -like 'PCDoctor-nettest-*') { return 'network' }
    if ($Name -like 'PCDoctor-stress-*') { return 'stress' }
    return 'check'
}

function Get-TestNote([string]$Kind) {
    # The line under the buttons while a test runs; $null for other kinds.
    switch ($Kind) {
        'memory' { return Get-MemoryTestNote }
        'disk' { return Get-DiskTestNote }
        'network' { return Get-NetworkTestNote }
    }
    return $null
}

function Watch-Check {
    $job = $script:checkRun
    if (-not $job) { return }
    $what = 'The check'
    switch ($job.kind) {
        'memory' { $what = 'The memory test' }
        'disk' { $what = 'The disk test' }
        'network' { $what = 'The network test' }
        'stress' { $what = 'The load test' }
    }
    $note = Get-TestNote -Kind $job.kind
    if ($note -and -not $job.upload -and $script:ui) { $script:ui.checkNote.Text = $note }
    if ($job.upload) {
        if (-not $job.upload.task.IsCompleted) { return }
        $task = $job.upload.task
        $job.upload.stream.Dispose()
        $job.upload.client.Dispose()
        $script:checkRun = $null
        $answer = $null
        if ($task.Status -eq 'RanToCompletion' -and $task.Result.IsSuccessStatusCode) {
            try { $answer = $task.Result.Content.ReadAsStringAsync().Result | ConvertFrom-Json } catch { }
        }
        if ($answer -and $answer.run.id) {
            $script:lastCheck = "$(([string]$answer.run.verdict).ToUpperInvariant()): $($answer.run.headline)"
            Write-LauncherLog "check uploaded: $($answer.run.id)"
            if ($answer.share_key) { Start-Process "$script:url/r/$($answer.share_key)?sent=1" } else { Start-Process "$script:url/runs/$($answer.run.id)" }
        } else {
            $why = if ($task.Status -eq 'RanToCompletion') { "the server answered $([int]$task.Result.StatusCode)" } else { "$($task.Exception.InnerException.Message)" }
            Write-LauncherLog "check upload failed: $why"
            $script:lastCheck = "$what ran, but sending it to PC Doctor failed. Drop its zip on the Runs page instead."
            Start-Process explorer.exe -ArgumentList "/select,`"$($job.zip)`""
        }
        Update-Menu
        return
    }
    $minutes = ((Get-Date) - $job.started).TotalMinutes
    $gaveUp = $minutes -gt $job.limit
    if ($job.progress -and -not $job.zip) {
        # The memory, disk and network tests rewrite their progress file
        # ($memoryProgressFile, $diskProgressFile, $networkProgressFile)
        # every 2 seconds and delete it just before they write their zip.
        # Their window closed (or never got past the start) leaves no zip:
        # without this the buttons stayed off for the whole limit, hours.
        # Signs of life: the file written since the start. None for 15
        # minutes from the start (the Windows question, reading the specs,
        # preparing), or for 5 minutes after the last one, and it is over.
        # A test still writing it gets up to twice its limit: a network
        # test that loses pings takes 1.5 to 2.5 s a round instead of 1 s,
        # and a failing hard disk writes a 4 GB test file very slowly. Its
        # result was lost when the window gave up on it at the limit.
        $progress = Get-Item -LiteralPath $job.progress -Force -ErrorAction SilentlyContinue
        if ($progress -and $progress.LastWriteTime -gt $job.lastSign) { $job.lastSign = $progress.LastWriteTime; $job.seen = $true }
        $quiet = ((Get-Date) - $job.lastSign).TotalMinutes
        if ($job.seen) { $gaveUp = $quiet -gt 5 -or $minutes -gt 2 * $job.limit }
        else { $gaveUp = $gaveUp -or $quiet -gt 15 }
    }
    if ($gaveUp) {
        Write-LauncherLog "check gave up ($($job.kind)): no result zip appeared"
        $script:checkRun = $null
        $script:lastCheck = "$what did not finish (no result appeared). Its window may say why."
        Update-Menu
        return
    }
    if (-not $job.zip) {
        if (-not (Test-Path -LiteralPath $collectorRuns)) { return }
        # Each kind takes only its own zips: a memory, disk or network test
        # that finished after it was given up must not become the next
        # check's result, nor another test's.
        $new = Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' |
            Where-Object { $job.before -notcontains $_.FullName -and $_.LastWriteTime -ge $job.started.AddSeconds(-5) -and $_.Name -notlike 'PCDoctor-stress-*' } |
            Where-Object { (Get-ZipKind -Name $_.Name) -eq $job.kind } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($new) { $job.zip = $new.FullName }
        return
    }
    # Wait until the zip is finished: the same size twice and readable.
    # Gone again (Compress-Archive deletes a zip it could not finish): look
    # for another. Get-Item threw here on every tick until the limit, hours
    # for a memory test, with the buttons off.
    $item = Get-Item -LiteralPath $job.zip -Force -ErrorAction SilentlyContinue
    if (-not $item) { $job.zip = $null; $job.size = -1; return }
    $size = $item.Length
    if ($size -ne $job.size) { $job.size = $size; return }
    try { $stream = [System.IO.File]::Open($job.zip, 'Open', 'Read', 'None') } catch { return }
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromMinutes(5)
    $content = New-Object System.Net.Http.MultipartFormDataContent
    $file = New-Object System.Net.Http.StreamContent($stream)
    $file.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/zip')
    $content.Add($file, 'file', [System.IO.Path]::GetFileName($job.zip))
    $job.upload = @{ client = $client; stream = $stream; task = $client.PostAsync("$script:direct/api/runs", $content) }
    Update-Menu
}

# ---- "Memory test": the collector's Test-PCDoctorMemory.ps1 (through
# MemoryTest.cmd, which asks for administrator rights like PCDoctor.cmd), or
# Windows Memory Diagnostic at the next restart. The test writes its zip to
# the same "runs" folder, so Watch-Check uploads it and opens the result.
# While it runs it keeps one line of progress in runs\memory-test-progress.txt,
# shown in the window.
$memoryProgressFile = Join-Path $collectorRuns 'memory-test-progress.txt'

function Show-MemoryTestChoice {
    # 'Quick', 'Standard', 'Boot', or $null for Cancel.
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Memory test'
    $dialog.Icon = New-Object System.Drawing.Icon $iconFile
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $dialog.AutoSize = $true
    $dialog.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $dialog.BackColor = New-Colour 21 19 17
    $dialog.ForeColor = New-Colour 243 236 226
    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $panel.WrapContents = $false
    $panel.AutoSize = $true
    $panel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $panel.Padding = (New-Pad 24 20 24 16)
    $intro = New-Text 'Tests the RAM by writing patterns to most of the free memory and reading them back, on every CPU thread. Close other programs first; the PC is slow while it runs. Windows asks to allow it.' 0 $false
    $quick = New-Button 'Quick: one pass' $true
    $quick.DialogResult = [System.Windows.Forms.DialogResult]::Yes
    $standard = New-Button 'Standard: three passes' $false
    $standard.DialogResult = [System.Windows.Forms.DialogResult]::No
    $limits = New-Text 'A test inside Windows cannot reach the memory Windows itself uses, so a clean result is good evidence, not proof. Errors are strong evidence of a bad stick or slot, or of XMP/EXPO settings the PC cannot run.' 9 $true
    $boot = New-Button 'Windows memory test at next restart' $false
    $boot.DialogResult = [System.Windows.Forms.DialogResult]::Retry
    $bootNote = New-Text 'Windows Memory Diagnostic runs before Windows starts, so it also tests the memory Windows uses. The next Check this PC reads its result.' 9 $true
    $cancel = New-Button 'Cancel' $false
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    foreach ($control in @($intro, $quick, $standard, $limits, $boot, $bootNote, $cancel)) { $panel.Controls.Add($control) }
    $dialog.Controls.Add($panel)
    $dialog.AcceptButton = $quick
    $dialog.CancelButton = $cancel
    try {
        $answer = $dialog.ShowDialog($script:window)
    } finally { $dialog.Dispose() }
    switch ($answer) {
        ([System.Windows.Forms.DialogResult]::Yes) { return 'Quick' }
        ([System.Windows.Forms.DialogResult]::No) { return 'Standard' }
        ([System.Windows.Forms.DialogResult]::Retry) { return 'Boot' }
    }
    return $null
}

function Start-WindowsMemoryDiagnostic {
    # Windows' own test, mdsched.exe from System32. It has no documented
    # switch to book the test without its window, so it is opened and its
    # two buttons are explained first. Windows asks to allow it.
    $mdsched = Join-Path ([Environment]::SystemDirectory) 'mdsched.exe'
    if (-not (Test-Path -LiteralPath $mdsched -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show('Windows Memory Diagnostic (mdsched.exe) is not on this PC.', 'Memory test') | Out-Null
        return
    }
    $go = [System.Windows.Forms.MessageBox]::Show(
        "Windows Memory Diagnostic opens next (Windows asks to allow it). It has two buttons:`n`n- Restart now and check for problems: restarts at once, so save your work first.`n- Check for problems the next time I start my computer: waits for your next restart.`n`nThe test takes 10 to 30 minutes or more; F1 during the test offers the Extended test. Windows shows the result after you sign in and writes it to the event log. Run Check this PC afterwards: it reads the result from there.",
        'Memory test', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Information)
    if ($go -ne [System.Windows.Forms.DialogResult]::OK) { return }
    try {
        Start-Process -FilePath $mdsched -WorkingDirectory ([Environment]::SystemDirectory) -ErrorAction Stop
        Write-LauncherLog 'memory test: opened Windows Memory Diagnostic'
    } catch {
        # Most often: No in the Windows question.
        Write-LauncherLog "memory test: Windows Memory Diagnostic did not open: $($_.Exception.Message)"
    }
}

function Start-MemoryTest {
    if (Test-CheckBusy) { return }
    $choice = Show-MemoryTestChoice
    if (-not $choice) { return }
    if ($choice -eq 'Boot') { Start-WindowsMemoryDiagnostic; return }
    $launcher = Join-Path $collectorDir 'MemoryTest.cmd'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show("The memory test is not in this copy of PC Doctor ($launcher is missing).", 'PC Doctor') | Out-Null
        return
    }
    # The same guard as Check this PC: it runs as administrator.
    if ($script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1') {
        Write-LauncherLog "memory test refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run its memory test as administrator from there.`n`nQuit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents), start it from there and try again. Your data stays where it is.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if (Test-CheckBusy) { return }
    $before = @()
    if (Test-Path -LiteralPath $collectorRuns) { $before = @(Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' | ForEach-Object { $_.FullName }) }
    Remove-Item -LiteralPath $memoryProgressFile -Force -ErrorAction SilentlyContinue
    $arguments = "-Duration $choice -NonInteractive"
    Start-Process -FilePath $launcher -ArgumentList $arguments -WorkingDirectory $collectorDir
    # Generous limits: a slow PC with a lot of RAM takes long.
    $limit = $(if ($choice -eq 'Standard') { 600 } else { 180 })
    $script:checkRun = @{ before = $before; started = Get-Date; limit = $limit; zip = $null; size = -1; upload = $null; kind = 'memory'; lastSign = Get-Date; progress = $memoryProgressFile }
    Write-LauncherLog "memory test started: $arguments"
    Update-Menu
}

function Read-ProgressLine([string]$Path) {
    # A test's own progress line, if it has written one: printable ASCII
    # only, and short, since another program could have written the file.
    $line = $null
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $line = [string](Get-Content -LiteralPath $Path -TotalCount 1 -ErrorAction Stop)
            $line = ($line -replace '[^\x20-\x7E]', '').Trim()
            if ($line.Length -gt 120) { $line = $line.Substring(0, 120) }
        }
    } catch { $line = $null }
    return $line
}

function Get-MemoryTestNote {
    $line = Read-ProgressLine $memoryProgressFile
    if ($line) { return "Memory test: $line. Q or Esc in its window stops it early; the result so far is kept." }
    return 'Memory test: running in its own window (Windows asks to allow it first). The result opens here when it is done.'
}

# ---- "Disk test": the collector's Test-PCDoctorDisk.ps1 (through
# DiskTest.cmd, which asks for administrator rights like the memory test):
# speed, latency and a read-back check on a test file on one drive, plus the
# drive's health. Its zip (PCDoctor-disktest-...) lands in the same "runs"
# folder and Watch-Check uploads it. Progress: runs\disk-test-progress.txt.
$diskProgressFile = Join-Path $collectorRuns 'disk-test-progress.txt'

function Get-FixedDrives {
    # The drive letters of this PC's own drives that are ready: "C", "D", ...
    $letters = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($info in [System.IO.DriveInfo]::GetDrives()) {
            if ([string]$info.DriveType -eq 'Fixed' -and $info.IsReady) { $letters.Add($info.Name.Substring(0, 1).ToUpperInvariant()) }
        }
    } catch { Write-LauncherLog "disk test: drives not listed: $($_.Exception.Message)" }
    return , $letters.ToArray()
}

function Show-DiskTestChoice {
    # @{ drive = 'C'; size = 1024 }, or $null for Cancel.
    $drives = Get-FixedDrives
    if ($drives.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('No drive of this PC is ready to test.', 'Disk test') | Out-Null
        return $null
    }
    $system = 'C'
    if ($env:SystemDrive) { $system = $env:SystemDrive.Substring(0, 1).ToUpperInvariant() }
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Disk test'
    $dialog.Icon = New-Object System.Drawing.Icon $iconFile
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $dialog.AutoSize = $true
    $dialog.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $dialog.BackColor = New-Colour 21 19 17
    $dialog.ForeColor = New-Colour 243 236 226
    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $panel.WrapContents = $false
    $panel.AutoSize = $true
    $panel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $panel.Padding = (New-Pad 24 20 24 16)
    $intro = New-Text 'Measures how fast a drive reads and writes, and checks that what it wrote reads back the same, with a test file that is deleted afterwards. It also reads the drive''s health. Windows asks to allow it.' 0 $false
    $pick = New-Text 'Drive to test:' 0 $false
    $list = New-Object System.Windows.Forms.ComboBox
    $list.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $list.Width = Px 120
    foreach ($letter in $drives) { [void]$list.Items.Add("$($letter):") }
    $index = [Array]::IndexOf($drives, $system)
    $list.SelectedIndex = $(if ($index -ge 0) { $index } else { 0 })
    $small = New-Button 'Test with 1 GB' $true
    $small.DialogResult = [System.Windows.Forms.DialogResult]::Yes
    $large = New-Button 'Test with 4 GB (more exact)' $false
    $large.DialogResult = [System.Windows.Forms.DialogResult]::No
    $note = New-Text 'The drive needs three times the test file plus 5 GB free. Close other programs for a fair result.' 9 $true
    $cancel = New-Button 'Cancel' $false
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    foreach ($control in @($intro, $pick, $list, $small, $large, $note, $cancel)) { $panel.Controls.Add($control) }
    $dialog.Controls.Add($panel)
    $dialog.AcceptButton = $small
    $dialog.CancelButton = $cancel
    try {
        $answer = $dialog.ShowDialog($script:window)
        $drive = $drives[[Math]::Max(0, $list.SelectedIndex)]
    } finally { $dialog.Dispose() }
    switch ($answer) {
        ([System.Windows.Forms.DialogResult]::Yes) { return @{ drive = $drive; size = 1024 } }
        ([System.Windows.Forms.DialogResult]::No) { return @{ drive = $drive; size = 4096 } }
    }
    return $null
}

function Start-DiskTest {
    if (Test-CheckBusy) { return }
    $launcher = Join-Path $collectorDir 'DiskTest.cmd'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show("The disk test is not in this copy of PC Doctor ($launcher is missing).", 'PC Doctor') | Out-Null
        return
    }
    # The same guard as Check this PC: it runs as administrator.
    if ($script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1') {
        Write-LauncherLog "disk test refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run its disk test as administrator from there.`n`nQuit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents), start it from there and try again. Your data stays where it is.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $choice = Show-DiskTestChoice
    if (-not $choice) { return }
    if (Test-CheckBusy) { return }
    $before = @()
    if (Test-Path -LiteralPath $collectorRuns) { $before = @(Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' | ForEach-Object { $_.FullName }) }
    Remove-Item -LiteralPath $diskProgressFile -Force -ErrorAction SilentlyContinue
    $arguments = "-Drive $($choice.drive) -SizeMB $($choice.size) -NonInteractive"
    Start-Process -FilePath $launcher -ArgumentList $arguments -WorkingDirectory $collectorDir
    # Generous: writing a 4 GB file on a failing hard disk takes long. The
    # progress file ends it sooner when the window was closed.
    $limit = $(if ($choice.size -gt 1024) { 90 } else { 45 })
    $script:checkRun = @{ before = $before; started = Get-Date; limit = $limit; zip = $null; size = -1; upload = $null; kind = 'disk'; lastSign = Get-Date; progress = $diskProgressFile }
    Write-LauncherLog "disk test started: $arguments"
    Update-Menu
}

function Get-DiskTestNote {
    $line = Read-ProgressLine $diskProgressFile
    if ($line) { return "Disk test: $line. Q or Esc in its window stops it early; the result so far is kept." }
    return 'Disk test: running in its own window (Windows asks to allow it first). The result opens here when it is done.'
}

# ---- "Network test": the collector's Test-PCDoctorNetwork.ps1 (through
# NetworkTest.cmd). It needs no administrator rights, so Windows does not
# ask. It pings the router, 1.1.1.1 and 8.8.8.8 once a second, times DNS and
# reads the Wi-Fi signal. Its zip (PCDoctor-nettest-...) lands in the same
# "runs" folder. Progress: runs\network-test-progress.txt.
$networkProgressFile = Join-Path $collectorRuns 'network-test-progress.txt'

function Show-NetworkTestChoice {
    # The test's length in seconds, or 0 for Cancel.
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Network test'
    $dialog.Icon = New-Object System.Drawing.Icon $iconFile
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $dialog.AutoSize = $true
    $dialog.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $dialog.BackColor = New-Colour 21 19 17
    $dialog.ForeColor = New-Colour 243 236 226
    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $panel.WrapContents = $false
    $panel.AutoSize = $true
    $panel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $panel.Padding = (New-Pad 24 20 24 16)
    $intro = New-Text 'For "the internet is slow" and "the Wi-Fi drops": pings the router and two public servers once a second, times a few DNS lookups and reads the Wi-Fi signal. It downloads nothing and changes nothing.' 0 $false
    $short = New-Button '2 minutes: a quick look' $true
    $short.DialogResult = [System.Windows.Forms.DialogResult]::Yes
    $medium = New-Button '10 minutes: catch drops' $false
    $medium.DialogResult = [System.Windows.Forms.DialogResult]::No
    $long = New-Button '30 minutes' $false
    $long.DialogResult = [System.Windows.Forms.DialogResult]::Retry
    $note = New-Text 'Run it where and when the problem happens. On Windows 11 the Wi-Fi signal is only read when Location is on for desktop apps.' 9 $true
    $cancel = New-Button 'Cancel' $false
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    foreach ($control in @($intro, $short, $medium, $long, $note, $cancel)) { $panel.Controls.Add($control) }
    $dialog.Controls.Add($panel)
    $dialog.AcceptButton = $short
    $dialog.CancelButton = $cancel
    try {
        $answer = $dialog.ShowDialog($script:window)
    } finally { $dialog.Dispose() }
    switch ($answer) {
        ([System.Windows.Forms.DialogResult]::Yes) { return 120 }
        ([System.Windows.Forms.DialogResult]::No) { return 600 }
        ([System.Windows.Forms.DialogResult]::Retry) { return 1800 }
    }
    return 0
}

function Start-NetworkTest {
    if (Test-CheckBusy) { return }
    $launcher = Join-Path $collectorDir 'NetworkTest.cmd'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        [System.Windows.Forms.MessageBox]::Show("The network test is not in this copy of PC Doctor ($launcher is missing).", 'PC Doctor') | Out-Null
        return
    }
    # Not elevated, but still nothing is run from files another account
    # could have changed.
    if ($script:openFolder) {
        Write-LauncherLog "network test refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run its network test from there.`n`nQuit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents), start it from there and try again. Your data stays where it is.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $seconds = Show-NetworkTestChoice
    if ($seconds -le 0) { return }
    if (Test-CheckBusy) { return }
    $before = @()
    if (Test-Path -LiteralPath $collectorRuns) { $before = @(Get-ChildItem -LiteralPath $collectorRuns -Filter '*.zip' | ForEach-Object { $_.FullName }) }
    Remove-Item -LiteralPath $networkProgressFile -Force -ErrorAction SilentlyContinue
    $arguments = "-Seconds $seconds -NonInteractive"
    Start-Process -FilePath $launcher -ArgumentList $arguments -WorkingDirectory $collectorDir
    # The test's own length plus reading the specs and the DNS lookups.
    $limit = [int]($seconds / 60) + 15
    $script:checkRun = @{ before = $before; started = Get-Date; limit = $limit; zip = $null; size = -1; upload = $null; kind = 'network'; lastSign = Get-Date; progress = $networkProgressFile }
    Write-LauncherLog "network test started: $arguments"
    Update-Menu
}

function Get-NetworkTestNote {
    $line = Read-ProgressLine $networkProgressFile
    if ($line) { return "Network test: $line. Q or Esc in its window stops it early; the result so far is kept." }
    return 'Network test: running in its own window. The result opens here when it is done.'
}

# ---- "Save event logs": the Windows event logs (System, Application,
# Setup) as .evtx files for Event Viewer, in a new folder in the collector's
# runs folder, which opens afterwards. They hold user names and program
# paths, so they stay on this PC: never in a run, never uploaded. The
# collector does the saving (-EventLogsOnly), as administrator like a check.
function Save-EventLogs {
    $choice = [System.Windows.Forms.MessageBox]::Show(
        "Save this PC's Windows event logs (System, Application and Setup) as files for Event Viewer?`n`nYes: the last 30 days`nNo: the whole logs (can take a while and be large)`n`nThe files stay on this PC, in a new folder that opens when they are saved. They hold user names, program and file paths: PC Doctor never puts them in a run and never uploads them. Do not send them to anyone you would not show this PC to.",
        'Save event logs', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($choice -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
    if ($script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1') {
        Write-LauncherLog "event logs refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run as administrator from there. Move the PCDoctor folder into your own folders (for example Documents) and try again.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $arguments = '-EventLogsOnly -EventDays 30'
    if ($choice -eq [System.Windows.Forms.DialogResult]::No) { $arguments = '-EventLogsOnly -WholeEventLogs' }
    Start-Process -FilePath (Join-Path $collectorDir 'PCDoctor.cmd') -ArgumentList $arguments -WorkingDirectory $collectorDir
    Write-LauncherLog "event logs: $arguments"
}

# ---- "Monitor this PC" and "CPU load test": the collector's monitor
# (Watch-PCDoctor.ps1) runs as administrator in its own window and sends its
# readings to a live session on this server; the live page opens here, in
# the browser, from this window (never from the administrator one). A load
# test the monitor finishes is saved as a run in the collector's runs folder
# (PCDoctor-stress-*.zip), which is uploaded from here like a check.
$script:monitorRun = $null
# Two lines at most, as the window must fit a 150% screen.
$script:monitorIdleNote = 'Monitor: live temperatures, clocks and power in your browser. CPU load test: every thread at full load, checked for errors.'

function New-LiveSession([string]$Label) {
    # Only this window has the key, and the server takes it only from this PC.
    $body = @{ label = $Label } | ConvertTo-Json -Compress
    return Invoke-RestMethod -Method Post -Uri "$script:direct/api/live/launcher" -Headers @{ 'X-PCDoctor-Launcher-Key' = $script:launcherKey } `
        -Body $body -ContentType 'application/json' -TimeoutSec 10 -UseBasicParsing
}

function Show-LoadTestDialog {
    # How long, and CPU only or a power test. $null when cancelled.
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'CPU load test'
    $form.Icon = New-Object System.Drawing.Icon $iconFile
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.AutoSize = $true
    $form.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $panel.WrapContents = $false
    $panel.AutoSize = $true
    $panel.Padding = (New-Pad 16 14 16 12)
    $intro = New-Object System.Windows.Forms.Label
    $intro.Text = "Puts every CPU thread at full load and checks every result for calculation errors, while the monitor shows temperatures, clocks and power on the live page. When it ends, the diagnosis (heat, throttling, errors, score) opens in your browser."
    $intro.AutoSize = $true
    $intro.MaximumSize = New-Object System.Drawing.Size((Px 380), 0)
    $intro.Margin = (New-Pad 0 0 0 10)
    $lengthLabel = New-Object System.Windows.Forms.Label
    $lengthLabel.Text = 'How long:'
    $lengthLabel.AutoSize = $true
    $minutes = @(1, 2, 5, 10, 15, 30)
    $length = New-Object System.Windows.Forms.ComboBox
    $length.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    foreach ($m in $minutes) { [void]$length.Items.Add($(if ($m -eq 1) { '1 minute' } else { "$m minutes" })) }
    $length.SelectedIndex = 2
    $length.Width = Px 160
    $length.Margin = (New-Pad 0 2 0 10)
    $cpu = New-Object System.Windows.Forms.RadioButton
    $cpu.Text = 'CPU load test'
    $cpu.AutoSize = $true
    $cpu.Checked = $true
    $power = New-Object System.Windows.Forms.RadioButton
    $power.Text = 'Power test: the same CPU load, and you start the graphics load test on the live page at the same time'
    $power.AutoSize = $true
    $power.MaximumSize = New-Object System.Drawing.Size((Px 380), 0)
    $power.Margin = (New-Pad 3 2 0 12)
    $buttons = New-Object System.Windows.Forms.FlowLayoutPanel
    $buttons.AutoSize = $true
    # Sized for the screen: a plain Button is 75 x 23 pixels at any DPI, and
    # its 10 pt text did not fit at 125% or 150%.
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Start'
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $ok.AutoSize = $true
    $ok.MinimumSize = New-Object System.Drawing.Size((Px 96), (Px 32))
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancel.AutoSize = $true
    $cancel.MinimumSize = New-Object System.Drawing.Size((Px 96), (Px 32))
    $buttons.Controls.Add($ok)
    $buttons.Controls.Add($cancel)
    foreach ($control in @($intro, $lengthLabel, $length, $cpu, $power, $buttons)) { $panel.Controls.Add($control) }
    $form.Controls.Add($panel)
    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    try {
        if ($form.ShowDialog($script:window) -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
        return @{ Seconds = 60 * $minutes[$length.SelectedIndex]; Kind = $(if ($power.Checked) { 'Power' } else { 'Cpu' }) }
    } finally { $form.Dispose() }
}

function Start-Monitor {
    # $Test: '' (monitor only), 'Cpu' or 'Power'. $Temps: $true/$false, or
    # $null to ask. $Extra: more arguments for the monitor (the CI check).
    param([string]$Test = '', [int]$Seconds = 300, $Temps = $null, [string]$Extra = '')
    if ($script:monitorRun) {
        if ($script:monitorRun.orphaned) {
            # Its session ended with the server it was opened on.
            [System.Windows.Forms.MessageBox]::Show('PC Doctor restarted its server, so the running monitor''s live page ended. Press Q in the monitor''s window to stop it, then start it again here.', 'PC Doctor') | Out-Null
        } elseif ($Test) {
            [System.Windows.Forms.MessageBox]::Show('The monitor is already running. Press L in its window for a CPU load test, or P for a power test.', 'PC Doctor') | Out-Null
        } else {
            Start-Process "$script:url/live/$($script:monitorRun.session)"
        }
        return
    }
    # The monitor runs as administrator: never from files another account
    # could have changed (as for Check this PC).
    if ($script:openFolder -and $env:PCDOCTOR_NO_ELEVATE -ne '1') {
        Write-LauncherLog "monitor refused: other accounts can change $script:openFolder"
        [System.Windows.Forms.MessageBox]::Show(
            "Other accounts on this PC can change the files in`n$script:openFolder`n`nso PC Doctor will not run its monitor as administrator from there.`n`nQuit PC Doctor, move the whole PCDoctor folder into your own folders (for example Documents), start it from there and try again. Your data stays where it is.",
            'PC Doctor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if ($null -eq $Temps) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Also read the CPU temperature?`n`nThat needs a small driver (PawnIO). It is installed while the monitor runs and removed again when you stop it (Q in its window), also if you close the window.",
            'Monitor this PC', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($answer -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
        $Temps = ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
    }
    $label = 'Monitor this PC'
    if ($Test -eq 'Cpu') { $label = 'CPU load test' } elseif ($Test -eq 'Power') { $label = 'Power test' }
    try {
        $session = New-LiveSession $label
    } catch {
        Write-LauncherLog "monitor: no live session: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("PC Doctor could not start a live session:`n`n$($_.Exception.Message)", 'PC Doctor') | Out-Null
        return
    }
    $id = [string]$session.id
    $path = [string]$session.samples_path
    if ($id -cnotmatch '^[0-9a-f]{16}\z' -or $path -cnotmatch '^/api/live/[A-Za-z0-9_-]{16,128}/samples\z') {
        Write-LauncherLog 'monitor: the server gave an unexpected live session'
        return
    }
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $collectorDir 'Watch-PCDoctor.ps1') + '" -LiveUrl ' + $script:direct + $path
    if ($Temps) { $arguments += ' -InstallTemperatureDriver' } else { $arguments += ' -NoTemperatureDriver' }
    if ($Test) { $arguments += " -LoadTest $Test -LoadSeconds $Seconds" }
    if ($Extra) { $arguments += " $Extra" }
    $seen = @()
    if (Test-Path -LiteralPath $collectorRuns) { $seen = @(Get-ChildItem -LiteralPath $collectorRuns -Filter 'PCDoctor-stress-*.zip' | ForEach-Object { $_.FullName }) }
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    try {
        if ($env:PCDOCTOR_NO_ELEVATE -eq '1') {
            $process = Start-Process -FilePath $powershell -ArgumentList $arguments -WorkingDirectory $collectorDir -PassThru -ErrorAction Stop
        } else {
            $process = Start-Process -FilePath $powershell -Verb RunAs -ArgumentList $arguments -WorkingDirectory $collectorDir -PassThru -ErrorAction Stop
        }
    } catch {
        Write-LauncherLog "monitor not started: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show('The monitor did not start: Windows did not get permission to run it as administrator.', 'PC Doctor') | Out-Null
        return
    }
    $script:monitorRun = @{ process = $process; session = $id; seen = $seen; started = Get-Date }
    Write-LauncherLog "monitor started (test: $(if ($Test) { "$Test $Seconds s" } else { 'none' }); temperature driver: $Temps)"
    # The live page opens from this window, not from the administrator one.
    Start-Process "$script:url/live/$id"
    Update-Menu
}

function Start-LoadTest {
    # One check, test or upload at a time ($script:checkRun); the monitor
    # itself is tracked on its own ($script:monitorRun), one at a time.
    if (Test-CheckBusy) { return }
    if ($script:monitorRun) {
        [System.Windows.Forms.MessageBox]::Show('The monitor is already running. Press L in its window for a CPU load test, or P for a power test.', 'PC Doctor') | Out-Null
        return
    }
    $choice = Show-LoadTestDialog
    if ($choice) { Start-Monitor -Test $choice.Kind -Seconds $choice.Seconds }
}

function Watch-Monitor {
    # A load test the monitor saved: hand its zip to the check upload
    # (Watch-Check), which sends it and opens the diagnosis. The monitor is
    # forgotten once its window has closed and nothing is left to send.
    $run = $script:monitorRun
    if (-not $run) { return }
    $ended = $true
    try { $ended = $run.process.HasExited } catch { }
    if (-not $script:checkRun -and (Test-Path -LiteralPath $collectorRuns)) {
        $new = Get-ChildItem -LiteralPath $collectorRuns -Filter 'PCDoctor-stress-*.zip' |
            Where-Object { $run.seen -notcontains $_.FullName -and $_.LastWriteTime -ge $run.started.AddSeconds(-5) } |
            Sort-Object LastWriteTime | Select-Object -First 1
        if ($new) {
            $run.seen += $new.FullName
            Write-LauncherLog 'monitor: a load test result appeared'
            $script:checkRun = @{ before = @(); started = Get-Date; limit = 10; zip = $new.FullName; size = -1; upload = $null; kind = 'stress' }
            Update-Menu
            return
        }
    }
    if ($ended -and -not $script:checkRun) {
        Write-LauncherLog 'monitor ended'
        $script:monitorRun = $null
        Update-Menu
    }
}

function Remove-Data([bool]$Backup, [string]$ShortcutRoot, [string]$BackupDir) {
    # Deletes everything PC Doctor keeps on this PC: the data folder (account,
    # runs, photos, work log, settings, logs) and its shortcuts. The server
    # must be stopped first. With $Backup, the data folder is zipped into
    # $BackupDir (Documents) first, and nothing is deleted if that fails.
    # Returns the backup's path, or $null.
    $leaf = Split-Path -Leaf $homeDir
    if (-not $env:PCDOCTOR_HOME -and $leaf -ne 'PC Doctor') { throw "Refusing to delete '$homeDir': not the PC Doctor folder." }
    $saved = $null
    if ($Backup -and (Test-Path -LiteralPath $dataDir)) {
        if (-not $BackupDir) { $BackupDir = [Environment]::GetFolderPath('MyDocuments') }
        $saved = Join-Path $BackupDir ("PC Doctor backup {0}.zip" -f (Get-Date -Format 'yyyy-MM-dd HHmm'))
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::CreateFromDirectory($dataDir, $saved)
    }
    $paths = Get-ShortcutPaths $ShortcutRoot
    foreach ($kind in @('desktop', 'menu', 'startup')) {
        $path = $paths[$kind]
        if (-not (Test-Path -LiteralPath $path)) { continue }
        # Only our own shortcuts: they start this bundle's pythonw.
        $target = (New-Object -ComObject WScript.Shell).CreateShortcut($path).TargetPath
        if ($target -like '*\python\pythonw.exe') { Remove-Item -LiteralPath $path -Force }
    }
    # The server can take a moment to let go of its files.
    foreach ($try in 1..10) {
        try {
            if (Test-Path -LiteralPath $homeDir) { Remove-Item -LiteralPath $homeDir -Recurse -Force -ErrorAction Stop }
            break
        } catch {
            if ($try -eq 10) { throw "Could not delete '$homeDir': $($_.Exception.Message)" }
            Start-Sleep -Seconds 1
        }
    }
    return $saved
}

function Remove-PCDoctor {
    $warning = [System.Windows.Forms.MessageBoxIcon]::Warning
    $sure = [System.Windows.Forms.MessageBox]::Show(
        "Remove PC Doctor from this PC?`n`nThis deletes your master account, every run, photo and work-log entry, and the settings (all of $homeDir), and the PC Doctor shortcuts. It cannot be undone.",
        'Remove PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNo, $warning, [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
    if ($sure -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $copy = [System.Windows.Forms.MessageBox]::Show(
        "Keep a copy first?`n`nYes: everything is saved as one zip in your Documents folder before it is deleted (unzip it into $dataDir to get it back).`nNo: delete without a copy.",
        'Remove PC Doctor', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($copy -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
    $script:timer.Stop()
    Stop-Server
    try {
        $saved = Remove-Data -Backup ($copy -eq [System.Windows.Forms.DialogResult]::Yes) -ShortcutRoot '' -BackupDir ''
    } catch {
        [System.Windows.Forms.MessageBox]::Show("PC Doctor was not removed:`n`n$($_.Exception.Message)`n`nNothing was deleted that could not be deleted; start PC Doctor again to keep using it.", 'Remove PC Doctor') | Out-Null
        Exit-Tray
        return
    }
    $done = 'PC Doctor is removed from this PC.'
    if ($saved) { $done += "`n`nYour copy: $saved" }
    $done += "`n`nLast step: delete the PCDoctor folder you unzipped (it opens now). It cannot delete itself while it is running."
    [System.Windows.Forms.MessageBox]::Show($done, 'Remove PC Doctor') | Out-Null
    Start-Process explorer.exe -ArgumentList "/select,`"$bundle`""
    Exit-Tray
}

function Update-Menu {
    $running = $script:state -eq 'running'
    $down = $script:state -eq 'stopped' -or $script:state -eq 'failed'
    $lan = [bool]$script:settings.lan
    $startup = Test-Path -LiteralPath (Get-ShortcutPaths).startup
    $script:items.lan.Checked = $lan
    $script:items.address.Visible = $lan
    $script:items.startup.Checked = $startup
    $script:items.restart.Visible = $down
    $script:items.open.Enabled = $running
    if ($script:ui) {
        $script:ui.status.Text = switch ($script:state) {
            'starting' { 'Starting...' }
            'running' { "Running at $script:url" }
            'failed' { 'It did not start. Open the log to see why, then start it again.' }
            default { 'Stopped. Start it again, or open the log to see why.' }
        }
        $script:ui.open.Enabled = $running
        $checking = [bool]$script:checkRun
        # Left on even when the folder is open to others: a click says why.
        $script:ui.quick.Enabled = $running -and -not $checking
        $script:ui.capture.Enabled = $running -and -not $checking
        $script:ui.memory.Enabled = $running -and -not $checking
        $script:ui.disk.Enabled = $running -and -not $checking
        $script:ui.network.Enabled = $running -and -not $checking
        $monitoring = [bool]$script:monitorRun
        $script:ui.monitor.Enabled = $running
        $script:ui.monitor.Text = if ($monitoring) { 'Show the live page' } else { 'Monitor this PC' }
        $script:ui.loadTest.Enabled = $running -and -not $checking
        $script:ui.monitorNote.Text = if ($monitoring -and $script:monitorRun.orphaned) { 'PC Doctor restarted, so the monitor''s live page ended. Press Q in its window, then start it again.' }
            elseif ($monitoring) { 'The monitor runs in its own window: L there for a CPU load test, P for a power test, Q to stop.' }
            else { $script:monitorIdleNote }
        $script:ui.checkNote.Text = if ($checking -and $script:checkRun.upload) { 'Sending the result to PC Doctor. The diagnosis opens in your browser in a moment.' }
            elseif ($checking -and (Get-TestNote -Kind $script:checkRun.kind)) { Get-TestNote -Kind $script:checkRun.kind }
            elseif ($checking -and $script:checkRun.kind -eq 'stress') { 'The load test is done. Sending its result to PC Doctor ...' }
            elseif ($checking) { 'Checking this PC. Its window shows how far it is (Windows asks to allow it first). The diagnosis opens here when it is done.' }
            elseif ($script:lastCheck) { "Last check: $script:lastCheck" }
            else { 'Check this PC: about a minute, for crashes, shutdowns and failing drives. Game capture: 5 minutes while you play, for stutter and heat.' }
        $script:ui.restart.Visible = $down
        $script:ui.lan.Checked = $lan
        $addresses = @()
        if ($lan -and $running) { $addresses = @(Get-LanAddresses) }
        $script:ui.address.Visible = $lan -and $running
        $script:ui.address.Text = if ($addresses) { "On the other PC, open  $($addresses -join '   ')  in its browser, download the collector there and run it. Say yes when it asks to send the result: it comes back here and opens on that PC." } else { 'No network address found. Is this PC connected?' }
        $script:ui.copy.Visible = $lan -and $running -and [bool]$addresses
        $public = @()
        if ($lan -and $running) { $public = @(Get-PublicNetworks) }
        $script:ui.lanWarn.Visible = [bool]$public
        if ($public) {
            $script:ui.lanWarn.Text = "Windows treats the network `"$($public[0])`" as public, so it keeps other PCs out. If it is your home or shop network: open Settings > Network & internet, then Wi-Fi or Ethernet, then this network's properties, and set Network profile type to Private network."
        }
        $script:ui.startup.Checked = $startup
    }
}

# Windows PowerShell is not marked as DPI aware, so on a 125% or 150% screen
# Windows stretches the window and it looks blurry. Say we handle DPI, then
# scale the fixed pixel sizes below ourselves (fonts in points scale anyway).
$script:scale = 1.0
function Set-DpiAware {
    try {
        Add-Type -Namespace PCDoctor -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction Stop
        [void][PCDoctor.Dpi]::SetProcessDPIAware()
        $graphics = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
        try { if ($graphics.DpiX -ge 96) { $script:scale = $graphics.DpiX / 96.0 } } finally { $graphics.Dispose() }
    } catch { Write-LauncherLog "dpi: $($_.Exception.Message)" }
}

function Px([int]$Pixels) { return [int][Math]::Round($Pixels * $script:scale) }

function New-Pad([int]$Left, [int]$Top, [int]$Right, [int]$Bottom) {
    return New-Object System.Windows.Forms.Padding((Px $Left), (Px $Top), (Px $Right), (Px $Bottom))
}

function New-Colour([int]$R, [int]$G, [int]$B) { [System.Drawing.Color]::FromArgb($R, $G, $B) }

function New-Button([string]$Text, [bool]$Primary) {
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Text
    $button.Width = Px 380
    $button.Height = Px 40
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    $button.Margin = (New-Pad 0 0 0 8)
    if ($Primary) {
        $button.BackColor = New-Colour 240 102 31
        $button.ForeColor = New-Colour 20 10 4
        $button.FlatAppearance.BorderColor = New-Colour 240 102 31
        $button.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 10.5)
    } else {
        $button.BackColor = New-Colour 42 39 35
        $button.ForeColor = New-Colour 243 236 226
        $button.FlatAppearance.BorderColor = New-Colour 70 65 59
    }
    return $button
}

function New-Text([string]$Text, [int]$Size, [bool]$Muted) {
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.AutoSize = $true
    $label.MaximumSize = New-Object System.Drawing.Size((Px 380), 0)
    $label.Margin = (New-Pad 0 0 0 10)
    if ($Size) { $label.Font = New-Object System.Drawing.Font('Segoe UI', $Size) }
    if ($Muted) { $label.ForeColor = New-Colour 155 145 135 }
    return $label
}

function New-Check([string]$Text) {
    $box = New-Object System.Windows.Forms.CheckBox
    $box.Text = $Text
    $box.AutoSize = $true
    $box.MaximumSize = New-Object System.Drawing.Size((Px 380), 0)
    # The launcher sets the tick itself, after asking or failing.
    $box.AutoCheck = $false
    $box.Margin = (New-Pad 0 6 0 6)
    $box.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $box
}

function New-Link([string]$Text) {
    $link = New-Object System.Windows.Forms.LinkLabel
    $link.Text = $Text
    $link.AutoSize = $true
    $link.LinkColor = New-Colour 255 141 82
    $link.ActiveLinkColor = New-Colour 255 141 82
    $link.Margin = (New-Pad 0 0 18 0)
    return $link
}

function Open-Logs {
    foreach ($file in @($logFile, $launcherLog)) {
        if (Test-Path -LiteralPath $file) { Start-Process notepad.exe -ArgumentList "`"$file`"" }
    }
}

function New-Window {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'PC Doctor'
    $form.Icon = New-Object System.Drawing.Icon $iconFile
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
    $form.MaximizeBox = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    # Sized to what it shows by Set-WindowFit (not AutoSize, which let it run
    # off the bottom of a 150% screen with no way to reach Quit): taller
    # than the screen, it scrolls.
    $form.AutoScroll = $true
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $form.BackColor = New-Colour 21 19 17
    $form.ForeColor = New-Colour 243 236 226

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $panel.WrapContents = $false
    $panel.AutoSize = $true
    $panel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $panel.Padding = (New-Pad 24 20 24 16)

    $ui = @{}
    $title = New-Text 'PC Doctor' 15 $false
    $title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 15)
    $title.Margin = (New-Pad 0 0 0 2)
    $ui.status = New-Text 'Starting...' 0 $true
    $ui.status.Margin = (New-Pad 0 0 0 16)
    $ui.open = New-Button 'Open PC Doctor' $true
    $ui.open.add_Click({ Invoke-Safely { Open-Dashboard } })
    $ui.checkRow = New-Object System.Windows.Forms.FlowLayoutPanel
    $ui.checkRow.AutoSize = $true
    $ui.checkRow.Margin = (New-Pad 0 0 0 0)
    $ui.quick = New-Button 'Check this PC' $false
    $ui.quick.Width = Px 186
    $ui.quick.add_Click({ Invoke-Safely { Start-Check 'Quick' } })
    $ui.capture = New-Button 'Game capture' $false
    $ui.capture.Width = Px 186
    $ui.capture.Margin = (New-Pad 8 0 0 8)
    $ui.capture.add_Click({ Invoke-Safely { Start-Check 'Capture' } })
    $ui.checkRow.Controls.Add($ui.quick)
    $ui.checkRow.Controls.Add($ui.capture)
    # Memory test and Save event logs side by side, as the window must fit a
    # 150% screen (1080 pixels high, less the taskbar).
    $ui.toolsRow = New-Object System.Windows.Forms.FlowLayoutPanel
    $ui.toolsRow.AutoSize = $true
    $ui.toolsRow.Margin = (New-Pad 0 0 0 0)
    $ui.memory = New-Button 'Memory test' $false
    $ui.memory.Width = Px 186
    $ui.memory.add_Click({ Invoke-Safely { Start-MemoryTest } })
    $ui.eventLogs = New-Button 'Save event logs' $false
    $ui.eventLogs.Width = Px 186
    $ui.eventLogs.Margin = (New-Pad 8 0 0 8)
    $ui.eventLogs.add_Click({ Invoke-Safely { Save-EventLogs } })
    $ui.toolsRow.Controls.Add($ui.memory)
    $ui.toolsRow.Controls.Add($ui.eventLogs)
    # Disk test and Network test side by side, under them.
    $ui.testRow = New-Object System.Windows.Forms.FlowLayoutPanel
    $ui.testRow.AutoSize = $true
    $ui.testRow.Margin = (New-Pad 0 0 0 0)
    $ui.disk = New-Button 'Disk test' $false
    $ui.disk.Width = Px 186
    $ui.disk.add_Click({ Invoke-Safely { Start-DiskTest } })
    $ui.network = New-Button 'Network test' $false
    $ui.network.Width = Px 186
    $ui.network.Margin = (New-Pad 8 0 0 8)
    $ui.network.add_Click({ Invoke-Safely { Start-NetworkTest } })
    $ui.testRow.Controls.Add($ui.disk)
    $ui.testRow.Controls.Add($ui.network)
    $ui.monitorRow = New-Object System.Windows.Forms.FlowLayoutPanel
    $ui.monitorRow.AutoSize = $true
    $ui.monitorRow.Margin = (New-Pad 0 0 0 0)
    $ui.monitor = New-Button 'Monitor this PC' $false
    $ui.monitor.Width = Px 186
    $ui.monitor.add_Click({ Invoke-Safely { Start-Monitor } })
    $ui.loadTest = New-Button 'CPU load test' $false
    $ui.loadTest.Width = Px 186
    $ui.loadTest.Margin = (New-Pad 8 0 0 8)
    $ui.loadTest.add_Click({ Invoke-Safely { Start-LoadTest } })
    $ui.monitorRow.Controls.Add($ui.monitor)
    $ui.monitorRow.Controls.Add($ui.loadTest)
    $ui.monitorNote = New-Text $script:monitorIdleNote 9 $true
    $ui.checkNote = New-Text 'Check this PC: about a minute, for crashes, shutdowns and failing drives. Game capture: 5 minutes while you play, for stutter and heat.' 9 $true
    $ui.folderWarn = New-Text '' 9 $false
    $ui.folderWarn.ForeColor = New-Colour 255 196 92
    $ui.folderWarn.Visible = [bool]$script:openFolder
    if ($script:openFolder) {
        $ui.folderWarn.Text = "Other accounts on this PC can change the files in $script:openFolder. Quit, move the PCDoctor folder into your own folders (for example Documents) and start it from there. Until then Check this PC, Game capture, the memory, disk and network tests, Save event logs and the monitor will not run."
    }
    $ui.restart = New-Button 'Start it again' $false
    $ui.restart.add_Click({ Invoke-Safely { Start-Server; Set-Tip 'PC Doctor - starting'; Update-Menu } })
    $ui.lan = New-Check 'Let other PCs and phones on this network in'
    $ui.lan.add_Click({ Invoke-Safely { Switch-Lan } })
    $ui.address = New-Text '' 0 $false
    $ui.address.Margin = (New-Pad 22 0 0 4)
    $ui.copy = New-Button 'Copy the address' $false
    $ui.copy.Width = Px 358
    $ui.copy.Margin = (New-Pad 22 0 0 8)
    $ui.copy.add_Click({ Invoke-Safely { Copy-LanAddress } })
    $ui.lanWarn = New-Text '' 9 $false
    $ui.lanWarn.ForeColor = New-Colour 255 196 92
    $ui.lanWarn.MaximumSize = New-Object System.Drawing.Size((Px 358), 0)
    $ui.lanWarn.Margin = (New-Pad 22 0 0 8)
    $ui.lanWarn.Visible = $false
    $ui.startup = New-Check 'Start PC Doctor when I sign in to Windows'
    $ui.startup.add_Click({ Invoke-Safely { Switch-Startup } })

    $links = New-Object System.Windows.Forms.FlowLayoutPanel
    $links.AutoSize = $true
    $links.Margin = (New-Pad 0 10 0 10)
    $folderLink = New-Link 'Open the data folder'
    $folderLink.add_LinkClicked({ Invoke-Safely { Start-Process explorer.exe -ArgumentList "`"$homeDir`"" } })
    $logLink = New-Link 'Open the log'
    $logLink.add_LinkClicked({ Invoke-Safely { Open-Logs } })
    $links.Controls.Add($folderLink)
    $links.Controls.Add($logLink)
    $removeLink = New-Link 'Remove PC Doctor from this PC...'
    $removeLink.LinkColor = New-Colour 255 123 107
    $removeLink.ActiveLinkColor = New-Colour 255 123 107
    $removeLink.add_LinkClicked({ Invoke-Safely { Remove-PCDoctor } })
    $ui.quit = New-Button 'Quit PC Doctor' $false
    $ui.quit.add_Click({ Invoke-Safely { if (Confirm-Quit) { Exit-Tray } } })
    $hint = New-Text 'Closing this window keeps PC Doctor running. Start PC Doctor again (the desktop shortcut) to bring it back, or Quit to stop it.' 9 $true
    $hint.Margin = (New-Pad 0 6 0 0)

    $removeLink.Margin = (New-Pad 0 10 0 0)
    foreach ($control in @($title, $ui.status, $ui.open, $ui.checkRow, $ui.toolsRow, $ui.testRow, $ui.checkNote, $ui.monitorRow, $ui.monitorNote, $ui.folderWarn, $ui.restart, $ui.lan, $ui.address, $ui.copy, $ui.lanWarn, $ui.startup, $links, $ui.quit, $hint, $removeLink)) {
        $panel.Controls.Add($control)
    }
    $form.Controls.Add($panel)
    # Shown or hidden lines (the address, the warnings) change its size.
    $panel.add_SizeChanged({ Set-WindowFit })
    # Closing the window hides it; only Quit (or Windows shutting down)
    # stops PC Doctor.
    $form.add_FormClosing({
            if (-not $script:quitting -and $_.CloseReason -ne [System.Windows.Forms.CloseReason]::WindowsShutDown) {
                $_.Cancel = $true
                $script:window.Hide()
            }
        })
    $script:ui = $ui
    $script:window = $form
    $script:panel = $panel
    Set-WindowFit
}

function Set-WindowFit {
    # The window as large as what it shows, but never taller than the
    # screen's working area (above the taskbar): then it scrolls, with room
    # for the scroll bar so nothing is cut off at the side.
    $form = $script:window
    $panel = $script:panel
    if (-not $form -or -not $panel) { return }
    try {
        $area = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
        $want = $panel.GetPreferredSize([System.Drawing.Size]::Empty)
        $frameWidth = $form.Width - $form.ClientSize.Width
        $frameHeight = $form.Height - $form.ClientSize.Height
        $width = $want.Width + $frameWidth
        $height = $want.Height + $frameHeight
        if ($height -gt $area.Height) {
            $height = $area.Height
            $width += [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth
        }
        if ($form.Width -ne $width -or $form.Height -ne $height) { $form.Size = New-Object System.Drawing.Size($width, $height) }
        if ($form.Visible -and $form.Bottom -gt $area.Bottom) { $form.Top = [Math]::Max($area.Top, $area.Bottom - $form.Height) }
    } catch { Write-LauncherLog "window size: $($_.Exception.Message)" }
}

function New-Tray {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Set-DpiAware
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $script:icon = New-Object System.Windows.Forms.NotifyIcon
    $script:icon.Icon = New-Object System.Drawing.Icon $iconFile
    Set-Tip 'PC Doctor - starting'

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $script:items = @{}
    $script:items.open = $menu.Items.Add('Open PC Doctor')
    $script:items.open.Font = New-Object System.Drawing.Font ($script:items.open.Font, [System.Drawing.FontStyle]::Bold)
    $script:items.open.add_Click({ Invoke-Safely { Open-Dashboard } })
    $script:items.window = $menu.Items.Add('PC Doctor window')
    $script:items.window.add_Click({ Invoke-Safely { Show-Window } })
    $script:items.restart = $menu.Items.Add('Start the server again')
    $script:items.restart.add_Click({ Invoke-Safely { Start-Server; Set-Tip 'PC Doctor - starting'; Update-Menu } })
    [void]$menu.Items.Add('-')
    $script:items.lan = $menu.Items.Add('Let other PCs and phones in')
    $script:items.lan.add_Click({ Invoke-Safely { Switch-Lan } })
    $script:items.address = $menu.Items.Add('Address for other PCs...')
    $script:items.address.add_Click({ Invoke-Safely { Copy-LanAddress } })
    $script:items.startup = $menu.Items.Add('Start with Windows')
    $script:items.startup.add_Click({ Invoke-Safely { Switch-Startup } })
    [void]$menu.Items.Add('-')
    $folder = $menu.Items.Add('Open the data folder')
    $folder.add_Click({ Invoke-Safely { Start-Process explorer.exe -ArgumentList "`"$homeDir`"" } })
    [void]$menu.Items.Add('-')
    $quit = $menu.Items.Add('Quit PC Doctor')
    $quit.add_Click({ Invoke-Safely { if (Confirm-Quit) { Exit-Tray } } })
    $script:icon.ContextMenuStrip = $menu
    # A click on the icon shows the window.
    $script:icon.add_MouseClick({
            if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Invoke-Safely { Show-Window } }
        })

    New-Window

    # Watch the server (and a second start asking for the window) once a
    # second, without blocking the window.
    $script:timer = New-Object System.Windows.Forms.Timer
    $script:timer.Interval = 1000
    $script:timer.add_Tick({ Invoke-Safely { Watch-Server } })
    Update-Menu
}

function Watch-Server {
    $script:ticks++
    if ($script:state -eq 'running') { Watch-Monitor; Watch-Check }
    if ($script:showEvent -and $script:showEvent.WaitOne(0)) {
        # PC Doctor was started again: bring the window back and open it.
        Show-Window
        if ($script:state -eq 'running') { Open-Dashboard }
    }
    if ($script:state -eq 'starting') {
        if (Test-Health) {
            $script:state = 'running'
            Write-LauncherLog "server running at $script:url"
            Set-Tip "PC Doctor - $script:url"
            if (-not $Background -and -not $script:openedOnce) { Open-Dashboard }
            $script:openedOnce = $true
            Update-Menu
        } elseif ($script:server.HasExited -or ((Get-Date) - $script:startedAt).TotalSeconds -gt 120) {
            Write-LauncherLog "server did not start (exited: $($script:server.HasExited)); last check: $script:healthError"
            Stop-Server
            $script:state = 'failed'
            Set-Tip 'PC Doctor - did not start'
            Show-Balloon 'PC Doctor did not start. Open the PC Doctor window > Open the log to see why.' 'Error'
            Update-Menu
            Show-Window
        }
    } elseif ($script:state -eq 'running' -and $script:server.HasExited) {
        Write-LauncherLog 'server stopped by itself'
        $script:state = 'stopped'
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        Set-Tip 'PC Doctor - stopped'
        Show-Balloon 'The PC Doctor server stopped. Open the PC Doctor window to start it again.' 'Warning'
        Update-Menu
        Show-Window
    }
}

# ---------------------------------------------------------------- check (CI)

$script:openFolder = $null
try { $script:openFolder = Get-FolderOpenToOthers } catch { }
if ($script:openFolder) { Write-LauncherLog "folder: other accounts on this PC can change $script:openFolder" }

if ($Check) {
    Write-Host "folder open to other accounts: $(if ($script:openFolder) { $script:openFolder } else { 'no' })"
    $failures = New-Object System.Collections.Generic.List[string]
    Write-LauncherLog 'check: starting the server'
    Start-Server
    $began = Get-Date
    $deadline = $began.AddSeconds(180)
    while (-not (Test-Health) -and (Get-Date) -lt $deadline -and -not $script:server.HasExited) { Start-Sleep -Seconds 1 }
    try {
        if (-not (Test-Health)) {
            $failures.Add("the server did not answer after $([int]((Get-Date) - $began).TotalSeconds) s (exited: $($script:server.HasExited); last error: $script:healthError)")
            if (Test-Path -LiteralPath $logFile) { Get-Content -LiteralPath $logFile -Tail 40 | Write-Host }
        } else {
            Write-LauncherLog 'check: server answers'
            Write-Host "server answers at $script:direct after $([int]((Get-Date) - $began).TotalSeconds) s"
            if ((Invoke-WebRequest -Uri "$script:direct/get" -UseBasicParsing).Content -notmatch '<title>PC Doctor</title>') { $failures.Add('the dashboard is not served') }
            $zipOut = Join-Path $homeDir 'collector-check.zip'
            Invoke-WebRequest -Uri "$script:direct/api/collector.zip" -OutFile $zipOut -UseBasicParsing
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $names = [System.IO.Compression.ZipFile]::OpenRead($zipOut).Entries | ForEach-Object { $_.FullName }
            if (-not ($names -match 'PCDoctor\.cmd$')) { $failures.Add('the collector download has no PCDoctor.cmd') }
            if (-not ($names -match 'tools/PresentMon-.*\.exe$')) { $failures.Add('the collector download has no PresentMon') }
            if (-not (Get-SetupCode)) { $failures.Add('no setup code on a first start') }
            # From this PC the first account needs no code (PCDOCTOR_LOCAL_SETUP).
            if ((Invoke-RestMethod -Uri "$script:direct/api/auth/status" -UseBasicParsing).setup_code_needed -ne $false) { $failures.Add('this PC is still asked for the setup code') }
            # The monitor's live session: with this window's key, and never without it.
            try {
                $session = New-LiveSession 'launcher check'
                if ([string]$session.samples_path -cnotmatch '^/api/live/[A-Za-z0-9_-]{16,128}/samples\z') { $failures.Add('the live session the launcher opened has no samples address') }
            } catch { $failures.Add("the launcher could not open a live session: $($_.Exception.Message)") }
            $refused = $false
            try { Invoke-RestMethod -Method Post -Uri "$script:direct/api/live/launcher" -Body '{}' -ContentType 'application/json' -UseBasicParsing | Out-Null } catch { $refused = $true }
            if (-not $refused) { $failures.Add('a live session opened without the launcher key') }
            if ($env:PCDOCTOR_LAUNCHER_KEY) { $failures.Add('the launcher key leaked into the launcher''s own environment') }
            if (-not $env:PCDOCTOR_DATA_DIR.StartsWith($homeDir)) { $failures.Add('data is not in the PC Doctor folder') }
            if (Test-Path -LiteralPath (Join-Path $tesseractDir 'tesseract.exe')) {
                $found = Get-Command tesseract.exe -ErrorAction SilentlyContinue
                if (-not $found -or -not $found.Source.StartsWith($tesseractDir)) { $failures.Add('the bundled Tesseract is not on the server''s PATH') }
            } else { Write-Host 'Tesseract is not in this bundle' }
        }
        # The tray and the shortcuts, without showing anything.
        Write-LauncherLog 'check: building the window'
        New-Tray
        $script:state = 'running'
        Update-Menu
        if ($script:items.Count -lt 6) { $failures.Add('the tray menu was not built') }
        if (-not $script:window -or $script:ui.Count -lt 7) { $failures.Add('the PC Doctor window was not built') }
        if (-not $script:ui.open.Enabled -or $script:ui.status.Text -notmatch '^Running at http://127\.0\.0\.1:\d+$') { $failures.Add("the window says '$($script:ui.status.Text)'") }
        Write-Host "window: $($script:ui.status.Text); LAN addresses: $((Get-LanAddresses) -join ', '); public networks: $((Get-PublicNetworks) -join ', ')"
        # The "let other PCs in" lines, without saving the setting.
        $script:settings.lan = $true
        Update-Menu
        Write-Host "with other PCs let in: '$($script:ui.address.Text)'; warning: '$($script:ui.lanWarn.Text)'"
        $script:settings.lan = $false
        Update-Menu
        # "Check this PC", end to end: the bundled collector runs (no
        # elevation prompt in CI), its zip is picked up and uploaded, and a
        # diagnosis comes back.
        $env:PCDOCTOR_NO_ELEVATE = '1'
        Write-LauncherLog 'check: Check this PC'
        Write-Host 'check this PC: starting the bundled collector'
        Start-Check 'Quick'
        $checkDeadline = (Get-Date).AddMinutes(6)
        while ($script:checkRun -and (Get-Date) -lt $checkDeadline) {
            Watch-Check
            if ($script:checkRun -and $script:checkRun.zip -and -not $script:checkRun.announced) { Write-Host "check this PC: result $($script:checkRun.zip)"; $script:checkRun.announced = $true }
            Start-Sleep -Seconds 1
        }
        # The collector's window ends with "press any key"; close it here, or
        # it would wait (and keep CI's step open) for ever.
        Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($collectorDir) } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        if (-not $script:lastCheck -or $script:lastCheck -like 'The *') { $failures.Add("Check this PC did not give a diagnosis: '$script:lastCheck'") }
        Write-Host "check this PC: $script:lastCheck"
        Write-LauncherLog "check: Check this PC done: $script:lastCheck"
        # "CPU load test", end to end: the monitor runs (not elevated in CI)
        # with a live session, a 30-second test is saved, picked up, uploaded
        # and diagnosed.
        Write-Host 'CPU load test: starting the monitor'
        $script:lastCheck = $null
        Start-Monitor -Test 'Cpu' -Seconds 30 -Temps $false -Extra '-NonInteractive -ExitAfterTest'
        if (-not $script:monitorRun) { $failures.Add('the monitor did not start') }
        $monitorDeadline = (Get-Date).AddMinutes(6)
        while (($script:monitorRun -or $script:checkRun) -and (Get-Date) -lt $monitorDeadline) {
            Watch-Monitor
            Watch-Check
            Start-Sleep -Seconds 1
        }
        if ($script:monitorRun) {
            try { Stop-Process -Id $script:monitorRun.process.Id -Force -ErrorAction SilentlyContinue } catch { }
            $script:monitorRun = $null
        }
        if (-not $script:lastCheck -or $script:lastCheck -like 'The *') { $failures.Add("the CPU load test did not give a diagnosis: '$script:lastCheck'") }
        Write-Host "CPU load test: $script:lastCheck"
        $linkRoot = Join-Path $homeDir 'shortcut-check'
        New-Item -ItemType Directory -Path $linkRoot -Force | Out-Null
        Update-Shortcuts $linkRoot
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $linkRoot 'Desktop.lnk'))
        if ($link.TargetPath -ne $pythonw -or -not $link.Arguments.StartsWith('-I ') -or -not $link.Arguments.Contains('start.pyw')) { $failures.Add("the desktop shortcut points at '$($link.TargetPath) $($link.Arguments)'") }
        $script:timer.Dispose()
        $script:icon.Dispose()
        $script:quitting = $true
        $script:window.Dispose()
    } finally {
        $serverId = $script:server.Id
        Stop-Server
        if (Get-Process -Id $serverId -ErrorAction SilentlyContinue) { $failures.Add('the server was still running after stopping it') }
    }
    # Removing PC Doctor (what "Remove PC Doctor from this PC..." does after
    # its two questions): a backup zip that holds the database, shortcuts
    # gone, the PC Doctor folder gone.
    try {
        $backupDir = Join-Path ([System.IO.Path]::GetTempPath()) "pcdoctor-backup-check-$PID"
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        $saved = Remove-Data -Backup $true -ShortcutRoot $linkRoot -BackupDir $backupDir
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $inside = [System.IO.Compression.ZipFile]::OpenRead($saved).Entries | ForEach-Object { $_.FullName }
        if (-not ($inside -match 'pcdoctor\.sqlite3$')) { $failures.Add('the removal backup has no database') }
        if (Test-Path -LiteralPath $homeDir) { $failures.Add('removing PC Doctor left its folder') }
        Write-Host "removal: backup $saved ($(@($inside).Count) files), folder deleted"
    } catch { $failures.Add("removing PC Doctor failed: $($_.Exception.Message)") }
    if ($failures.Count) { $failures | ForEach-Object { Write-Host "FAIL: $_" -ForegroundColor Red }; exit 1 }
    Write-Host 'Check passed.'
    exit 0
}

# ---------------------------------------------------------------- run

# One launcher per user. Starting PC Doctor again while it runs brings its
# window back (and opens the dashboard) instead of starting a second one.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PCDoctorTray', [ref]$created)
$script:showEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\PCDoctorShow')
if (-not $created) {
    if (-not $Background) { [void]$script:showEvent.Set() }
    exit 0
}
Write-LauncherLog "launcher started from $bundle"
try {
    New-Tray
    try { Update-Shortcuts '' } catch { Write-LauncherLog "shortcuts: $($_.Exception.Message)" }
    Start-Server
    $script:icon.Visible = $true
    if (-not $Background) { Show-Window }
    $script:timer.Start()
    [System.Windows.Forms.Application]::Run()
} catch {
    Write-LauncherLog "could not start: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage)"
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show("PC Doctor could not start:`n`n$($_.Exception.Message)`n`nDetails are in $launcherLog", 'PC Doctor') | Out-Null
} finally {
    Stop-Server
    $mutex.ReleaseMutex()
}
